import Foundation
import SwiftUI
import WebKit
import Security

struct HermesDevicePreference: Encodable {
    var id: String
    var hardwareID: String
    var target: Double
    var decantTarget: Double?
    var monitoring: Bool
    var decantStarted: Date?
    var decantEnd: Date?
    var prefersDecantPresentation: Bool
    var fallback: Fallback?
    var automaticStatus = true
    var reminderTarget: Double? = nil
    var remindersEnabled = false
    var temperaturePolicy = "bluetooth_preferred_v2"
    var bluetoothPresentUntil: Date? = nil
    var lastBluetoothAt: Date? = nil
    var reminderID: String? = nil
    var arrivalDelivered = false
    var arrivalPolicy = ArrivalEventIdentity.policy
    var arrivalConfigurationID: String? = nil
    var arrivalEventID: String? = nil
    var arrivalEventAt: Date? = nil
    struct Fallback: Encodable { var confirmedAt: Date; var temperature: Double; var arrow: String; var activity: SensorActivity? = nil }
}

final class HermesClient: ObservableObject {
    struct CalibrationMaintenanceLease: Decodable {
        let sessionID: String
        let revision: String
        let active: Bool
        let expiresAt: Date
        let expiresIn: TimeInterval
    }
    static let origin = "https://aivo.19.md"
    static let root = origin + "/vinlumis/stats/"
    static let cookieName = "__Secure-vinlumis_stats"
    @Published private(set) var status = "正在连接云端；本机蓝牙仍可用"
    @Published private(set) var authenticated = false
    @Published private(set) var userID: String?
    @Published private(set) var pushConfigured = false
    @Published private(set) var signInStatus = ""
    @Published private(set) var signInPending = false
    @Published private(set) var signInBusy = false
    private var signInChallenge: String?
    private var signInDeadline = Date.distantPast
    private var signInAttempt = UUID()
    private var sessionGeneration = 0
    var onSnapshot: ((HermesSnapshot?, Bool) -> Void)?
    var onAccountChanged: ((String?) -> Void)?
    private var polling = false
    private var syncing = false
    private var syncAgain = false
    private var lastRegistration: Data?
    private var preferences: [HermesDevicePreference] = []
    private var push: (token: String, expires: Date)?
    private struct LeaseSample: Equatable, Encodable {
        let at: Date
        let receiving: Bool
    }
    struct RecoveryBinding: Encodable, Equatable {
        let startTokenHash: String
        let fleetID: String
    }
    struct RecoveryReply: Decodable {
        let accepted, claimed: Bool
        let retryAfter: TimeInterval?
    }
    var recoveryBinding: ((String, Date?) -> RecoveryBinding?)?
    var hasLiveToken: ((String) -> Bool)?
    private var lastRecoveryBinding: RecoveryBinding?
    private struct LeaseUpload: Encodable {
        let installationID: String
        let token: String
        let environment: String
        let expiresAt: Date
        let observedAt: Date
        let samples: [LeaseSample]
        let recovery: RecoveryBinding?
    }
    private var leaseSamples: [String: LeaseSample] = [:]
    private var leaseOwner: String?
    private var lastLeaseSamples: [String: LeaseSample] = [:]
    private var lastLeaseToken: String?
    private var sendingLease = false
    private var retryLease: Task<Void, Never>?
    private var watchPush: (token: String, environment: String)?
    @MainActor func setWatchPush(token: String?, environment: String?) {
        if let token, let environment { watchPush = (token, environment) } else { watchPush = nil }
        Task { @MainActor in await synchronize() }
    }
    @MainActor func sendWatchArrival(_ event: WatchReminder) async -> Bool {
        guard authenticated, watchPush != nil, event.valid(at: Date()) else { return false }
        struct Body: Encodable { let installationID: String; let event: WatchReminder }
        struct Result: Decodable { let accepted: Bool }
        do {
            await synchronize()
            let data = try await request("api/mobile/watch-arrival", payload: encode(Body(installationID: installationID, event: event)), timeout: 3)
            return try JSONDecoder().decode(Result.self, from: data).accepted
        } catch { return false }
    }
    @MainActor func calibrationMaintenance(deviceID: String, sessionID: UUID,
                                            revision: String?, active: Bool) async throws -> CalibrationMaintenanceLease {
        struct Body: Encodable {
            let deviceID: String
            let sessionID: String
            let operation: String
            let expectedRevision: String?
        }
        guard authenticated else { throw RequestFailure(status: 401) }
        let operation = active ? (revision == nil ? "start" : "renew") : "end"
        let data = try await request("api/mobile/calibration-maintenance", payload: encode(
            Body(deviceID: deviceID, sessionID: sessionID.uuidString.lowercased(),
                 operation: operation, expectedRevision: revision)))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(CalibrationMaintenanceLease.self, from: data)
    }
    private let installationID: String
    private let redirects = NoRedirects()
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: redirects, delegateQueue: nil)
    }()
    private let log = ActivityDiagnosticLog.shared

    init() {
        installationID = UserDefaults.standard.string(forKey: "hermesInstallationID") ?? UUID().uuidString
        UserDefaults.standard.set(installationID, forKey: "hermesInstallationID")
    }
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private struct RequestFailure: LocalizedError {
        var status: Int
        var detail: String? = nil
        var errorDescription: String? { detail ?? (status == 401 ? "云端账号未连接。" : "服务器请求未完成，请稍后重试。") }
    }
    static func temporaryOperationFailure(_ error: Error) -> Bool {
        if error is URLError { return true }
        guard let status = (error as? RequestFailure)?.status else { return false }
        return status == 429 || (500...599).contains(status)
    }
    private struct StoredCookie: Codable {
        var name: String
        var value: String
        var expires: Date?
    }
    static func permissionDenied(_ error: Error) -> Bool {
        [401, 403].contains((error as? RequestFailure)?.status ?? 0)
    }
    private var credentialQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.vinlumis.ios.hermes",
         kSecAttrAccount as String: "session-cookies-v1"]
    }
    private func savedCookies() throws -> [StoredCookie]? {
        var query = credentialQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw RequestFailure(status: 503) }
        return try JSONDecoder().decode([StoredCookie].self, from: data).filter { $0.expires.map { $0 > Date() } ?? true }
    }
    private func saveCookies(_ cookies: [StoredCookie]) throws {
        let data = try JSONEncoder().encode(cookies)
        let attributes = [kSecValueData as String: data] as [String: Any]
        var status = SecItemUpdate(credentialQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var query = credentialQuery
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw RequestFailure(status: 503) }
    }
    @MainActor private func request(_ endpoint: String, payload: Data, requiresLogin: Bool = true,
                                    timeout: TimeInterval = 15, method: String = "POST",
                                    beforeSend: (() -> Bool)? = nil) async throws -> Data {
        let eligible: [StoredCookie]
        if let saved = try savedCookies() {
            eligible = saved
        } else {
            let cookies = await withCheckedContinuation { continuation in
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
            eligible = cookies.filter { [Self.cookieName, "__Secure-vinlumis_qr"].contains($0.name) && $0.domain == "aivo.19.md" && $0.path == "/vinlumis/stats/" && $0.isSecure }
                .map { StoredCookie(name: $0.name, value: $0.value, expires: $0.expiresDate) }
            if !eligible.isEmpty { try saveCookies(eligible) }
        }
        guard !requiresLogin || eligible.contains(where: { $0.name == Self.cookieName }) else {
            throw RequestFailure(status: 401)
        }
        var request = URLRequest(url: URL(string: Self.root + endpoint)!)
        request.httpMethod = method; request.httpBody = method == "GET" ? nil : payload; request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        if !eligible.isEmpty { request.setValue(eligible.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        if beforeSend?() == false { throw CancellationError() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String:Any])?["detail"] as? String
            throw RequestFailure(status: (response as? HTTPURLResponse)?.statusCode ?? 0, detail: detail)
        }
        // Persist native login synchronously in Keychain, including background access.
        // A late response from the previous session cannot overwrite a new login.
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { if let k = $1.key as? String, let v = $1.value as? String { $0[k] = v } }
        var current = try savedCookies() ?? eligible
        let oldSession = current.first { $0.name == Self.cookieName }?.value
        if requiresLogin && oldSession != eligible.first(where: { $0.name == Self.cookieName })?.value { return data }
        for renewed in HTTPCookie.cookies(withResponseHeaderFields: fields, for: request.url!) where [Self.cookieName, "__Secure-vinlumis_qr"].contains(renewed.name) && renewed.domain == "aivo.19.md" && renewed.path == "/vinlumis/stats/" && renewed.isSecure {
            current.removeAll { $0.name == renewed.name }
            if !renewed.value.isEmpty && (renewed.expiresDate.map { $0 > Date() } ?? true) {
                current.append(StoredCookie(name: renewed.name, value: renewed.value, expires: renewed.expiresDate))
            }
        }
        try saveCookies(current)
        if oldSession != current.first(where: { $0.name == Self.cookieName })?.value { sessionGeneration += 1 }
        return data
    }
    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970; encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }
    @MainActor private func acceptAccount(_ account: String?) {
        let changed = userID != account
        userID = account
        authenticated = account != nil
        if changed || account == nil {
            lastRegistration = nil
            leaseOwner = nil
            leaseSamples = [:]
            lastLeaseSamples = [:]
            lastLeaseToken = nil
            retryLease?.cancel()
            retryLease = nil
            onAccountChanged?(account)
        }
    }
    @MainActor private func fetchAccountID() async throws -> String {
        struct Identity: Decodable { var user_id: String }
        let data = try await request("auth/me", payload: Data(), method: "GET")
        return try JSONDecoder().decode(Identity.self, from: data).user_id
    }
    // A device endpoint can reject an out-of-scope device while the same
    // session is still authenticated. Only the identity endpoint decides that.
    @MainActor private func verifyAccount(after status: Int, generation: Int, identityRequest: Bool = false) async {
        guard generation == sessionGeneration else { return }
        if status == 401 || (identityRequest && status == 403) { acceptAccount(nil); return }
        guard status == 403 else { return }
        do {
            let account = try await fetchAccountID()
            if generation == sessionGeneration { acceptAccount(account) }
        } catch let failure as RequestFailure where [401, 403].contains(failure.status) {
            if generation == sessionGeneration { acceptAccount(nil) }
        } catch { /* Connectivity cannot establish an account change. */ }
    }
    @MainActor func deviceRegistrations() async throws -> [CloudDeviceRegistration] {
        let generation = sessionGeneration
        struct Directory: Decodable { let devices: [CloudDeviceRegistration] }
        let data = try await request("api/devices", payload: Data(), method: "GET")
        guard generation == sessionGeneration else { throw RegistrationError.changedAccount }
        return try JSONDecoder().decode(Directory.self, from: data).devices
    }
    @MainActor func registerDevice(_ bluetooth: BluetoothMonitor) async throws -> CloudDeviceRegistration {
        guard authenticated, let account = userID else { throw RequestFailure(status:401) }
        guard let identity = bluetooth.identity, bluetooth.registrationSupported else { throw RegistrationError.unavailable }
        let generation = sessionGeneration
        struct Body: Encodable { let deviceID: String }
        let data = try await request("api/mobile/devices/challenge", payload: encode(Body(deviceID:"i53_"+identity.hardwareID.lowercased())))
        guard generation == sessionGeneration, account == userID else { throw RegistrationError.changedAccount }
        let challenge = try JSONDecoder().decode(DeviceRegistrationChallenge.self, from:data)
        let packet = try await bluetooth.registrationProof(challenge.command())
        guard generation == sessionGeneration, account == userID, bluetooth.identity == identity else { throw RegistrationError.changedAccount }
        let proof = try DeviceRegistrationProof(packet, challenge:challenge, identity:identity)
        let registered = try await request("api/mobile/devices/register", payload:encode(proof))
        guard generation == sessionGeneration, account == userID else { throw RegistrationError.changedAccount }
        return try JSONDecoder().decode(CloudDeviceRegistration.self, from:registered)
    }
    @MainActor func operationGrant(_ challenge: DeviceOperationChallenge, instanceID: String) async throws -> Data {
        guard authenticated, let account = userID else { throw DeviceOperationError.expired }
        let generation = sessionGeneration
        struct Body: Encodable { let deviceID: String; let instanceID: String; let nonce: String }
        struct Reply: Decodable { let packet: String; let instanceID: String; let leaseSeconds: Int }
        let data = try await request("api/mobile/devices/operation-grant", payload: encode(
            Body(deviceID: challenge.hardwareID, instanceID: instanceID, nonce: challenge.nonceHex)))
        guard generation == sessionGeneration, account == userID else { throw RegistrationError.changedAccount }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.instanceID == instanceID, reply.leaseSeconds == 86_400,
              let packet = challenge.validateGrant(reply.packet, instanceID: instanceID) else { throw RegistrationError.invalid }
        return packet
    }
    @MainActor func removeDevice(_ hardwareID: String, instanceID: String) async throws {
        guard authenticated, let account = userID else { throw RequestFailure(status:401) }
        let generation = sessionGeneration
        let rows = try await deviceRegistrations()
        guard account == userID, generation == sessionGeneration else { throw RegistrationError.changedAccount }
        // A BLE-only device has no cloud registration to retire.
        guard let row = rows.first(where: { $0.deviceID == hardwareID }) else { return }
        guard row.instanceID == instanceID else { return }
        guard row.active else { return }
        struct Body: Encodable { let deviceID: String; let expectedRevision: Int; let instanceID: String }
        _ = try await request("api/mobile/devices/remove", payload:encode(Body(deviceID:hardwareID, expectedRevision:row.revision, instanceID:instanceID)))
        guard account == userID, generation == sessionGeneration else { throw RegistrationError.changedAccount }
    }
    @MainActor func setPersonalName(_ name: String?, hardwareID: String,
                                    instanceID: String) async throws -> CloudDeviceRegistration {
        guard authenticated, let account = userID else { throw RequestFailure(status: 401) }
        let generation = sessionGeneration
        let rows = try await deviceRegistrations()
        guard account == userID, generation == sessionGeneration,
              let row = rows.first(where: { $0.deviceID == hardwareID && $0.active }),
              row.instanceID == instanceID else { throw RegistrationError.changedAccount }
        struct Body: Encodable {
            let deviceID: String
            let instanceID: String
            let expectedRevision: Int
            let name: String?
            enum CodingKeys: String, CodingKey { case deviceID, instanceID, expectedRevision, name }
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(deviceID, forKey: .deviceID)
                try container.encode(instanceID, forKey: .instanceID)
                try container.encode(expectedRevision, forKey: .expectedRevision)
                try container.encode(name, forKey: .name)
            }
        }
        let data = try await request("api/mobile/devices/personal-name", payload: encode(
            Body(deviceID: hardwareID, instanceID: instanceID, expectedRevision: row.revision, name: name)))
        guard account == userID, generation == sessionGeneration else { throw RegistrationError.changedAccount }
        return try JSONDecoder().decode(CloudDeviceRegistration.self, from: data)
    }
    @MainActor func recognizeWineLabel(jpeg: Data) async throws -> WineLabelCandidate {
        struct Body: Encodable { var jpegBase64: String }
        struct Reply: Decodable { var ok: Bool; var candidate: WineLabelCandidate; var imageStored: Bool }
        do {
            let payload = try encode(Body(jpegBase64: jpeg.base64EncodedString()))
            let data = try await request("api/mobile/wine-label/recognize", payload: payload, timeout: 90)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.ok, reply.imageStored == false else { throw RequestFailure(status: 503) }
            return reply.candidate
        } catch {
            let message: String
            switch (error as? RequestFailure)?.status {
            case 401, 403: message = "请先登录 Hermes，再识别酒标。"
            case 413: message = "照片太大，请靠近酒标重新拍摄。"
            case 422: message = "没有读到清晰的酒标，请重新拍摄。"
            case 429: message = "识别请求较多，请稍后再试。"
            case 503: message = "酒标识别服务尚未配置或暂不可用。"
            default: message = "酒标识别失败，请检查网络后重试。"
            }
            throw WineLabelRecognitionError(message: message)
        }
    }
    @MainActor func saveWine(_ wine: WineIdentity, deviceID: String,
                             candidate: HermesSnapshot.Device.DecantCandidate) async throws {
        struct Wine: Encodable {
            var producer: String; var wineName: String; var vintage: String
            var appellation: String; var region: String; var country: String
        }
        struct Body: Encodable {
            var deviceID: String; var segmentID: String; var onset: Date; var wine: Wine; var source: String
        }
        let value = wine.cleaned()
        let source = value.source == "label_photo_model_candidate" ? value.source : "manual"
        let body = Body(deviceID: deviceID, segmentID: candidate.segmentID, onset: candidate.onset,
            wine: Wine(producer: value.producer, wineName: value.wineName, vintage: value.vintage,
                       appellation: value.appellation, region: value.region, country: value.country), source: source)
        do {
            _ = try await request("api/mobile/decant/wine", payload: encode(body))
        } catch {
            let message: String
            switch (error as? RequestFailure)?.status {
            case 401, 403: message = "酒款已保存在本机；登录 Hermes 后才能同步到网页。"
            case 409: message = "酒款已保存在本机；Hermes 醒酒时段已变化，请刷新后再同步。"
            case 422: message = "酒款已保存在本机；请核对年份和酒款字段。"
            default: message = "酒款已保存在本机；暂时未同步到 Hermes 网页。"
            }
            throw WineLabelRecognitionError(message: message)
        }
    }
    @MainActor func saveWineRecord(_ record: ClientWineRecord) async throws {
        struct Wine: Encodable {
            var producer: String; var wineName: String; var vintage: String
            var appellation: String; var region: String; var country: String
        }
        struct Body: Encodable {
            var recordID: String; var revision: Int; var deviceID: String; var wine: Wine
            var source: String; var onset: Date; var confirmedAt: Date?; var endedAt: Date?
            enum CodingKeys: String, CodingKey { case recordID, revision, deviceID, wine, source, onset, confirmedAt, endedAt }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(recordID, forKey: .recordID); try c.encode(revision, forKey: .revision)
                try c.encode(deviceID, forKey: .deviceID); try c.encode(wine, forKey: .wine)
                try c.encode(source, forKey: .source); try c.encode(onset, forKey: .onset)
                try c.encode(confirmedAt, forKey: .confirmedAt); try c.encode(endedAt, forKey: .endedAt)
            }
        }
        struct Reply: Decodable { var ok: Bool; var recordID: String; var revision: Int; var userID: String }
        guard let userID, record.owner == userID else { throw WineLabelRecognitionError(message: "请用保存此记录的账号同步。") }
        let value = record.wine.cleaned(), generation = sessionGeneration
        let body = Body(recordID: record.recordID, revision: record.revision, deviceID: record.deviceID,
            wine: Wine(producer: value.producer, wineName: value.wineName, vintage: value.vintage,
                       appellation: value.appellation, region: value.region, country: value.country),
            source: record.source, onset: record.onset, confirmedAt: record.confirmedAt, endedAt: record.endedAt)
        do {
            let data = try await request("api/mobile/wine-record", payload: encode(body))
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard generation == sessionGeneration, reply.ok, reply.recordID == record.recordID,
                  reply.revision == record.revision, reply.userID == userID else { throw RequestFailure(status: 409) }
            log.record("wine_sync_ack", ["revision": record.revision, "confirmed": record.confirmedAt != nil])
        } catch {
            log.record("wine_sync_failed", ["status": (error as? RequestFailure)?.status ?? 0])
            throw WineLabelRecognitionError(message: "记录已保存在本机，联网后会自动重试同步。")
        }
    }
    @MainActor func observationHistory(record: ClientWineRecord) async throws -> ObservationHistory {
        struct Body: Encodable { var deviceID: String; var observationID: String; var revision: Int }
        let generation = sessionGeneration
        guard let owner = userID, record.owner == owner else {
            throw WineLabelRecognitionError(message: "登录后自动补齐本次气体历史。")
        }
        do {
            let data = try await request("api/mobile/observation-history", payload: encode(Body(
                deviceID: record.deviceID, observationID: record.recordID, revision: record.revision)))
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
            let result = try decoder.decode(ObservationHistory.self, from: data)
            guard generation == sessionGeneration, userID == owner, result.matches(record, userID: owner),
                  result.revision == record.revision else { throw RequestFailure(status: 409) }
            return result
        } catch {
            throw WineLabelRecognitionError(message: "历史暂未同步，已收到的记录仍保留，联网后自动补齐。")
        }
    }
    @MainActor func deviceRecords(record: ClientWineRecord, kind: String, cursor: String?) async throws -> DeviceRecordsPage {
        struct Body: Encodable { var deviceID: String; var observationID: String; var revision: Int; var kind: String; var cursor: String }
        let generation = sessionGeneration
        guard let owner = userID, record.owner == owner else { throw RequestFailure(status: 401) }
        let data = try await request("api/mobile/device-records", payload: encode(Body(deviceID: record.deviceID,
            observationID: record.recordID, revision: record.revision, kind: kind, cursor: cursor ?? "")))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let page = try decoder.decode(DeviceRecordsPage.self, from: data)
        guard generation == sessionGeneration, owner == userID, page.matches(record, owner: owner), page.kind == kind else {
            throw RequestFailure(status: 409)
        }
        return page
    }
    @MainActor func statisticsDevices() async throws -> StatisticsDeviceCatalog {
        let generation = sessionGeneration
        guard let owner = userID, authenticated else { throw RequestFailure(status: 401) }
        do {
            let data = try await request("api/snapshot", payload: Data(), timeout: 30, method: "GET")
            guard generation == sessionGeneration, owner == userID, authenticated else { throw CancellationError() }
            return try StatisticsDeviceCatalog.decode(data, viewerID: owner)
        } catch {
            if owner == userID { await verifyAccount(after: (error as? RequestFailure)?.status ?? 0, generation: generation) }
            throw error
        }
    }
    @MainActor func webTrend(deviceID: String) async throws -> WebTrendSnapshot {
        let generation = sessionGeneration
        guard let owner = userID, authenticated else { throw RequestFailure(status: 401) }
        do {
            let data = try await request("api/snapshot", payload: Data(), timeout: 30, method: "GET")
            guard generation == sessionGeneration, owner == userID, authenticated else { throw RequestFailure(status: 409) }
            let result = try WebTrendSnapshot.project(data, owner: owner, deviceID: deviceID)
            log.record("web_trend_received", ["device": result.number, "generatedAt": result.generatedAt,
                                             "bytes": result.points.count], throttleKey: "web_trend_\(result.number)", interval: 60)
            return result
        } catch {
            log.record("web_trend_failed", ["status": (error as? RequestFailure)?.status ?? 0],
                       throttleKey: "web_trend_failed", interval: 60)
            throw error
        }
    }
    @MainActor private func sharingRequest<T: Encodable>(_ endpoint: String, body: T, namespace: String = "sharing") async throws -> Data {
        let generation = sessionGeneration
        guard let owner = userID, authenticated else { throw ObservationSharingError(message: "请先登录，再使用共享观察。") }
        do {
            let data = try await request("api/mobile/" + namespace + "/" + endpoint, payload: encode(body), timeout: 12)
            guard generation == sessionGeneration, owner == userID, authenticated else { throw RequestFailure(status: 401) }
            return data
        } catch {
            let code = (error as? RequestFailure)?.status ?? 0
            if code == 401 && generation == sessionGeneration {
                acceptAccount(nil)
            }
            let message: String
            switch code {
            case 401: message = "请重新登录后查看。"
            case 403: message = "请使用设备的数据管理账号操作共享开关。"
            case 404: message = "共享已关闭或暂不可用。"
            case 409: message = "共享设置已更新，请刷新后再试。"
            case 422: message = "共享请求无效，请刷新后再试。"
            default: message = "暂时无法确认共享权限，请联网后重试。"
            }
            throw ObservationSharingError(message: message)
        }
    }
    @MainActor func sharingState(record: ClientWineRecord) async throws -> ObservationSharingState {
        struct Body: Encodable { var deviceID: String; var observationID: String }
        guard record.owner == userID else { throw ObservationSharingError(message: "请用这次记录的所有者账号操作。") }
        let data = try await sharingRequest("status", body: Body(deviceID: record.deviceID, observationID: record.recordID))
        let state = try JSONDecoder().decode(ObservationSharingState.self, from: data)
        guard state.viewerID == userID, state.observationID == record.recordID else { throw CocoaError(.coderReadCorrupt) }
        return state
    }
    @MainActor func deviceSharingState(deviceID: String) async throws -> DeviceSharingState {
        struct Body: Encodable { var deviceID: String }
        let data = try await sharingRequest("status", body: Body(deviceID: deviceID), namespace: "device-sharing")
        let result = try JSONDecoder().decode(DeviceSharingState.self, from: data)
        guard result.viewerID == userID, result.deviceID == deviceID, result.scope == "device" else { throw CocoaError(.coderReadCorrupt) }
        return result
    }
    @MainActor func setDeviceSharing(deviceID: String, enabled: Bool, revision: Int) async throws -> DeviceSharingState {
        struct Body: Encodable { var deviceID: String; var enabled: Bool; var expectedRevision: Int }
        let data = try await sharingRequest("update", body: Body(deviceID: deviceID, enabled: enabled,
            expectedRevision: revision), namespace: "device-sharing")
        let result = try JSONDecoder().decode(DeviceSharingState.self, from: data)
        guard result.viewerID == userID, result.deviceID == deviceID, result.scope == "device",
              result.enabled == enabled, result.revision > revision else { throw CocoaError(.coderReadCorrupt) }
        return result
    }
    @MainActor func sharedDevices(selectedOnly: Bool = false) async throws -> SharedDeviceCatalog {
        struct Empty: Encodable {}
        let data = try await sharingRequest(selectedOnly ? "following" : "list", body: Empty(), namespace: "device-sharing")
        guard let userID else { throw CocoaError(.coderReadCorrupt) }
        let result = try SharedDeviceCatalog.decode(data, viewerID: userID)
        guard !selectedOnly || result.devices.allSatisfy({ $0.selected && !$0.isOwner }) else { throw CocoaError(.coderReadCorrupt) }
        return result
    }
    @MainActor func followSharedDevice(id: String, selected: Bool) async throws {
        struct Body: Encodable { var shareID: String; var selected: Bool }
        struct Reply: Decodable { var viewerID: String; var shareID: String; var selected: Bool }
        let data = try await sharingRequest("follow", body: Body(shareID: id, selected: selected), namespace: "device-sharing")
        let result = try JSONDecoder().decode(Reply.self, from: data)
        guard result.viewerID == userID, result.shareID == id, result.selected == selected else { throw CocoaError(.coderReadCorrupt) }
    }
    @MainActor func sharedDevice(id: String) async throws -> SharedDeviceDetail {
        struct Body: Encodable { var shareID: String }
        let data = try await sharingRequest("detail", body: Body(shareID: id), namespace: "device-sharing")
        guard let userID else { throw CocoaError(.coderReadCorrupt) }
        return try SharedDeviceDetail.decode(data, viewerID: userID, shareID: id)
    }
    @MainActor func setSharing(record: ClientWineRecord, enabled: Bool, revision: Int) async throws -> ObservationSharingState {
        struct Body: Encodable { var deviceID: String; var observationID: String; var enabled: Bool; var expectedRevision: Int }
        guard record.owner == userID else { throw ObservationSharingError(message: "请用这次记录的所有者账号操作。") }
        let data = try await sharingRequest("update", body: Body(deviceID: record.deviceID,
            observationID: record.recordID, enabled: enabled, expectedRevision: revision))
        let state = try JSONDecoder().decode(ObservationSharingState.self, from: data)
        guard state.viewerID == userID, state.observationID == record.recordID,
              state.enabled == enabled, state.revision > revision else { throw CocoaError(.coderReadCorrupt) }
        return state
    }
    @MainActor func sharedObservations() async throws -> [SharedObservation] {
        struct Empty: Encodable {}
        let data = try await sharingRequest("list", body: Empty())
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let result = try decoder.decode(SharedObservationCatalog.self, from: data)
        guard result.viewerID == userID, result.observations.allSatisfy({ $0.permissions.observationOnly }) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return result.observations
    }
    @MainActor func sharedObservation(id: String) async throws -> SharedObservationDetail {
        struct Body: Encodable { var shareID: String }
        let data = try await sharingRequest("detail", body: Body(shareID: id))
        guard let userID else { throw CocoaError(.coderReadCorrupt) }
        return try SharedObservationDetail.decode(data, viewerID: userID, shareID: id)
    }
    @MainActor func startSignIn(aivoID: String) async {
        guard !signInBusy else { return }
        let identifier = aivoID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard identifier.range(of: "^AIVO-[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{5}-[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{5}$", options: .regularExpression) != nil else {
            signInStatus = "请填写完整的 Aivo ID，例如 AIVO-ABCDE-FGHJK。"; return
        }
        signInBusy = true; signInPending = false; signInChallenge = nil
        let attempt = UUID(); signInAttempt = attempt
        defer { signInBusy = false }
        do {
            struct Body: Encodable { var aivoID: String }
            struct Reply: Decodable { var challenge: String; var expires_in: Int }
            let data = try await request("auth/mobile/start", payload: encode(Body(aivoID: identifier)), requiresLogin: false)
            guard signInAttempt == attempt else { return }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard (1...600).contains(reply.expires_in) else { throw RequestFailure(status: 503) }
            UserDefaults.standard.set(identifier, forKey: "hermesLastAivoID")
            signInChallenge = reply.challenge; signInDeadline = Date().addingTimeInterval(Double(reply.expires_in))
            signInPending = true; signInStatus = "请切换到本机 Aivo，在个人账户中允许“Vinlumis iPhone”登录，然后返回这里。"
            log.record("hermes_login_requested", ["flow": "same_phone"])
        } catch {
            guard signInAttempt == attempt else { return }
            signInStatus = signInMessage(error)
        }
    }
    @MainActor func pollSignIn() async {
        guard signInPending, !signInBusy, let challenge = signInChallenge else { return }
        guard Date() < signInDeadline else { signInPending = false; signInStatus = "登录申请已过期，请重新发起。"; return }
        signInBusy = true; let attempt = signInAttempt
        defer { signInBusy = false }
        do {
            struct Body: Encodable { var challenge: String }
            struct Reply: Decodable { var status: String; var authorized: Bool?; var user_id: String? }
            let data = try await request("auth/mobile/status", payload: encode(Body(challenge: challenge)), requiresLogin: false)
            guard signInAttempt == attempt else { return }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            if reply.status == "authenticated", reply.authorized == true, reply.user_id?.isEmpty == false {
                acceptAccount(reply.user_id)
                signInPending = false; signInChallenge = nil; authenticated = true; signInStatus = "已登录 Aivo"
                log.record("hermes_login_completed", ["flow": "same_phone", "persisted": true])
                await poll(preferences)
            } else if ["expired", "rejected"].contains(reply.status) {
                signInPending = false; signInStatus = "登录申请已结束，请重新发起。"
            }
        } catch {
            guard signInAttempt == attempt else { return }
            if [400, 401, 403, 404, 409, 410].contains((error as? RequestFailure)?.status ?? 0) { signInPending = false }
            signInStatus = signInMessage(error)
        }
    }
    @MainActor func cancelSignIn() async {
        guard !signInBusy else { return }
        signInBusy = true
        defer { signInBusy = false }
        signInAttempt = UUID(); signInPending = false; signInChallenge = nil
        _ = try? await request("auth/mobile/cancel", payload: Data("{}".utf8), requiresLogin: false)
        signInStatus = ""
    }
    private func signInMessage(_ error: Error) -> String {
        switch (error as? RequestFailure)?.status {
        case 404: return "未找到这个 Aivo ID，请核对后重试。"
        case 400: return "Aivo ID 格式有误，请核对后重试。"
        case 401, 403, 409, 410: return "登录申请已失效或确认账号不一致，请重新发起。"
        case 429: return "申请过于频繁，请稍后再试。"
        default: return "登录服务暂不可用，请稍后重试。"
        }
    }
    @MainActor func poll(_ devices: [HermesDevicePreference]) async {
        preferences = devices
        guard !polling else { return }
        polling = true
        let generation = sessionGeneration
        defer { polling = false }
        struct Body: Encodable { var devices: [HermesDevicePreference]; var installationID: String }
        do {
            if devices.isEmpty {
                // Observers can sign in and restore their account without owning a device.
                let account = try await fetchAccountID()
                guard generation == sessionGeneration else { return }
                acceptAccount(account)
                status = "已登录 · 可查看共享观察"
                return
            }
            let data = try await request("api/mobile/snapshot", payload: encode(Body(devices: devices, installationID: installationID)))
            guard generation == sessionGeneration else { return }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
            var snapshot = try decoder.decode(HermesSnapshot.self, from: data)
            if let account = snapshot.userID {
                acceptAccount(account)
            } else {
                let account = try await fetchAccountID()
                guard generation == sessionGeneration else { return }
                snapshot.userID = account
                acceptAccount(account)
            }
            pushConfigured = snapshot.remotePushConfigured
            status = pushConfigured ? "按最新采样更新 · 云端已连接" : "云端已连接 · 远程锁屏待配置"
            onSnapshot?(snapshot, true)
            log.record("hermes_snapshot", ["devices": snapshot.devices.count, "queriedAt": snapshot.queriedAt.timeIntervalSince1970], throttleKey: "hermes_snapshot", interval: 60)
            await synchronize()
        } catch {
            guard generation == sessionGeneration else { return }
            let code = (error as? RequestFailure)?.status ?? 0
            await verifyAccount(after: code, generation: generation, identityRequest: devices.isEmpty)
            guard generation == sessionGeneration else { return }
            status = code == 401 ? "云端账号未连接 · 当前使用蓝牙" : "Hermes 暂不可用 · 蓝牙备用"
            onSnapshot?(nil, code == 403)
            log.record("hermes_unavailable", ["status": code], throttleKey: "hermes_unavailable", interval: 60)
        }
    }
    @MainActor func setPreferences(_ value: [HermesDevicePreference]) {
        preferences = value
    }
    @MainActor func setPush(token: String?, expires: Date?) {
        push = token.flatMap { token in expires.map { (token, $0) } }
        Task { @MainActor in await synchronizeLease() }
        lastRegistration = nil
        Task { @MainActor in await synchronize() }
    }
    @MainActor func setTemperatureLease(_ rows: [FleetActivityDevice], owner: String?) {
        let now = Date()
        var samples: [String: LeaseSample] = [:]
        let visible = FleetActivityDevice.visibleRows(rows, at: now)
        // Preserve the server deadline if the final row disappears while the
        // local end is pending and iOS suspends the process between the two.
        if visible.isEmpty { return }
        for row in visible where row.localTemperaturePresentation == true {
            guard let sample = row.localReading else { continue }
            samples[row.id] = LeaseSample(at: sample.sampledAt, receiving: row.currentTemperature(at: now) != nil)
        }
        leaseSamples = samples
        leaseOwner = owner
        Task { @MainActor in await synchronizeLease() }
    }
    @MainActor private func scheduleLease(in delay: TimeInterval) {
        guard retryLease == nil else { return }
        retryLease = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0.1, delay)*1_000_000_000)) } catch { return }
            self?.retryLease = nil
            await self?.synchronizeLease()
        }
    }
    @MainActor func synchronizeLease() async {
        guard !sendingLease, let push, push.expires > Date(),
              hasLiveToken?(push.token) == true, let owner = leaseOwner, authenticated, owner == userID else { return }
        let now = Date()
        let samples = leaseSamples.filter { now.timeIntervalSince($0.value.at) <= 600 }
        guard leaseSamples.isEmpty || !samples.isEmpty else { return }
        guard !samples.isEmpty || (lastLeaseToken == push.token && !lastLeaseSamples.isEmpty) else { return }
        let binding = recoveryBinding?(push.token, samples.values.map(\.at).max()?.addingTimeInterval(600))
        guard lastLeaseToken != push.token || samples != lastLeaseSamples || binding != lastRecoveryBinding else { return }
        let radioChanged = samples.mapValues(\.receiving) != lastLeaseSamples.mapValues(\.receiving)
        // Each new hardware timestamp defines a new ten-minute deadline. Merge
        // all devices into one request, deduplicate UI ticks and serialize any
        // samples arriving during an upload behind the single in-flight request.
        retryLease?.cancel()
        retryLease = nil
        let upload = LeaseUpload(installationID: installationID, token: push.token,
            environment: Bundle.main.object(forInfoDictionaryKey: "VinlumisAPNsEnvironment") as? String ?? "sandbox",
            expiresAt: push.expires, observedAt: now, samples: samples.values.sorted { $0.at < $1.at }, recovery: binding)
        sendingLease = true
        defer { sendingLease = false }
        do {
            _ = try await request("api/mobile/temperature-activity", payload: encode(upload), timeout: 6)
            guard userID == owner, self.push?.token == push.token else {
                scheduleLease(in: 0.1)
                return
            }
            lastLeaseSamples = samples
            lastLeaseToken = push.token
            lastRecoveryBinding = binding
            log.record("temperature_lease_ack", ["samples": samples.count,
                "receiving": samples.values.filter(\.receiving).count], throttleKey: radioChanged ? nil : "lease_ack", interval: 60)
            if leaseSamples != samples { scheduleLease(in: 0.1) }
        } catch {
            log.record("temperature_lease_failed", ["status": (error as? RequestFailure)?.status ?? 0],
                       throttleKey: "lease_error", interval: 20)
            scheduleLease(in: 5)
        }
    }
    @MainActor func recoverActivity(owner: String?, recovery: FleetActivityCoordinator.RecoveryRequest) async -> RecoveryReply? {
        guard let owner, authenticated, owner == userID else { return nil }
        struct Body: Encodable {
            let installationID, previousLease, startToken, fleetID: String
            let previousToken: String?
            let sampledAt: Date
            let localExpiry: Bool
        }
        let generation = sessionGeneration
        do {
            let payload = Body(installationID: installationID, previousLease: recovery.previous, startToken: recovery.token,
                               fleetID: recovery.fleet, previousToken: recovery.proof, sampledAt: recovery.sample, localExpiry: recovery.localExpiry)
            let data = try await request("api/mobile/temperature-activity/restart", payload: encode(payload), timeout: 8) {
                self.sessionGeneration == generation && self.authenticated && self.userID == owner && recovery.stillCurrent()
            }
            guard generation == sessionGeneration, owner == userID else { return nil }
            let result = try JSONDecoder().decode(RecoveryReply.self, from: data)
            log.record("temperature_restart_ack", ["accepted": result.accepted, "claimed": result.claimed])
            return result
        } catch {
            log.record("temperature_restart_failed", ["status": (error as? RequestFailure)?.status ?? 0],
                       throttleKey: "temperature_restart_failed", interval: 20)
            return nil
        }
    }
    @MainActor func synchronize() async {
        guard authenticated else { return }
        guard !syncing else { syncAgain = true; return }
        syncing = true
        defer {
            syncing = false
            if syncAgain {
                syncAgain = false
                Task { @MainActor in await self.synchronize() }
            }
        }
        struct Registration: Encodable {
            var installationID: String; var token: String?; var expiresAt: Date?
            var apnsEnvironment: String
            var devices: [HermesDevicePreference]; var stop: Bool
            var watchPushToken: String?; var watchEnvironment: String?
        }
        let enabled = LocalTemperatureCache.available && DataSourcePolicy.maintainsRemoteActivity(hasPushToken: push != nil, deviceCount: preferences.count)
        do {
            let payload = try encode(Registration(installationID: installationID, token: push?.token,
                expiresAt: push?.expires,
                apnsEnvironment: Bundle.main.object(forInfoDictionaryKey: "VinlumisAPNsEnvironment") as? String ?? "sandbox",
                devices: preferences, stop: !enabled,
                watchPushToken: watchPush?.token, watchEnvironment: watchPush?.environment))
            guard payload != lastRegistration else { return }
            _ = try await request("api/mobile/activity", payload: payload)
            lastRegistration = payload
            log.record("hermes_activity_registered", ["enabled": enabled, "devices": preferences.count])
        } catch {
            log.record("hermes_registration_failed", ["status": (error as? RequestFailure)?.status ?? 0], throttleKey: "hermes_registration", interval: 30)
        }
    }
}

struct HermesSettingsView: View {
    @ObservedObject var client: HermesClient
    var refresh: () -> Void
    @State private var login = false
    var body: some View {
        Form {
            Section("当前账号") {
                if client.authenticated {
                    Label("已连接 Aivo", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Text("本机设备可直接使用。连接账号后，设备会自动出现在同账号网页和其他手机。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button(client.authenticated ? "管理账号" : "连接 Aivo 账号", action: { login = true })
            }
            Section("同步") {
                Button("刷新服务器数据", action: refresh)
                DisclosureGroup("连接详情") {
                    Text(client.status).font(.footnote).foregroundStyle(.secondary)
                    if let account = client.userID { Text(account).font(.footnote).textSelection(.enabled) }
                }
            }
        }.navigationTitle("账号与云端")
            .sheet(isPresented: $login, onDismiss: refresh) {
                NavigationStack {
                    HermesNativeSignInView(client: client)
                        .navigationTitle("Aivo 账号").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { login = false } } }
                }
            }
    }
}

struct HermesNativeSignInView: View {
    @ObservedObject var client: HermesClient
    @AppStorage("hermesLastAivoID") private var aivoID = ""
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        Form {
            if client.authenticated && !client.signInPending {
                Section { Label("已登录 Aivo", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            } else {
                Section("使用现有 Aivo 账号") {
                    TextField("AIVO-XXXXX-XXXXX", text: $aivoID).textInputAutocapitalization(.characters)
                        .autocorrectionDisabled().keyboardType(.asciiCapable).disabled(client.signInPending)
                    Text("在本机 Aivo 的个人账户页查看并复制 Aivo ID。").font(.footnote).foregroundStyle(.secondary)
                }
                if client.signInPending {
                    Section("在同一台手机确认") {
                        Text("切换到 Aivo → 个人账户 → 等待确认的新设备，点击“允许登录”，再返回 Vinlumis。")
                        Button("我已确认，检查登录") { Task { await client.pollSignIn() } }.disabled(client.signInBusy)
                        Button("取消本次登录", role: .cancel) { Task { await client.cancelSignIn() } }.disabled(client.signInBusy)
                    }
                } else {
                    Section { Button("申请 Aivo 登录") { Task { await client.startSignIn(aivoID: aivoID) } }.disabled(client.signInBusy) }
                }
                if !client.signInStatus.isEmpty { Section { Text(client.signInStatus).font(.footnote) } }
            }
        }.task {
            while !Task.isCancelled {
                if scenePhase == .active { await client.pollSignIn() }
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            }
        }.onChange(of: scenePhase) { _, phase in if phase == .active { Task { await client.pollSignIn() } } }
    }
}

import SwiftUI

/// A phone pairing and an account registration are separate facts.
/// The server is the only authority for whether a device belongs to this account.
final class DeviceRegistrationStore: ObservableObject {
    @Published private(set) var rows: [CloudDeviceRegistration]?
    @Published private(set) var message = ""
    @Published private(set) var progress: [String: String] = [:]
    private let client: HermesClient
    private var owner: String?
    private var inFlight = Set<String>()
    private var retryAfter: [String: Date] = [:]

    init(client: HermesClient) { self.client = client }

    func reset() {
        owner = nil; rows = nil; message = ""; progress = [:]
        inFlight = []; retryAfter = [:]
    }

    func needsSetup(_ model: AppModel) -> Bool {
        guard let hardware = model.cloudHardwareID else { return true }
        guard let rows else { return false }
        return !rows.contains { $0.deviceID == hardware && $0.registered && $0.active }
    }

    func canConnectForSetup(_ model: AppModel, at now: Date = Date()) -> Bool {
        guard client.authenticated, let hardware = model.cloudHardwareID,
              rows != nil, needsSetup(model),
              retryAfter[hardware].map({ $0 <= now }) ?? true else { return false }
        return !inFlight.contains(hardware) && !model.bluetooth.hasSelection
    }

    @MainActor func refresh() async {
        guard client.authenticated, let account = client.userID else { reset(); return }
        do {
            let received = try await client.deviceRegistrations()
            guard account == client.userID else { return }
            owner = account; rows = received; message = ""
        } catch {
            guard account == client.userID else { return }
            if owner != account { rows = nil }
            message = "网页登记状态暂未更新"
        }
    }

    func apply(_ row: CloudDeviceRegistration, account: String?) {
        guard let account, account == client.userID else { return }
        if owner != account { owner = account; rows = [] }
        rows?.removeAll { $0.deviceID == row.deviceID }
        rows?.append(row)
        message = ""
    }

    @MainActor func ensureRegistered(_ model: AppModel, refreshDevices: () async -> Void) async {
        guard client.authenticated, let account = client.userID,
              let hardware = model.cloudHardwareID,
              model.bluetooth.registrationSupported else { return }
        if owner != account { reset() }
        let registered = rows?.contains { $0.deviceID == hardware && $0.registered && $0.active } ?? false
        guard AutomaticRegistrationPolicy.canAttempt(connected: model.bluetooth.ready,
            supportsProof: model.bluetooth.registrationSupported, authenticated: true,
            registered: registered, inFlight: inFlight.contains(hardware),
            retryAfter: retryAfter[hardware], now: Date()) else { return }
        inFlight.insert(hardware); progress[hardware] = "正在核对设备并同步网页…"
        defer { inFlight.remove(hardware) }
        if rows == nil { await refresh() }
        guard owner == account, let rows else {
            progress[hardware] = nil
            retryAfter[hardware] = Date().addingTimeInterval(30)
            return
        }
        if rows.contains(where: { $0.deviceID == hardware && $0.registered && $0.active }) {
            progress[hardware] = nil
            return
        }
        do {
            let row = try await client.registerDevice(model.bluetooth)
            guard client.userID == account, model.cloudHardwareID == hardware else { return }
            apply(row, account: account)
            progress[hardware] = nil; retryAfter[hardware] = nil
            ActivityDiagnosticLog.shared.record("device_auto_registered", ["device": model.deviceCode, "active": row.active])
            await refreshDevices()
        } catch {
            guard client.userID == account else { return }
            progress[hardware] = error.localizedDescription
            retryAfter[hardware] = Date().addingTimeInterval(30)
            ActivityDiagnosticLog.shared.record("device_auto_registration_failed", ["device": model.deviceCode,
                "code": (error as NSError).code])
        }
    }
}

struct DeviceRegistrationRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var client: HermesClient
    @ObservedObject var store: DeviceRegistrationStore
    private var title: String {
        model.identity == nil ? "手机配对记录 · 尾号 " + model.hardwareTail : model.deviceName
    }
    private var status: String {
        if model.identity == nil { return model.bluetooth.ready ? "正在核对完整设备身份…" : "正在连接并核对设备身份…" }
        if !model.bluetooth.ready { return "正在恢复设备连接…" }
        if !model.bluetooth.registrationSupported { return "设备固件暂不支持安全登记" }
        if !client.authenticated { return "本机可用；云端账号尚未连接" }
        if let hardware = model.cloudHardwareID, let progress = store.progress[hardware] { return progress }
        return "正在自动加入云端…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if model.receiver.latest != nil { SensorStatusView(row: model.activityRow, now: Date()) }
            Text(status).font(.caption).foregroundStyle(.secondary)
            HStack {
                if !model.bluetooth.ready {
                    Button("重新连接") { model.bluetooth.reconnect(userInitiated: true) }
                }
                NavigationLink("查看本机记录") { MonitorView(model: model, hermes: client) }
            }.font(.subheadline)
        }.padding(.vertical, 5)
    }
}

import ActivityKit
import UIKit
import CryptoKit
import Security

/// Sole owner of WineActivity instances: cooling and decanting share one card.
final class FleetActivityCoordinator {
    var onPushToken: ((String?, Date?) -> Void)?
    var onStartTokenChange: (() -> Void)?
    struct RecoveryRequest {
        let previous, token, fleet: String
        let proof: String?
        let sample: Date
        let localExpiry: Bool
        let stillCurrent: @MainActor () -> Bool
    }
    var requestRecovery: ((RecoveryRequest) async -> HermesClient.RecoveryReply?)?
    private var startTokens: Task<Void, Never>?
    private var tokens = TemperatureActivityRecoveryPolicy.StartTokens()
    private var lastAttemptToken: Data?
    private var recent: TemperatureActivityRecoveryPolicy.Sample?
    private var recoveryEpoch = 0
    private var pendingRecoveryEvent = false
    private var requestingRecovery = false
    private var attemptedAt = Date.distantPast
    private var retryAfter = Date.distantPast
    private struct Anchor: Codable {
        var id: String
        var lease: String
        var deadline: Date
        var localExpiry = false
        var claimed = false
        var lifetimeEnd: Date?
    }
    private static let anchorKey = "vinlumis.temperatureRecoveryAnchor.v1"
    private static var proofQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.vinlumis.ios.temperature-recovery",
         kSecAttrAccount as String: "predecessor"]
    }
    private static func storeProof(_ token: String) {
        let data = Data(token.utf8)
        let update = [kSecValueData as String: data]
        if SecItemUpdate(proofQuery as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var item = proofQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }
    private static func predecessorProof(for hash: String) -> String? {
        var query = proofQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let token = String(data: data, encoding: .utf8),
              tokenHash(token) == hash else { return nil }
        return token
    }
    private var anchor: Anchor? = UserDefaults.standard.data(forKey: anchorKey).flatMap { try? JSONDecoder().decode(Anchor.self, from: $0) } {
        didSet {
            if let anchor { UserDefaults.standard.set(try? JSONEncoder().encode(anchor), forKey: Self.anchorKey) }
            else {
                UserDefaults.standard.removeObject(forKey: Self.anchorKey)
                SecItemDelete(Self.proofQuery as CFDictionary)
            }
        }
    }
    static func tokenHash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func apply(_ disposition: TemperatureActivityRecoveryPolicy.Disposition, reason: String) {
        if disposition == .disarm { recent = nil; recoveryEpoch += 1 }
        guard anchor != nil else { return }
        log.record("temperature_recovery_disposition", ["decision": disposition.rawValue, "reason": reason])
        switch disposition {
        case .disarm: anchor = nil
        case .localExpiry: anchor?.localExpiry = true
        case .verifyServerExpiry: break
        }
    }
    private func isLive(_ activity: Activity<WineActivity>) -> Bool {
        activity.activityState == .active || activity.activityState == .stale
    }
    private var survivorID: String?
    private var retiring = Set<String>()
    private func survivor(_ activities: [Activity<WineActivity>]) -> Activity<WineActivity>? {
        let eligible = activities.filter { isLive($0) && !retiring.contains($0.id) && $0.attributes.sessionID == activityID }
        let chosen = TemperatureActivityRecoveryPolicy.survivor(liveIDs: eligible.map(\.id),
                                                                preferred: [anchor?.id, survivorID, activePushActivityID])
        return eligible.first { $0.id == chosen }
    }
    func hasLiveToken(_ token: String) -> Bool {
        guard let anchor, anchor.lease == Self.tokenHash(token) else { return false }
        return Activity<WineActivity>.activities.contains { isLive($0) && $0.id == anchor.id && $0.attributes.sessionID == activityID }
    }
    func recoveryBinding(for token: String, deadline: Date?) -> HermesClient.RecoveryBinding? {
        guard hasLiveToken(token), let deadline, let value = refreshStartToken(source: "lease") else { return nil }
        if anchor?.deadline != deadline { anchor?.deadline = deadline }
        return .init(startTokenHash: Self.tokenHash(Self.hex(value)), fleetID: activityID)
    }
    private func bind(_ token: Data, activity: Activity<WineActivity>, expires: Date) {
        guard activity.attributes.sessionID == activityID, isLive(activity), survivorID == activity.id else { return }
        let value = token.map { String(format: "%02x", $0) }.joined()
        let hash = Self.tokenHash(value)
        if activePushActivityID == activity.id, anchor?.lease == hash { return }
        if anchor?.id != activity.id || anchor?.lease != hash {
            anchor = Anchor(id: activity.id, lease: hash, deadline: .distantPast, lifetimeEnd: expires.addingTimeInterval(10))
        }
        Self.storeProof(value)
        activePushActivityID = activity.id
        onPushToken?(value, expires)
    }
    func receivedBluetoothSample(at sampledAt: Date) {
        guard let anchor else { return }
        let sample = TemperatureActivityRecoveryPolicy.Sample(fleet: activityID, activity: anchor.id, lease: anchor.lease, at: sampledAt)
        guard eligible(sample) else { return }
        if let recent, recent.fleet == sample.fleet, recent.activity == sample.activity,
           recent.lease == sample.lease, recent.at > sample.at { return }
        recent = sample
        resumeRecovery()
    }
    private static func hex(_ value: Data) -> String { value.map { String(format: "%02x", $0) }.joined() }
    @discardableResult private func refreshStartToken(source: String, event: Data? = nil) -> Data? {
        guard #available(iOS 17.2, *) else { return nil }
        let current = Activity<WineActivity>.pushToStartToken
        let before = tokens.selected
        tokens.observe(current: current, event: event)
        let changed = before != tokens.selected
        log.record("temperature_start_token_observed", ["source": source, "currentBytes": current?.count ?? 0,
            "streamBytes": tokens.stream?.count ?? 0, "selectedBytes": tokens.selected?.count ?? 0,
            "bothPresent": current != nil && tokens.stream != nil, "equal": current != nil && current == tokens.stream,
            "rotated": before != nil && tokens.selected != nil && changed],
            throttleKey: changed || event != nil ? nil : "temperature_start_token_" + source, interval: 60)
        return tokens.selected
    }
    private func eligible(_ sample: TemperatureActivityRecoveryPolicy.Sample) -> Bool {
        guard let anchor, UIApplication.shared.applicationState == .background,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              !Activity<WineActivity>.activities.contains(where: { isLive($0) && $0.attributes.sessionID == activityID }) else { return false }
        return sample.matches(fleet: activityID, activity: anchor.id, lease: anchor.lease,
                              deadline: min(anchor.deadline, anchor.lifetimeEnd ?? .distantFuture), now: Date())
    }
    private func resumeRecovery(allowFollowup: Bool = true) {
        guard let sample = recent, eligible(sample), let requestRecovery else { return }
        if requestingRecovery { pendingRecoveryEvent = true; return }
        guard let candidate = refreshStartToken(source: "recovery"),
              TemperatureActivityRecoveryPolicy.mayAttempt(token: candidate, previous: lastAttemptToken,
                  now: Date(), attemptedAt: attemptedAt, retryAfter: retryAfter) else { return }
        requestingRecovery = true
        pendingRecoveryEvent = false
        let epoch = recoveryEpoch
        Task { @MainActor in
            var submitted: Data?
            defer {
                self.requestingRecovery = false
                if (allowFollowup || self.pendingRecoveryEvent), let submitted, self.tokens.selected != submitted {
                    self.resumeRecovery(allowFollowup: false)
                }
            }
            guard self.recoveryEpoch == epoch, let sample = self.recent, self.eligible(sample), let anchor = self.anchor,
                  let token = self.refreshStartToken(source: "prepare"),
                  TemperatureActivityRecoveryPolicy.mayAttempt(token: token, previous: self.lastAttemptToken,
                      now: Date(), attemptedAt: self.attemptedAt, retryAfter: self.retryAfter) else { return }
            submitted = token
            if self.lastAttemptToken != token { self.retryAfter = .distantPast }
            self.lastAttemptToken = token
            self.attemptedAt = Date()
            let outgoing = RecoveryRequest(previous: anchor.lease, token: Self.hex(token), fleet: sample.fleet,
                proof: Self.predecessorProof(for: anchor.lease), sample: sample.at, localExpiry: anchor.localExpiry) { [weak coordinator = self] in
                guard let self = coordinator, self.recoveryEpoch == epoch, self.recent != nil, self.eligible(sample) else { return false }
                return self.refreshStartToken(source: "wire") == token
            }
            self.log.record("temperature_restart_requested", ["localExpiry": anchor.localExpiry])
            let result = await requestRecovery(outgoing)
            guard self.recoveryEpoch == epoch, self.recent != nil, self.anchor?.id == anchor.id,
                  self.anchor?.lease == anchor.lease, self.activityID == sample.fleet,
                  self.refreshStartToken(source: "reply") == token,
                  let result else { return }
            if result.accepted && result.claimed { self.anchor?.claimed = true }
            self.retryAfter = Date().addingTimeInterval(result.retryAfter ?? 0)
        }
    }
    private var pushObservers: [String: Task<Void, Never>] = [:]
    private var activePushActivityID: String?
    private var activityID = UserDefaults.standard.string(forKey: "fleetActivityGeneration") ?? "wine-fleet-local-priority-v2"
    private var lastState: WineActivity.ContentState?
    private var pending: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var newestRevision: String?
    private let log = ActivityDiagnosticLog.shared
    private var dataProbe = ActivityDataProbe()
    private var observed: [String: Task<Void, Never>] = [:]
    private var contentObservers: [String: Task<Void, Never>] = [:]
    private var discovery: Task<Void, Never>?
    private var authorization: Task<Void, Never>?
    private var notificationTokens: [NSObjectProtocol] = []
    private var outstanding: Set<String> = []

    init() {
        LocalTemperatureCache.setFleetGeneration(activityID)
        log.record("coordinator_start")
        if #available(iOS 17.2, *) {
            refreshStartToken(source: "startup")
            startTokens = Task { @MainActor [weak self] in
                for await token in Activity<WineActivity>.pushToStartTokenUpdates {
                    self?.refreshStartToken(source: "stream", event: token)
                    self?.onStartTokenChange?()
                    self?.resumeRecovery()
                }
            }
        }
        discovery = Task { @MainActor [weak self] in
            for activity in Activity<WineActivity>.activities { self?.observe(activity) }
            self?.snapshot("startup")
            for await activity in Activity<WineActivity>.activityUpdates { self?.observe(activity) }
        }
        authorization = Task { @MainActor [weak self] in
            let info = ActivityAuthorizationInfo()
            for await enabled in info.activityEnablementUpdates {
                self?.log.record("authorization_changed", ["enabled": enabled])
            }
        }
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                     UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification,
                     UIApplication.protectedDataWillBecomeUnavailableNotification] {
            notificationTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.snapshot(name.rawValue)
            })
        }
    }
    deinit {
        refreshTimer?.invalidate()
        discovery?.cancel(); authorization?.cancel()
        startTokens?.cancel()
        observed.values.forEach { $0.cancel() }; contentObservers.values.forEach { $0.cancel() }
        pushObservers.values.forEach { $0.cancel() }
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
    }
    private var environment: [String: Any] {
        ["appState": String(describing: UIApplication.shared.applicationState),
         "protectedDataAvailable": UIApplication.shared.isProtectedDataAvailable,
         "authorized": ActivityAuthorizationInfo().areActivitiesEnabled,
         "pendingOperations": outstanding.count]
    }
    private func activityFields(_ activity: Activity<WineActivity>) -> [String: Any] {
        ["id": activity.id, "session": activity.attributes.sessionID,
         "state": String(describing: activity.activityState),
         "revision": activity.content.state.diagnosticRevision ?? "legacy",
         "staleDate": activity.content.staleDate.map { $0.timeIntervalSince1970 as Any } ?? NSNull()]
    }
    private func snapshot(_ reason: String) {
        var fields = environment
        fields["reason"] = reason
        fields["activities"] = Activity<WineActivity>.activities.map(activityFields)
        log.record("lifecycle_snapshot", fields)
    }
    func changeAccount() {
        let previous = activityID
        apply(.disarm, reason: "account_changed")
        retryAfter = .distantPast
        activityID = "wine-fleet-" + UUID().uuidString
        survivorID = nil
        LocalTemperatureCache.setFleetGeneration(activityID)
        UserDefaults.standard.set(activityID, forKey: "fleetActivityGeneration")
        refreshTimer?.invalidate()
        newestRevision = nil
        lastState = nil
        activePushActivityID = nil
        onPushToken?(nil, nil)
        Task { @MainActor in
            for activity in Activity<WineActivity>.activities where activity.attributes.sessionID == previous {
                await self.end(activity, reason: "account_changed", revision: previous)
            }
        }
    }
    private func observe(_ activity: Activity<WineActivity>) {
        let known = Activity<WineActivity>.activities.filter { $0.id != activity.id } + [activity]
        let winner = survivor(known)
        survivorID = winner?.id
        for loser in known where isLive(loser) && loser.id != winner?.id && retiring.insert(loser.id).inserted {
            Task { @MainActor in
                await self.end(loser, reason: "superseded", revision: self.activityID)
                self.retiring.remove(loser.id)
            }
        }
        guard winner?.id == activity.id else { return }
        if anchor?.id != nil, anchor?.id != activity.id {
            apply(.disarm, reason: "new_survivor"); retryAfter = .distantPast
        }
        if observed[activity.id] != nil {
            if let token = activity.pushToken, activePushActivityID != activity.id || anchor == nil {
                let created = UserDefaults.standard.object(forKey: "hermesActivityCreated-" + activity.id) as? Date ?? Date()
                bind(token, activity: activity, expires: created.addingTimeInterval(8*3600-10))
            }
            return
        }
        log.record("activity_observed", activityFields(activity))
        let key = "hermesActivityCreated-" + activity.id
        let created = UserDefaults.standard.object(forKey: key) as? Date ?? Date()
        UserDefaults.standard.set(created, forKey: key)
        let expires = created.addingTimeInterval(8*3600-10)
        if let token = activity.pushToken { bind(token, activity: activity, expires: expires) }
        pushObservers[activity.id] = Task { @MainActor [weak self] in
            for await token in activity.pushTokenUpdates {
                guard activity.activityState == .active || activity.activityState == .stale else { break }
                guard activity.attributes.sessionID == self?.activityID else { continue }
                self?.bind(token, activity: activity, expires: expires)
                self?.log.record("activity_push_token_available", ["id": activity.id, "bytes": token.count])
            }
        }
        observed[activity.id] = Task { @MainActor [weak self] in
            for await state in activity.activityStateUpdates {
                self?.log.record("activity_state", ["id": activity.id, "state": String(describing: state),
                    "revision": activity.content.state.diagnosticRevision ?? "legacy"])
                if state == .ended, let self, self.anchor?.id == activity.id,
                   let lifetime = self.anchor?.lifetimeEnd, Date() >= lifetime {
                    self.apply(.localExpiry, reason: "system_lifetime_ended")
                }
                if state == .dismissed {
                    if let self, let anchor = self.anchor, anchor.id == activity.id {
                        let decision = TemperatureActivityRecoveryPolicy.dismissal(localExpiry: anchor.localExpiry,
                                                                                 deadline: anchor.deadline, now: Date())
                        self.apply(decision, reason: "system_dismissed")
                    }
                    self?.pushObservers.removeValue(forKey: activity.id)?.cancel()
                    if self?.activePushActivityID == activity.id {
                        self?.activePushActivityID = nil
                        self?.onPushToken?(nil, nil)
                    }
                    self?.contentObservers.removeValue(forKey: activity.id)?.cancel()
                    self?.observed.removeValue(forKey: activity.id)
                    break
                }
            }
        }
        contentObservers[activity.id] = Task { @MainActor [weak self] in
            for await content in activity.contentUpdates {
                self?.log.record("system_content_observed", ["id": activity.id,
                    "revision": content.state.diagnosticRevision ?? "legacy"])
            }
        }
    }

    func update(_ devices: [FleetActivityDevice], startIfNeeded: Bool, source: String = "unspecified", coalesceContent: Bool = false,
                onError: @escaping (String) -> Void) {
        let now = Date()
        let rows = FleetActivityDevice.visibleRows(devices, at: now)
        let explicitStop = source == "1203_measurement_stopped" || source.hasSuffix(":user_end")
        if source == "1203_measurement_stopped" || source.hasSuffix(":user_end") {
            if rows.isEmpty { apply(.disarm, reason: "measurement_stopped") }
            else { recent = nil; recoveryEpoch += 1 }
        }
        refreshTimer?.invalidate(); refreshTimer = nil
        // Keep the existing ActivityKit token eligible for short background reconnections.
        // An empty content state contains no device, and the server retains the original
        // ten-minute restart contract. The widget renders only online rows.
        let grace = !explicitStop && rows.isEmpty ? anchor?.deadline : nil
        let graceDeadline = grace.flatMap { $0 > now ? $0 : nil }
        if let deadline = FleetActivityDevice.nextRefresh(rows, at: now) ?? graceDeadline {
            let timer = Timer(timeInterval: max(0.05, deadline.timeIntervalSince(now)), repeats: false) { [weak self] _ in
                self?.update(rows, startIfNeeded: false, source: "temperature_deadline", onError: onError)
            }
            refreshTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        // The cache and deadlines above receive *every* accepted measurement.
        // Only redundant ActivityKit submissions are rate-limited.
        if coalesceContent, !rows.isEmpty { return }
        let first = rows.first
        for change in dataProbe.changes(devices, at: now) {
            var fields = change; fields["source"] = source
            log.record("data_validity", fields)
        }
        var input = environment
        input["source"] = source
        input["devices"] = devices.map { row -> [String: Any] in
            ["code": row.code, "mode": row.mode.rawValue, "valid": row.currentTemperature(at: now) != nil,
             "useMode": row.useMode(at: now).rawValue,
             "manualUseMode": row.manualUseMode?.rawValue ?? "legacy_default",
             "temperature": row.temperature.map { $0 as Any } ?? NSNull(),
             "confirmedAt": row.confirmedAt.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
             "decantEnd": row.decantEnd.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
             "monitoring": row.monitoring]
        }
        input["activities"] = Activity<WineActivity>.activities.map(activityFields)
        log.record("input_snapshot", input, throttleKey: "input_snapshot")
        let state = WineActivity.ContentState(temperature: first?.temperature, target: first?.target ?? 13,
            arrow: first?.arrow ?? "—", status: first?.modeLabel ?? "", confirmedAt: first?.confirmedAt,
            decantEnd: first?.decantEnd, fresh: first?.fresh ?? false,
            deviceName: first?.name, deviceCode: first?.code, fleetDevices: rows)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let refresh = UIApplication.shared.applicationState == .active &&
            UserDefaults.standard.string(forKey: "fleetActivityRenderedBuild") != build
        guard state != lastState || startIfNeeded || refresh || (rows.isEmpty && graceDeadline == nil) else {
            log.record("update_skipped_unchanged", ["source": source], throttleKey: "unchanged:" + source)
            return
        }
        lastState = state
        let revision = UUID().uuidString
        newestRevision = revision
        var submitted = state
        submitted.diagnosticRevision = revision; submitted.diagnosticSubmittedAt = now
        let content = ActivityContent(state: submitted, staleDate: FleetActivityDevice.nextRefresh(rows, at: now) ?? graceDeadline, relevanceScore: rows.isEmpty ? 0 : 100)
        outstanding.insert(revision)
        log.record("operation_queued", ["revision": revision, "source": source, "depth": outstanding.count,
            "startIfNeeded": startIfNeeded, "buildRefresh": refresh,
            "contentBytes": (try? JSONEncoder().encode(submitted).count) ?? -1])
        let previous = pending
        pending = Task { @MainActor [activityID] in
            await previous?.value
            let began = Date()
            self.log.record("operation_started", ["revision": revision, "source": source,
                "queueMS": began.timeIntervalSince(now) * 1000, "environment": self.environment])
            let slow = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                guard let self, self.outstanding.contains(revision) else { return }
                self.log.record("operation_still_pending", ["revision": revision, "source": source,
                    "elapsedMS": Date().timeIntervalSince(began) * 1000, "environment": self.environment])
            }
            defer {
                slow.cancel(); self.outstanding.remove(revision)
                self.log.record("operation_finished", ["revision": revision,
                    "elapsedMS": Date().timeIntervalSince(began) * 1000])
            }
            guard self.newestRevision == revision else { return }
            let existing = Activity<WineActivity>.activities
            existing.forEach(self.observe)
            let unified = self.survivor(existing)
            if rows.isEmpty {
                if let unified, graceDeadline != nil {
                    await unified.update(content)
                    self.record([], action: "offline", build: build)
                    return
                }
                for activity in existing { await self.end(activity, reason: "no_rows", revision: revision) }
                self.record(rows, action: "ended", build: build)
                return
            }
            let needsReplacement = refresh && UserDefaults.standard.string(forKey: "fleetActivityRenderedBuild") != build &&
                UIApplication.shared.applicationState == .active
            if let unified, !needsReplacement {
                self.log.record("update_begin", ["revision": revision, "activity": self.activityFields(unified)])
                await unified.update(content)
                // Returning here is submission evidence, never proof of visible UI.
                self.log.record("update_returned", ["revision": revision, "activity": self.activityFields(unified)])
                self.record(rows, action: "updated", build: build)
            } else if UIApplication.shared.applicationState == .active {
                if self.requestingRecovery || (self.anchor?.claimed == true && Date().timeIntervalSince(self.attemptedAt) < 15) {
                    return
                }
                // Remove legacy per-device/decant cards before creating the sole replacement.
                for activity in existing { await self.end(activity, reason: "replacement", revision: revision) }
                do {
                    self.log.record("create_begin", ["revision": revision, "environment": self.environment])
                    let created = try Activity.request(attributes: WineActivity(sessionID: activityID, deviceName: "驭酒仪"), content: content, pushType: .token)
                    self.observe(created)
                    self.log.record("create_returned", ["revision": revision, "createdAt": Date().timeIntervalSince1970,
                        "activity": self.activityFields(created)])
                    UserDefaults.standard.set(build, forKey: "fleetActivityRenderedBuild")
                    self.record(rows, action: "created", build: build)
                } catch {
                    let error = error as NSError
                    self.log.record("create_failed", ["revision": revision, "domain": error.domain, "code": error.code,
                        "environment": self.environment])
                    self.lastState = nil
                    self.record(rows, action: "create_failed", build: build)
                    onError("实时活动未开启，请检查系统设置")
                }
            } else {
                self.log.record("update_deferred", ["revision": revision, "reason": "no_eligible_create_branch",
                    "startIfNeeded": startIfNeeded, "environment": self.environment])
            }
        }
    }
    private func end(_ activity: Activity<WineActivity>, reason: String, revision: String) async {
        if let previous = anchor, previous.id == activity.id {
            if reason == "no_rows" {
                let decision = TemperatureActivityRecoveryPolicy.endingEmptyFleet(localExpiry: previous.localExpiry,
                    deadline: previous.deadline, now: Date(), isLive: isLive(activity))
                apply(decision, reason: reason)
            } else {
                apply(.disarm, reason: reason)
            }
        }
        log.record("end_begin", ["id": activity.id, "reason": reason, "revision": revision])
        await activity.end(nil, dismissalPolicy: .immediate)
        pushObservers.removeValue(forKey: activity.id)?.cancel()
        if activePushActivityID == activity.id {
            activePushActivityID = nil; onPushToken?(nil, nil)
        }
        log.record("end_returned", ["activity": activityFields(activity), "reason": reason, "revision": revision])
    }
    private func record(_ rows: [FleetActivityDevice], action: String, build: String) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let value: [String: Any] = ["build": build, "action": action, "at": Date().timeIntervalSince1970,
            "activityCount": Activity<WineActivity>.activities.count,
            "devices": rows.map { ["code": $0.code, "mode": $0.mode.rawValue,
                "showsTarget": $0.displayedTarget != nil, "hasCountdown": $0.decantEnd != nil] as [String: Any] }]
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("fleet-activity-status.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

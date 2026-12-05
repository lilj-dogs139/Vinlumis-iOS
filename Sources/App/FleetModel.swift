import SwiftUI
import Combine

final class FleetModel: ObservableObject {
    @Published private(set) var models: [AppModel] = []
    @Published var message = ""
    let discovery = BluetoothMonitor(discoveryOnly: true)
    let product1203: Product1203Client
    let hermes = HermesClient()
    let sharedDevices: SharedDeviceStore
    let statisticsDevices: StatisticsDeviceStore
    let registrations: DeviceRegistrationStore
    let displaySelection = DeviceSelectionStore()
    let personalNames = PersonalDeviceNames()
    private var poller: Timer?
    private var roster = DeviceRoster()
    private let directory: URL
    private var account: String?
    private var url: URL { DeviceAccountStorage(directory: directory, account: account).rosterURL }
    private let pendingRemovals: PendingDeviceRemovals
    private var storageValid = true
    private var switchingAccount = false
    private let fleetActivity = FleetActivityCoordinator()
    private var last1203ActivityRow: FleetActivityDevice?
    private var syncingWine = false
    private var syncingNames = false
    private var sceneForeground = true
    private var lastNonCriticalCloudQuery: Date?
    private var namesSubscription: AnyCancellable?
    private struct CalibrationLeaseState {
        var sessionID: UUID
        var revision: String?
        var deadline: TimeInterval = 0
        var syncing = false
    }
    private var calibrationLeases: [UUID: CalibrationLeaseState] = [:]
    init() {
        sharedDevices = SharedDeviceStore(client: hermes)
        statisticsDevices = StatisticsDeviceStore(client: hermes)
        registrations = DeviceRegistrationStore(client: hermes)
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        account = UserDefaults.standard.string(forKey: "vinlumis.lastDeviceAccountID")
        product1203 = Product1203Client(account: account)
        pendingRemovals = PendingDeviceRemovals(directory: directory)
        if FileManager.default.fileExists(atPath: url.path) {
            do { roster = try DeviceRoster.validated(Data(contentsOf: url)) }
            catch { storageValid = false; message = "设备列表读取失败，已保留原记录" }
        } else if account == nil && !UserDefaults.standard.bool(forKey: "vinlumis.devices-v1.claimed") {
            let oldRoster = directory.appendingPathComponent("devices-v1.json")
            if let data = try? Data(contentsOf: oldRoster),
               let old = try? DeviceRoster.validated(data) { roster = old }
            let legacy = directory.appendingPathComponent("wine-session.json")
            let stored = (try? Data(contentsOf: legacy)).flatMap { try? JSONDecoder().decode(AppModel.Saved.self, from: $0) }
            if roster.devices.isEmpty,
               let id = (stored?.device ?? UserDefaults.standard.string(forKey: "pairedPeripheral")).flatMap(UUID.init(uuidString:)) {
                _ = roster.add(RegisteredDevice(id: id, name: "设备 · " + id.uuidString.suffix(6)))
            }
            if !roster.devices.isEmpty {
                do { try persist(roster) } catch { storageValid = false; message = "旧设备迁移未保存" }
            }
        }
        models = roster.devices.map(makeModel)
        namesSubscription = personalNames.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateFleetActivity(startIfNeeded: false, source: "personal_name") }
        }
        personalNames.onLocalChange = { [weak self] in self?.refreshCloud() }
        discovery.onBroadcast = { [weak self] frame, at in
            self?.models.first(where: { $0.identity?.hardwareID == frame.hardwareID })?
                .acceptBroadcast(frame, at: at)
        }
        hermes.onAccountChanged = { [weak self] account in
            guard let self else { return }
            self.switchAccount(account, verified: true)
            self.sharedDevices.reset()
            self.statisticsDevices.reset()
            self.registrations.reset()
        }
        hermes.onSnapshot = { [weak self] snapshot, reachable in
            guard let self else { return }
            if let snapshot { guard let owner = snapshot.userID, owner == self.account && owner == self.hermes.userID else { return } }
            for model in self.models {
                let deviceSnapshot = snapshot?.devices.first { $0.deviceID == model.cloudHardwareID }
                if let userID = snapshot?.userID {
                    model.prepareWineSync(userID: userID, remote: deviceSnapshot?.wineRecords ?? [])
                }
                model.applyCloud(deviceSnapshot, reachable: reachable)
            }
            self.syncWine()
        }
        fleetActivity.onPushToken = { [weak self] token, expires in Task { @MainActor in self?.hermes.setPush(token: token, expires: expires) } }
        hermes.hasLiveToken = { [weak self] token in self?.fleetActivity.hasLiveToken(token) == true }
        hermes.recoveryBinding = { [weak self] token, deadline in self?.fleetActivity.recoveryBinding(for: token, deadline: deadline) }
        fleetActivity.onStartTokenChange = { [weak self] in Task { @MainActor in await self?.hermes.synchronizeLease() } }
        fleetActivity.requestRecovery = { [weak self] request in
            guard let self else { return nil }
            return await self.hermes.recoverActivity(owner: self.account, recovery: request)
        }
        product1203.onBluetoothTemperature = { [weak self] at in self?.fleetActivity.receivedBluetoothSample(at: at) }
        product1203.onMeasurementChanged = { [weak self] start in
            self?.update1203Activity(startIfNeeded: start)
        }
        Task { @MainActor [weak self] in
            WatchReminderBridge.shared.onPushToken = { [weak self] token, environment in self?.hermes.setWatchPush(token: token, environment: environment) }
            WatchReminderBridge.shared.remoteDelivery = { [weak self] event in await self?.hermes.sendWatchArrival(event) ?? false }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for model in self.models { model.updateActivity(); model.restoreDecantReminder() }
            self.updateFleetActivity(startIfNeeded: true, source: "fleet_startup")
            self.refreshCloud()
        }
    }
    deinit { poller?.invalidate() }
    private var preferences: [HermesDevicePreference] {
        models.compactMap { model in
            guard let hardware = model.cloudHardwareID else { return nil }
            let fallback: HermesDevicePreference.Fallback?
            if model.dataSource == .bluetooth, let at = model.confirmedAt,
               let temperature = model.average, model.validUntil.map({ $0 > Date() }) == true {
                fallback = .init(confirmedAt: at, temperature: temperature, arrow: model.arrow,
                    activity: model.activity())
            } else { fallback = nil }
            return .init(id: model.id.uuidString, hardwareID: hardware, target: model.session.target,
                decantTarget: model.session.decantTarget,
                monitoring: model.session.monitoring, decantStarted: model.session.decantStarted,
                decantEnd: model.session.decantEnd, prefersDecantPresentation: false, fallback: fallback,
                reminderTarget: TemperatureArrival.validTarget(model.session.reminderTarget), remindersEnabled: model.session.remindersEnabled == true,
                bluetoothPresentUntil: model.bluetooth.ready ? Date().addingTimeInterval(90) : nil,
                lastBluetoothAt: model.latestBluetoothAt,
                arrivalConfigurationID: model.session.reminderID,
                arrivalEventID: model.session.arrivalEventID,
                arrivalEventAt: model.session.arrivalEventAt)
        }
    }
    func setSceneForeground(_ active: Bool) {
        sceneForeground = active
        product1203.setForeground(active)
        poller?.invalidate(); poller = nil
        for model in models { model.setSceneForeground(active) }
        if active { refreshCloud(force: false) }
    }
    private func scheduleCloudQuery(at deadline: Date?) {
        poller?.invalidate(); poller = nil
        guard sceneForeground, let deadline else { return }
        let delay = max(0.05, deadline.timeIntervalSinceNow)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.refreshCloud(force: false)
        }
        poller = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func refreshCloud(force: Bool = true) {
        if !storageValid { switchAccount(account) }
        let required = models.filter { $0.bluetooth.allowsAutomaticConnection }
        let allRequiredHealthy = required.allSatisfy { $0.bluetooth.ready }
        let now = Date()
        let decision = MonitoringPowerPolicy.evaluate(.init(
            knownDevice: !models.isEmpty, subscriptionHealthy: allRequiredHealthy,
            discoveryPurpose: .none, discoveryStartedAt: nil,
            scene: sceneForeground ? .foreground : .background,
            remoteViewing: !allRequiredHealthy,
            lastNonCriticalCloudQuery: lastNonCriticalCloudQuery,
            explicitRefresh: force, now: now))
        guard decision.shouldQuery else {
            scheduleCloudQuery(at: decision.nextCloudQuery)
            return
        }
        poller?.invalidate(); poller = nil
        lastNonCriticalCloudQuery = now
        Task { @MainActor in
            await hermes.poll(preferences)
            await registrations.refresh()
            syncMemberships()
            await syncPendingRemovals()
            await syncPendingNames()
            for model in models { autoRegister(model) }
            // An existing local device may predate cloud membership. Verify
            // one account/device at a time instead of occupying every radio
            // connection merely to observe it.
            if models.filter({ $0.bluetooth.hasSelection }).count < 2 {
                if let model = models.first(where: { $0.identity == nil && !$0.bluetooth.hasSelection && $0.bluetooth.allowsAutomaticConnection }) {
                    model.bluetooth.reconnect()
                } else if let model = models.first(where: { $0.bluetooth.allowsAutomaticConnection && registrations.canConnectForSetup($0) }) {
                    model.bluetooth.reconnect()
                }
            }
            self.refreshCloud(force: false)
        }
    }
    private func syncWine() {
        guard !syncingWine, hermes.authenticated, let userID = hermes.userID else { return }
        syncingWine = true
        Task { @MainActor in
            defer { syncingWine = false }
            var changed = false
            for model in models {
                model.prepareWineSync(userID: userID, remote: [])
                for record in model.wineRecords.filter({ $0.pending && $0.owner == userID }) {
                    do {
                        try await hermes.saveWineRecord(record)
                        model.acknowledgeWine(record, userID: userID); changed = true
                    } catch { model.wineSyncStatus = error.localizedDescription; break }
                }
            }
            if changed { await hermes.poll(preferences) }
        }
    }
    private func makeModel(_ device: RegisteredDevice) -> AppModel {
        let model = AppModel(device: device, account: account)
        model.onBluetoothTemperature = { [weak self, weak model] at in
            guard let self, let model, self.models.contains(where: { $0 === model }) else { return }
            self.fleetActivity.receivedBluetoothSample(at: at)
        }
        model.onWineChanged = { [weak self] in self?.syncWine() }
        model.onActivityChanged = { [weak self, weak model] start, source in
            self?.updateFleetActivity(startIfNeeded: start, source: "\(model?.deviceCode ?? "unknown"):\(source)")
        }
        model.onCalibrationSessionChanged = { [weak self, weak model] owned in
            guard let self, let model else { return }
            self.updateCalibrationMaintenance(for: model, owned: owned)
        }
        model.onIdentityChanged = { [weak self] identity in
            guard let self, self.storageValid else { return }
            self.displaySelection.resolveIdentity(id: device.id, hardwareID: "i53_" + identity.hardwareID.lowercased())
            var next = self.roster
            guard next.updateIdentity(identity, for: device.id) else { return }
            do { try self.persist(next); self.roster = next }
            catch { self.message = "编号已从设备读取，但手机保存失败" }
        }
        model.onIdentityVerified = { [weak self, weak model] _ in
            guard let self, let model else { return }
            self.autoRegister(model)
        }
        model.bluetooth.authorizeOperation = { [weak self, weak model] in
            guard let self, let model, let account = self.account,
                  self.models.contains(where: { $0 === model }),
                  let hardware = model.cloudHardwareID,
                  !self.pendingRemovals.contains(accountID: account, hardwareID: hardware) else {
                throw DeviceOperationError.expired
            }
            let current = self.registrations.rows?.first { $0.deviceID == hardware }
            guard current?.active != false,
                  let instance = current?.instanceID ?? self.roster.devices.first(where: { $0.id == model.id })?.instanceID,
                  let resume = DeviceOperationChallenge.resume(instanceID: instance) else {
                throw DeviceOperationError.expired
            }
            let bluetooth = model.bluetooth
            _ = try? await bluetooth.accessExchange(BluetoothMonitor.accessGrant, data: resume)
            try await bluetooth.refreshOperationState()
            if (bluetooth.operationState?.remaining(at: ProcessInfo.processInfo.systemUptime) ?? 0) > 300 { return }
            if !self.hermes.authenticated,
               (bluetooth.operationState?.remaining(at: ProcessInfo.processInfo.systemUptime) ?? 0) > 0 { return }
            let data = try await bluetooth.accessExchange(BluetoothMonitor.accessGrant)
            guard let challenge = DeviceOperationChallenge(data), challenge.hardwareID == hardware else {
                throw RegistrationError.invalid
            }
            do {
                let grant = try await self.hermes.operationGrant(challenge, instanceID: instance)
                guard self.account == account, self.models.contains(where: { $0 === model }) else { throw RegistrationError.changedAccount }
                _ = try await bluetooth.accessExchange(BluetoothMonitor.accessGrant, data: grant)
                try await bluetooth.refreshOperationState()
            } catch {
                // Temporary network loss may use the existing device-confirmed
                // lease, never extend it or ignore an explicit server rejection.
                if HermesClient.temporaryOperationFailure(error), self.account == account,
                   (bluetooth.operationState?.remaining(at: ProcessInfo.processInfo.systemUptime) ?? 0) > 0 { return }
                throw error
            }
        }
        return model
    }

    private func updateCalibrationMaintenance(for model: AppModel, owned: Bool) {
        if !owned {
            let prior = calibrationLeases.removeValue(forKey: model.id)
            model.bluetooth.setCalibrationMaintenanceConfirmed(false)
            guard let prior, let revision = prior.revision,
                  let hardware = model.cloudHardwareID else { return }
            Task { @MainActor [weak self] in
                _ = try? await self?.hermes.calibrationMaintenance(
                    deviceID: hardware, sessionID: prior.sessionID,
                    revision: revision, active: false)
            }
            return
        }
        guard let hardware = model.cloudHardwareID else {
            model.bluetooth.setCalibrationMaintenanceConfirmed(false)
            return
        }
        var lease = calibrationLeases[model.id] ?? CalibrationLeaseState(sessionID: UUID())
        let now = ProcessInfo.processInfo.systemUptime
        if lease.deadline <= now {
            model.bluetooth.setCalibrationMaintenanceConfirmed(false)
        }
        switch HermesCalibrationLeasePolicy.action(
                owned: owned, syncing: lease.syncing,
                deadline: lease.deadline, now: now) {
        case .wait:
            return
        case .hold:
            model.bluetooth.setCalibrationMaintenanceConfirmed(true,
                validForSeconds: lease.deadline - now)
            return
        case .start:
            lease.revision = nil
        case .renew:
            break
        }
        lease.syncing = true
        calibrationLeases[model.id] = lease
        let expectedSession = lease.sessionID
        Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            let requestStartedAt = ProcessInfo.processInfo.systemUptime
            do {
                let result = try await self.hermes.calibrationMaintenance(
                    deviceID: hardware, sessionID: expectedSession,
                    revision: lease.revision, active: true)
                guard model.bluetooth.calibrationSessionOwned,
                      self.calibrationLeases[model.id]?.sessionID == expectedSession,
                      result.sessionID.caseInsensitiveCompare(expectedSession.uuidString) == .orderedSame else { return }
                let monotonicNow = ProcessInfo.processInfo.systemUptime
                let deadline = HermesCalibrationLeasePolicy.deadline(
                    now: requestStartedAt, validForSeconds: result.expiresIn)
                let confirmed = HermesCalibrationLeasePolicy.isConfirmed(
                    owned: model.bluetooth.calibrationSessionOwned,
                    serverConfirmed: result.active,
                    deadline: deadline, now: monotonicNow)
                self.calibrationLeases[model.id] = .init(sessionID: expectedSession,
                    revision: result.revision, deadline: deadline ?? 0, syncing: false)
                model.bluetooth.setCalibrationMaintenanceConfirmed(confirmed,
                    validForSeconds: deadline.map { max(0, $0 - monotonicNow) })
            } catch {
                guard self.calibrationLeases[model.id]?.sessionID == expectedSession else { return }
                self.calibrationLeases[model.id]?.syncing = false
                model.bluetooth.setCalibrationMaintenanceConfirmed(false)
            }
        }
    }
    private func autoRegister(_ model: AppModel) {
        Task { @MainActor in
            guard self.models.contains(where: { $0 === model }),
                  !(self.account.map { account in
                      model.cloudHardwareID.map { self.pendingRemovals.contains(accountID: account, hardwareID: $0) } ?? false
                  } ?? false) else { return }
            guard model.bluetooth.ready else { return }
            if !hermes.authenticated {
                model.bluetooth.releaseAfterIdle(delay: 10)
                return
            }
            if registrations.rows == nil || registrations.needsSetup(model) {
                await registrations.ensureRegistered(model) { [weak self] in
                    guard let self else { return }
                    self.syncMemberships()
                    await self.statisticsDevices.refresh(force: true)
                }
            }
            if model.bluetooth.accessSupported { try? await model.bluetooth.ensureOperationAccess() }
            if model.bluetooth.ready { model.bluetooth.releaseAfterIdle() }
        }
    }
    func switchAccount(_ newAccount: String?, verified: Bool = false) {
        let changed = account != newAccount
        let resumeGuest = verified && newAccount != nil && (!changed || account == nil)
        guard !switchingAccount, changed || !storageValid || resumeGuest else { return }
        switchingAccount = true
        defer {
            switchingAccount = false
            updateFleetActivity(startIfNeeded: true, source: "account_changed")
        }
        if changed {
            fleetActivity.changeAccount()
            LocalTemperatureCache.clear()
            for model in models { model.suspendForAccountChange() }
            models = []
            roster = DeviceRoster()
            account = newAccount
            UserDefaults.standard.set(newAccount, forKey: "vinlumis.lastDeviceAccountID")
            product1203.resetAccount(to: newAccount)
            last1203ActivityRow = nil
            personalNames.switchAccount(newAccount)
            statisticsDevices.reset(); registrations.reset()
        }
        if resumeGuest { product1203.resumeGuestMeasurementIfNeeded() }
        guard changed || !storageValid else { return }
        let storage = DeviceAccountStorage(directory: directory, account: newAccount)
        do {
            try storage.importLegacyIfNeeded()
            let next = FileManager.default.fileExists(atPath: storage.rosterURL.path)
                ? try DeviceRoster.validated(Data(contentsOf: storage.rosterURL)) : DeviceRoster()
            roster = next
            models = next.devices.map(makeModel)
            storageValid = true
        } catch {
            storageValid = false
            message = "账号设备列表暂时无法读取，稍后重试"
        }
    }
    private func syncMemberships() {
        guard storageValid, let rows = registrations.rows, !rows.isEmpty else { return }
        var next = roster
        var changed = false
        for row in rows where row.active {
            if let account, pendingRemovals.contains(accountID: account, hardwareID: row.deviceID) { continue }
            if let instanceID = row.instanceID {
                changed = next.updateInstance(instanceID, for: row.deviceID) || changed
                if let model = models.first(where: { $0.cloudHardwareID == row.deviceID }) {
                    personalNames.learn(row, localID: model.id)
                }
            }
        }
        guard changed else { return }
        do { try persist(next); roster = next }
        catch { message = "设备使用关系尚未保存到手机" }
    }
    @MainActor private func syncPendingNames() async {
        guard !syncingNames, let account, hermes.authenticated,
              hermes.userID == account else { return }
        syncingNames = true
        defer { syncingNames = false }
        for (hardwareID, pending) in personalNames.pending {
            guard !pendingRemovals.contains(accountID: account, hardwareID: hardwareID),
                  let model = models.first(where: { $0.cloudHardwareID == hardwareID }) else { continue }
            do {
                let result = try await hermes.setPersonalName(pending.name, hardwareID: hardwareID,
                                                               instanceID: pending.instanceID)
                guard hermes.userID == account else { return }
                personalNames.acknowledge(result, localID: model.id)
                registrations.apply(result, account: account)
            } catch {
                ActivityDiagnosticLog.shared.record("personal_name_sync_failed", ["status": (error as NSError).code])
            }
        }
    }
    @MainActor private func syncPendingRemovals() async {
        guard let account, hermes.authenticated, hermes.userID == account,
              let remoteRows = registrations.rows else { return }
        for entry in pendingRemovals.entries where entry.accountID == account {
            do {
                let remote = remoteRows.first { $0.deviceID == entry.hardwareID }
                if let remote, remote.active {
                    // A different account phone may have rejoined after this
                    // local delete. Its newer instance must remain untouched.
                    if entry.instanceID == nil, let joined = remote.joinedAt,
                       let deleted = entry.deletedAt, joined > deleted {
                        try pendingRemovals.remove(entry)
                        continue
                    }
                    guard let instance = entry.eligibleInstance(currentID: remote.instanceID,
                                                                joinedAt: remote.joinedAt) else { continue }
                    try await hermes.removeDevice(entry.hardwareID, instanceID: instance)
                }
                guard hermes.userID == account else { return }
                try pendingRemovals.remove(entry)
                await registrations.refresh()
                await statisticsDevices.refresh(force: true)
            } catch {
                message = "设备已从手机移除；云端删除将在联网后重试"
                return
            }
        }
    }
    private var measurementActivityRow: FleetActivityDevice? {
        guard let measurement = product1203.activityMeasurement else { return nil }
        let sample = measurement.sample
        let target = sample?.targetMilli.map { Double($0) / 1000 }
        let name = measurement.name
        var row = FleetActivityDevice(id: FleetActivityDevice.product1203Prefix + measurement.id.uuidString,
            name: name, code: name,
            temperature: sample?.wineTemperature, arrow: "—", confirmedAt: sample?.received,
            fresh: sample?.wineTemperature != nil && !measurement.linkInterrupted, monitoring: true, target: target ?? 0,
            decantEnd: nil, finished: false, validUntil: sample?.received.addingTimeInterval(15),
            dataSource: "bluetooth", manualUseMode: .temperature, deviceTarget: target)
        if let valid = measurement.lastValid, let temperature = valid.wineTemperature {
            row.lastLocalReading = .init(temperature: temperature, sampledAt: valid.received)
            if row.deviceTarget == nil { row.deviceTarget = valid.targetMilli.map { Double($0) / 1000 } }
        }
        return row
    }

    private func update1203Activity(startIfNeeded: Bool) {
        let next = measurementActivityRow
        // Refresh unchanged temperatures before expiry without queuing every radio frame.
        if !startIfNeeded, let next, let previous = last1203ActivityRow, next.fresh && previous.fresh,
           next.id == previous.id, next.name == previous.name, next.temperature == previous.temperature,
           next.deviceTarget == previous.deviceTarget, let at = next.confirmedAt, let last = previous.confirmedAt,
           at >= last, at.timeIntervalSince(last) < 7 {
            updateFleetActivity(startIfNeeded: false, source: "1203_measurement", coalesceContent: true)
            return
        }
        let stopped = next == nil && last1203ActivityRow != nil
        updateFleetActivity(startIfNeeded: startIfNeeded, source: stopped ? "1203_measurement_stopped" : "1203_measurement")
    }

    private func updateFleetActivity(startIfNeeded: Bool, source: String = "fleet_change", coalesceContent: Bool = false) {
        guard !switchingAccount else { return }
        var rows = models.map { model in
            var row = model.activityRow
            row.code = personalNames.shortName(for: model)
            row.name = personalNames.displayName(for: model)
            return row
        }
        let current = measurementActivityRow
        if !coalesceContent { last1203ActivityRow = current }
        if let current { rows.append(current) }
        rows = LocalTemperatureCache.save(rows, connected: Set(models.filter { $0.bluetooth.ready }.map { $0.id.uuidString }),
            bluetoothUnavailable: Set(models.filter { !$0.bluetooth.isPoweredOn }.map { $0.id.uuidString }), at: Date())
        Task { @MainActor [weak self, rows, owner = account] in
            guard let self, self.account == owner else { return }
            self.hermes.setTemperatureLease(rows, owner: owner)
        }
        fleetActivity.update(rows, startIfNeeded: startIfNeeded, source: source, coalesceContent: coalesceContent) { [weak self] in self?.message = $0 }
        guard source != "1203_measurement" && source != "1203_measurement_stopped" else { return }
        Task { @MainActor in
            hermes.setPreferences(preferences)
            if !source.contains("timer") && !source.contains("hermes") {
                await hermes.synchronize()
            }
        }
    }
    func refreshActivities() {
        for model in models { model.updateActivity(); model.restoreDecantReminder() }
        updateFleetActivity(startIfNeeded: true, source: "scene_active")
        refreshCloud()
    }
    func setDecantPresentation(_ value: Bool) {
        for model in models { model.setDecantPresentation(value) }
    }
    private func persist(_ value: DeviceRoster) throws {
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func isPendingRemoval(_ hardwareID: String) -> Bool {
        account.map { pendingRemovals.contains(accountID: $0, hardwareID: hardwareID) } ?? false
    }
    @discardableResult func add(_ device: BluetoothMonitor.Device) -> Bool {
        guard storageValid else { return false }
        var next = roster
        guard next.add(RegisteredDevice(id: device.id, name: device.name)) else {
            message = "这台设备已在列表中，或当前已管理4台"; return false
        }
        do {
            try persist(next); roster = next
            // Adding to My Devices is complete once the roster is saved.
            // Identity discovery and cloud registration continue independently.
            message = ""
            let model = makeModel(RegisteredDevice(id: device.id, name: device.name))
            models.append(model)
            model.select(device)
            updateFleetActivity(startIfNeeded: false)
            return true
        } catch { message = "设备未添加：列表保存失败"; return false }
    }
    @MainActor func remove(_ model: AppModel) async {
        do {
            try model.backupBeforeRemoval()
            let existing = roster.devices.first { $0.id == model.id }
            let hardware = model.cloudHardwareID
            let instance = existing?.instanceID ?? registrations.rows?.first(where: { $0.deviceID == hardware })?.instanceID
            let pending = account.flatMap { account in hardware.map {
                PendingDeviceRemoval(accountID: account, hardwareID: $0, instanceID: instance)
            } }
            if let pending { try pendingRemovals.add(pending) }
            var next = roster; next.remove(model.id)
            do { try persist(next) }
            catch {
                if let pending { try? pendingRemovals.remove(pending) }
                throw error
            }
            model.deactivate()
            model.clearRemovedDeviceState()
            personalNames.forget(model.id, hardwareID: hardware)
            models.removeAll { $0.id == model.id }; roster = next
            updateFleetActivity(startIfNeeded: false)
            statisticsDevices.reset(); refreshCloud()
            message = pending != nil ? "设备已从手机移除，云端历史保留。" :
                "设备已从手机移除；云端使用关系需联网核对。"
        } catch { message = "未移除设备：" + error.localizedDescription }
    }
}

struct FleetView: View {
    @ObservedObject var fleet: FleetModel
    @ObservedObject private var client: HermesClient
    @ObservedObject private var statistics: StatisticsDeviceStore
    @ObservedObject private var registrations: DeviceRegistrationStore
    @ObservedObject private var selection: DeviceSelectionStore
    @ObservedObject private var names: PersonalDeviceNames
    @ObservedObject private var probes: Product1203Client
    @State private var addPresented = false
    @State private var addedProbe: UUID?
    @State private var removing: AppModel?
    @State private var currentTime = Date()
    @Environment(\.scenePhase) private var scenePhase
    init(fleet: FleetModel) {
        self.fleet = fleet; self.client = fleet.hermes
        self.probes = fleet.product1203
        self.statistics = fleet.statisticsDevices; self.registrations = fleet.registrations
        self.selection = fleet.displaySelection; self.names = fleet.personalNames
    }
    private func key(_ model: AppModel) -> String { DeviceDisplaySelection.pairedKey(id: model.id, hardwareID: model.cloudHardwareID) }
    private func remoteDevices(at now: Date) -> [StatisticsDevice] {
        statistics.knownDevices().filter { device in
            !fleet.models.contains { $0.cloudHardwareID == device.id } &&
            !fleet.isPendingRemoval(device.id)
        }
    }
    private func remoteRegistrations(at now: Date) -> [CloudDeviceRegistration] {
        let known = Set(statistics.knownDevices().map(\.id))
        return (registrations.rows ?? []).filter { row in
            row.active && row.registered && !known.contains(row.deviceID) &&
            !fleet.models.contains { $0.cloudHardwareID == row.deviceID } &&
            !fleet.isPendingRemoval(row.deviceID)
        }
    }
    private func options(at now: Date) -> [DeviceDisplayOption] {
        let paired = fleet.models.map { model in
            DeviceDisplayOption(id: key(model),
                title: names.displayName(for: model), code: names.shortName(for: model),
                subtitle: names.displayName(for: model))
        }
        let remote = remoteDevices(at: now).map { device in
            DeviceDisplayOption(id: device.selectionID, title: device.baseName, code: device.personalName ?? device.number,
                subtitle: "云端设备")
        }
        let registrationOnly = remoteRegistrations(at: now).map { row in
            DeviceDisplayOption(id: "device:" + row.deviceID,
                title: "驭酒仪 " + (row.personalName ?? row.number),
                code: row.personalName ?? row.number, subtitle: "云端数据读取中")
        }
        let localProbes = probes.knownProbeIDs.map { id in
            let title = probes.knownTitle(id)
            return DeviceDisplayOption(id: "1203:" + id.uuidString, title: title, code: title, subtitle: "测温")
        }
        var owned = (paired + remote + registrationOnly + localProbes).sorted { ($0.code, $0.id) < ($1.code, $1.id) }
        var copies: [String: Int] = [:]
        for index in owned.indices {
            let base = owned[index].title
            let ordinal = (copies[base] ?? 0) + 1
            copies[base] = ordinal
            if ordinal > 1 {
                owned[index].title = base + " · 副本\(ordinal)"
                owned[index].code += " · \(ordinal)"
            }
        }
        return owned
    }
    var body: some View {
        NavigationStack {
            let choices = options(at: currentTime)
            let choiceByID = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0) })
            let focused = choices.contains { $0.id == selection.preference.focused } ? selection.preference.focused : nil
            let selected = Set(focused.map { [$0] } ?? choices.map(\.id))
            List {
                if !choices.isEmpty {
                    Section {
                        DeviceFocusBar(selection: selection, options: choices)
                    }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
                Section("我的设备") {
                    ForEach(probes.knownProbeIDs.filter { selected.contains("1203:" + $0.uuidString) }, id: \.self) { id in
                        NavigationLink { Product1203MonitorView(client: probes, id: id) } label: {
                            if let row = probes.rows.first(where: { $0.id == id }) { Product1203DeviceRow(row: row) }
                            else {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack { Text("—"); Spacer(); Text(probes.knownTargetLabel(id)) }
                                    Text(probes.knownTitle(id) + " · 测温").font(.subheadline)
                                }.foregroundStyle(.secondary).padding(.vertical, 5)
                            }
                        }
                    }
                    ForEach(fleet.models.filter { selected.contains(key($0)) }) { model in
                        NavigationLink { MonitorView(model: model, hermes: fleet.hermes, names: names) } label: {
                            // AppModel already selects Hermes or BLE by validity.
                            // Catalog presence must not replace the row or mask a
                            // live BLE reading with an empty cloud summary.
                            DeviceSummary(model: model,
                                shortName: choiceByID[key(model)]?.code ?? names.shortName(for: model),
                                now: currentTime)
                        }
                            .swipeActions { Button("移除", role: .destructive) { removing = model } }
                    }
                    ForEach(remoteDevices(at: currentTime).filter { selected.contains($0.selectionID) }) { device in
                        NavigationLink { StatisticsDeviceView(store: statistics, client: client, deviceID: device.id) }
                            label: {
                                if statistics.devices(at: currentTime).contains(where: { $0.id == device.id }) {
                                    StatisticsDeviceRow(device: device, now: currentTime,
                                                        title: choiceByID[device.selectionID]?.title)
                                } else {
                                    StatisticsDevicePlaceholderRow(device: device,
                                                                   title: choiceByID[device.selectionID]?.title)
                                }
                            }
                    }
                    ForEach(remoteRegistrations(at: currentTime).filter { selected.contains("device:" + $0.deviceID) }) { row in
                        NavigationLink { StatisticsDeviceView(store: statistics, client: client, deviceID: row.deviceID) }
                            label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(choiceByID["device:" + row.deviceID]?.title ?? "驭酒仪 " + row.number)
                                        .font(.headline)
                                    Text("云端数据读取中").font(.caption).foregroundStyle(.secondary)
                                }.padding(.vertical, 6)
                            }
                    }
                    if choices.isEmpty {
                        if statistics.loading { ProgressView("正在读取设备") }
                        else { Text("点击＋添加附近的驭酒仪").foregroundStyle(.secondary) }
                    }
                    if !statistics.message.isEmpty {
                        Button(statistics.message + " · 重试") { Task { await statistics.refresh(force: true) } }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if fleet.models.count < DeviceRoster.capacity {
                    let nearby = fleet.discovery.devices.filter { device in !fleet.models.contains { $0.id == device.id } }
                    if nearby.count == 1, let device = nearby.first {
                        Section {
                            Button("添加" + DeviceIdentity.fallbackName(device.name)) { fleet.add(device) }
                        }
                    }
                }
                if !fleet.message.isEmpty { Text(fleet.message).font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("Vinlumis").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { addPresented = true } label: {
                            Image(systemName: "plus").accessibilityLabel("添加附近设备")
                        }
                    }
                }
                .sheet(isPresented: $addPresented) {
                    NavigationStack {
                        AddNearbyDeviceView(fleet: fleet, scanner: fleet.discovery, probes: probes) { id in
                            addPresented = false
                            addedProbe = id
                        }
                    }
                        .presentationDetents([.medium, .large])
                }
                .navigationDestination(item: $addedProbe) { id in Product1203MonitorView(client: probes, id: id) }
                .refreshable { fleet.refreshCloud(); await statistics.refresh(force: true) }
                .alert("移除此设备？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                    Button("取消", role: .cancel) { removing = nil }
                    Button("删除设备", role: .destructive) { if let removing { Task { await fleet.remove(removing) } }; removing = nil }
                } message: { Text("从我的设备移除并停止本机连接和提醒。云端同步后，之前的观察可在网页「历史设备」查看。") }
        }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                currentTime = Date()
                fleet.product1203.expireNearby(at: currentTime)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { break }
                    currentTime = Date()
                    fleet.product1203.expireNearby(at: currentTime)
                }
            }
            .task(id: client.userID) {
                if let account = client.userID { fleet.switchAccount(account) }
                selection.switchAccount(client.userID)
                names.switchAccount(client.userID)
                statistics.reset()
                registrations.reset()
                await registrations.refresh()
                for model in fleet.models {
                    if let hardware = model.cloudHardwareID { selection.resolveIdentity(id: model.id, hardwareID: hardware) }
                }
                while !Task.isCancelled {
                    if scenePhase == .active { await statistics.refresh() }
                    let interval: Double = statistics.catalog.map { Date().timeIntervalSince($0.receivedAt) >= 50 ? 5 : 30 } ?? 5
                    do { try await Task.sleep(for: .seconds(interval)) } catch { break }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                fleet.setSceneForeground(phase == .active)
                if phase == .background, let target = fleet.product1203.session { fleet.product1203.close(target) }
                if phase == .active { fleet.refreshActivities(); Task { await statistics.refresh(); await registrations.refresh() } }
                else { fleet.sharedDevices.hide() }
            }
            .onAppear { fleet.setSceneForeground(scenePhase == .active) }
    }
}
private struct DeviceSummary: View {
    @ObservedObject var model: AppModel
    let shortName: String
    // The parent tick redraws expired readings even without a new packet.
    let now: Date
    var body: some View {
        let row = model.activityRow
        // A newly received sample can be newer than the parent's cached tick.
        // Evaluate the captured row at render time, keeping its expiry rules.
        let renderTime = Date()
        VStack(alignment: .leading, spacing: 6) {
            SensorStatusView(row: row, now: renderTime, displayCode: shortName)
        }.padding(.vertical, 5)
    }
}
private struct AddNearbyDeviceView: View {
    @ObservedObject var fleet: FleetModel
    @ObservedObject var scanner: BluetoothMonitor
    @ObservedObject var probes: Product1203Client
    let selectProbe: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            ForEach(probes.rows) { row in
                Button { selectProbe(row.id) } label: { Product1203DeviceRow(row: row) }
                    .disabled(!row.isFresh(at: Date()))
            }
            if let issue = probes.scanIssue { Text(issue).foregroundStyle(.secondary) }
            ForEach(scanner.devices.filter { device in !fleet.models.contains { $0.id == device.id } }) { device in
                Button(DeviceIdentity.fallbackName(device.name)) {
                    if fleet.add(device) { dismiss() }
                }
            }
            if scanner.devices.isEmpty && probes.rows.isEmpty { Text("正在搜索附近的驭酒仪").foregroundStyle(.secondary) }
            if !fleet.message.isEmpty { Text(fleet.message).font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("添加附近设备").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear(perform: scanner.scan)
    }
}

struct AccountMoreView: View {
    @ObservedObject var client: HermesClient
    @ObservedObject var shared: SharedDeviceStore
    let refresh: () -> Void
    var body: some View {
        List {
            Section {
                Label(client.authenticated ? "Aivo 已连接" : "未连接账号 · 本机设备可用",
                      systemImage: client.authenticated ? "checkmark.circle.fill" : "person.crop.circle")
                    .foregroundStyle(client.authenticated ? .green : .secondary)
            }
            NavigationLink { HermesSettingsView(client: client, refresh: refresh) } label: {
                Label("账号", systemImage: "person.crop.circle")
            }
            Section("更多") {
                NavigationLink { SharedDevicesView(client: client, store: shared) } label: {
                    Label("远程观察", systemImage: "cloud")
                }
            }
        }.navigationTitle("我的")
    }
}

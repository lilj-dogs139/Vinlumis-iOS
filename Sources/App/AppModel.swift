import SwiftUI
import Combine
import UserNotifications

final class AppModel: ObservableObject, Identifiable {
    let id: UUID
    private let originalName: String
    @Published private(set) var identity: DeviceIdentity?
    var deviceName: String { identity?.name ?? DeviceIdentity.fallbackName(originalName) }
    var deviceCode: String { identity?.code ?? DeviceIdentity.fallbackCode(originalName) }
    var hardwareTail: String { identity.map { String($0.hardwareID.suffix(4)) } ?? (DeviceIdentity.validAdvertisement(originalName) ? String(originalName.suffix(4)) : "待确认") }
    var onIdentityChanged: ((DeviceIdentity) -> Void)?
    var onIdentityVerified: ((DeviceIdentity) -> Void)?
    var onActivityChanged: ((Bool, String) -> Void)?
    var onBluetoothTemperature: ((Date) -> Void)?
    var onCalibrationSessionChanged: ((Bool) -> Void)?
    let bluetooth: BluetoothMonitor
    @Published var session = WineSession()
    @Published var receiver = StreamReceiver()
    private var broadcast = BroadcastReceiver()
    private var lastObservedBroadcastBootID: UInt32?
    private var lastObservedBroadcastSequence: UInt32?
    @Published private(set) var cloud: HermesSnapshot.Device?
    private var cloudReachable = false
    private var cloudHistory: [WinePoint] = []
    var chartPoints: [WinePoint] { session.points }
    var cloudHardwareID: String? { identity.map { "i53_" + $0.hardwareID.lowercased() } }
    @Published var message = "连接设备后开始监测"
    @Published var reminderStatus = ""
    @Published private(set) var wineRecords: [ClientWineRecord] = []
    private var wineUserID: String?
    private var wineIdentityRevoked = false
    private var savedGas: GasTrend?
    @Published private(set) var observationHistories: [ObservationHistory] = []
    @Published private(set) var observationEvents: [ObservationEvent] = []
    @Published var historyStatus = ""
    @Published var wineSyncStatus = ""
    var onWineChanged: (() -> Void)?
    @Published var targetDraft = 13.0
    @Published var decantTargetDraft = 16.0
    @Published private(set) var prefersDecantPresentation = false
    @Published private(set) var manualUseMode: DeviceUseMode?
    @Published private(set) var detailModeError = ""
    @Published private(set) var retryDetailMode: DeviceUseMode?
    @Published private(set) var pendingDetailMode: DeviceUseMode?
    private var subscriptions = Set<AnyCancellable>()
    private var maintenanceWork: DispatchWorkItem?
    private var stateDeadlineHandledThrough: Date?
    private var sceneForeground = true
    private let storeURL: URL
    private var savedDevice: String?
    private var uptimeAnchor: UInt32?
    private var dateAnchor: Date?
    private var currentGeneration: UInt32?
    private var lastRuleMS: UInt32?
    private var lastBluetoothAt: Date?
    var latestBluetoothAt: Date? { lastBluetoothAt }
    private var pendingDraft = false
    private var isActive = true
    private var restoringDecantReminder = false
    @MainActor private static var reminderAuthorization: Task<Bool, Never>?

    init(device: RegisteredDevice, account: String? = nil) {
        id = device.id; originalName = device.name; identity = device.identity
        bluetooth = BluetoothMonitor(deviceID: device.id)
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        storeURL = DeviceAccountStorage(directory: dir, account: account).sessionURL(device.id)
        savedDevice = device.id.uuidString
        let oldDeviceFile = DeviceAccountStorage(directory: dir, account: nil).legacySessionURL(device.id)
        if account == nil, !FileManager.default.fileExists(atPath: storeURL.path),
           let data = try? Data(contentsOf: oldDeviceFile) {
            try? data.write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let legacy = dir.appendingPathComponent("wine-session.json")
        if account == nil, !FileManager.default.fileExists(atPath: storeURL.path),
           let data = try? Data(contentsOf: legacy),
           let stored = try? JSONDecoder().decode(Saved.self, from: data), stored.device == device.id.uuidString {
            try? data.write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        if let data = try? Data(contentsOf: storeURL), let stored = try? JSONDecoder().decode(Saved.self, from: data), stored.device == device.id.uuidString {
            session = stored.session
            wineRecords = stored.wineRecords ?? []
            wineIdentityRevoked = stored.wineIdentityRevoked ?? false
            let owners = Set(wineRecords.compactMap(\.owner))
            wineUserID = stored.wineUserID ?? (!wineIdentityRevoked && owners.count == 1 ? owners.first : nil)
            savedGas = stored.savedGas
            observationHistories = stored.observationHistories ?? []
            observationEvents = stored.observationEvents ?? []
            prefersDecantPresentation = stored.prefersDecantPresentation ?? (stored.session.decantEnd != nil)
            manualUseMode = stored.manualUseMode
            session.breakContinuity(); targetDraft = session.target
            decantTargetDraft = session.decantTarget ?? 16
            if let draft = stored.draft { targetDraft = draft; pendingDraft = true }
        }
        session.automaticStatus = true
        session.recognizedActivity = nil
        let priorTarget = session.reminderTarget ?? session.decantTarget ?? (session.monitoring ? session.target : nil)
        if session.reminderID == nil {
            session.configureReminder(target: TemperatureArrival.validTarget(priorTarget), enabled: session.temperatureRemindersEnabled)
        }
        decantTargetDraft = TemperatureArrival.validTarget(session.reminderTarget ?? session.decantTarget ?? session.target) ?? 13
        lastBluetoothAt = LocalTemperatureCache.read()[id.uuidString]?.latestBluetoothAt
        bluetooth.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
            DispatchQueue.main.async {
                self?.reconcileDetailMode()
                self?.scheduleMaintenance()
            }
        }.store(in: &subscriptions)
        bluetooth.onTemperature = { [weak self] in self?.temperature($0) }
        bluetooth.onIdentity = { [weak self] identity in
            guard let self else { return }
            if let existing = self.identity, existing.hardwareID != identity.hardwareID {
                self.message = "设备身份与已保存记录不一致，请重新核对设备"
                self.bluetooth.disconnect(); return
            }
            if self.identity != identity {
                self.identity = identity
                self.onIdentityChanged?(identity)
                self.restoreDecantReminder()
                self.updateActivity(source: "identity")
            }
            // A verified identity read occurs on every BLE reconnection. A
            // previous local pairing may still lack cloud registration.
            self.onIdentityVerified?(identity)
        }
        bluetooth.onHealth = { [weak self] in self?.health($0) }
        bluetooth.onCalibrationSessionChanged = { [weak self] owned in
            guard let self else { return }
            if owned { self.session.breakContinuity() }
            self.onCalibrationSessionChanged?(owned)
        }
        bluetooth.onCalibrationActivityChanged = { [weak self] active in
            guard let self else { return }
            self.session.breakContinuity()
            self.syncCalibrationReminderGate()
            if active { self.message = "温度校准维护中，到温提醒已临时暂停" }
            self.save()
        }
        bluetooth.onDisconnect = { [weak self] in
            guard let self else { return }; self.receiver.transportDisconnected(); self.session.breakContinuity()
            self.uptimeAnchor = nil; self.dateAnchor = nil; self.currentGeneration = nil; self.lastRuleMS = nil; self.updateActivity(source: "ble_disconnect")
        }
        bluetooth.onTarget = { [weak self] value in
            guard let self else { return }; self.session.setTarget(value)
            if self.pendingDraft && abs(self.targetDraft-value) > 0.01 {
                self.message = "正在同步已保存目标"; self.bluetooth.setTarget(self.targetDraft)
            } else { self.pendingDraft = false; self.targetDraft = value; self.message = "设备目标已同步" }
            self.save(); self.updateActivity(source: "target_ack")
            self.bluetooth.releaseAfterIdle()
        }
        updateBluetoothMonitoring()
        scheduleMaintenance()
        save()
    }
    typealias Saved = SavedDeviceSession
    private func save() {
        do { try JSONEncoder().encode(Saved(device: savedDevice, session: session, draft: pendingDraft ? targetDraft : nil, prefersDecantPresentation: prefersDecantPresentation, wineRecords: wineRecords, wineUserID: wineUserID, wineIdentityRevoked: wineIdentityRevoked, savedGas: savedGas, observationHistories: observationHistories, observationEvents: observationEvents, manualUseMode: manualUseMode)).write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { message = "会话保存失败，请留意本次记录" }
    }
    func select(_ device: BluetoothMonitor.Device) {
        guard device.id == id else { return }
        if savedDevice != device.id.uuidString {
            stopDecant(); endActivity(); session = WineSession(); receiver.disconnect()
            pendingDraft = false; targetDraft = 13; decantTargetDraft = 16
            savedDevice = device.id.uuidString; save()
        }
        bluetooth.choose(device)
        requestNotificationPermission()
    }
    private func temperature(_ packet: TemperaturePacket) {
        if receiver.temperature(packet) {
            if currentGeneration != packet.generation { currentGeneration = packet.generation; uptimeAnchor = nil; dateAnchor = nil; lastRuleMS = nil; session.breakContinuity() }
            if receiver.fresh(at: Date()) {
                observeSample(packet.values, sampledMS: packet.sampledMS, continuous: true)
            }
            updateActivity(source: "temperature_packet")
        }
    }
    private func health(_ packet: HealthPacket) {
        let now = Date()
        let accepted = receiver.health(packet, at: now)
        bluetooth.diagnose("health accepted=\(accepted) healthy=\(packet.healthy) generation=\(packet.generation) event=\(packet.event) count=\(packet.sampleCount) ms=\(packet.sampledMS)")
        guard accepted, let values = receiver.latest?.values else {
            if !receiver.fresh(at: now) { session.breakContinuity(); bluetooth.requestSnapshot(); updateActivity(source: "health_rejected") }
            return
        }
        lastBluetoothAt = now
        observeSample(values, sampledMS: packet.sampledMS, continuous: receiver.continuity)
        updateActivity(source: "health_packet")
    }
    func acceptBroadcast(_ frame: BroadcastFrame, at now: Date) {
        // The verified GATT identity, never an advertised nickname or suffix,
        // binds nearby broadcast data to this account's device record.
        guard identity?.hardwareID == frame.hardwareID,
              broadcast.accept(frame, at: now) else { return }
        if let at = broadcast.probes?.confirmedAt, broadcast.probes?.fresh(at: now) == true {
            lastBluetoothAt = max(lastBluetoothAt ?? .distantPast, at)
        }
        if let sequence = broadcast.sequence, let bootID = broadcast.bootID,
           bootID != lastObservedBroadcastBootID || sequence != lastObservedBroadcastSequence,
           broadcast.values.allSatisfy({ $0 != nil }), let sampledMS = broadcast.sampledMS {
            let continuous = lastObservedBroadcastBootID == bootID &&
                (lastObservedBroadcastSequence.map { sequence &- $0 == 1 } ?? false)
            observeSample(broadcast.values, sampledMS: sampledMS, continuous: continuous)
            lastObservedBroadcastBootID = bootID
            lastObservedBroadcastSequence = sequence
        }
        objectWillChange.send()
        ActivityDiagnosticLog.shared.record("broadcast_temperature", [
            "code": deviceCode, "page": frame.kind.rawValue, "sequence": frame.sequence,
            "probeSequence": broadcast.probes?.sequence as Any,
            "hasPair": broadcast.probes?.average != nil,
            "pairFresh": broadcast.probes?.fresh(at: now) == true,
            "pairAge": broadcast.probes.map { now.timeIntervalSince($0.confirmedAt) } as Any
        ], throttleKey: "broadcast_temperature_" + deviceCode, interval: 30)
        updateActivity(source: "broadcast_sample")
    }
    private func observeSample(_ values: [Double?], sampledMS: UInt32, continuous: Bool) {
        if let lastRuleMS, continuous && Int32(bitPattern: sampledMS &- lastRuleMS) <= 0 { return }
        if uptimeAnchor == nil || !continuous { uptimeAnchor = sampledMS; dateAnchor = Date() }
        let delta = Double(sampledMS &- (uptimeAnchor ?? sampledMS))/1000
        let sampleDate = (dateAnchor ?? Date()).addingTimeInterval(delta)
        var evidencePoints = session.points.map { SensorActivity.Point(at: $0.date, values: [$0.p1, $0.p2, $0.room], segment: $0.segment.uuidString) }
        evidencePoints.append(.init(at: sampleDate, values: values, segment: continuous ? session.points.last?.segment.uuidString ?? "new" : "new"))
        session.recognizedActivity = activity(localPoints: evidencePoints)
        let usableForAlerts = fresh && abs(sampleDate.timeIntervalSinceNow) < 90
        let notices = session.observe(values, at: sampleDate, continuous: continuous,
                                      suppressAlerts: !usableForAlerts || calibrationAlertSuppressed(sampledAt: sampleDate))
        lastRuleMS = sampledMS
        // Persist the crossing id before scheduling asynchronous phone/watch work.
        save()
        if usableForAlerts {
            for notice in notices { notify(notice) }
        }
        updateActivity(source: "sample_observed")
        if isActive, identity?.valid == true, values.prefix(2).count == 2,
           values.prefix(2).allSatisfy({ $0?.isFinite == true }), fresh, dataSource == .bluetooth, let at = confirmedAt {
            onBluetoothTemperature?(at)
        }
    }
    private var prefersReceiver: Bool {
        DataSourcePolicy.prefersReceiver(receiverAt: receiver.confirmedAt, receiverFresh: receiver.fresh(at: Date()),
            broadcastAt: broadcast.probes?.confirmedAt, broadcastFresh: broadcast.probes?.fresh(at: Date()) == true)
    }
    var useMode: DeviceUseMode { activityRow.useMode(at: Date()) }
    var appliedUseMode: DeviceUseMode? { bluetooth.modeState?.applied }
    // Navigation responds immediately; hardware-dependent actions and saved
    // preferences continue to use settledUseMode / real device readback.
    var presentationUseMode: DeviceUseMode? { pendingDetailMode ?? appliedUseMode }
    var settledUseMode: DeviceUseMode? {
        DeviceDetailPolicy.settledMode(bluetooth.modeState, busy: bluetooth.modeBusy)
    }
    var observingWine: Bool { currentWineRecord?.confirmedAt != nil && currentWineRecord?.endedAt == nil }
    var observationIdentity: DeviceDetailPolicy.ObservationIdentity? {
        currentWineRecord.map { .init(recordID: $0.recordID, revision: $0.revision, owner: $0.owner) }
    }
    var canStartWineObservation: Bool {
        isActive && !wineIdentityRevoked && cloudHardwareID != nil &&
            DeviceDetailPolicy.canStartObservation(state: bluetooth.modeState, busy: bluetooth.modeBusy,
                calibrationActive: bluetooth.calibrationSessionActive || bluetooth.calibrationBusy, alreadyObserving: observingWine)
    }
    var modeStatusText: String { bluetooth.modeMessage }
    var modeWiFiLatched: Bool {
        bluetooth.modeState.map { $0.isWiFiLatched || $0.requiresUploadIntervention } == true
    }
    func setUseMode(_ value: DeviceUseMode) {
        guard isActive else { return }
        guard !DeviceDetailPolicy.requiresObservationEnd(target: value, observing: observingWine) else {
            detailModeError = "请先结束本次醒酒"; return
        }
        guard !bluetooth.modeBusy, !bluetooth.calibrationSessionActive, !bluetooth.calibrationBusy else {
            detailModeError = "请等待当前操作完成"; return
        }
        guard bluetooth.modeSupported else { detailModeError = "连接设备后可切换模式"; return }
        detailModeError = ""; retryDetailMode = value; pendingDetailMode = value
        bluetooth.setDeviceMode(value)
        reconcileDetailMode()
    }
    private func reconcileDetailMode() {
        guard isActive, !bluetooth.modeBusy, let requested = pendingDetailMode else { return }
        pendingDetailMode = nil
        guard settledUseMode == requested else {
            detailModeError = "切换未完成，请重试"; return
        }
        detailModeError = ""; retryDetailMode = nil
        if let applied = settledUseMode, manualUseMode != applied {
            manualUseMode = applied
            save(); updateActivity(source: "device_use_mode_confirmed")
        }
    }
    func endWineObservation(approved: DeviceDetailPolicy.ObservationIdentity,
                            thenSwitchTo mode: DeviceUseMode? = nil) {
        guard isActive, DeviceDetailPolicy.canEndObservation(approved: approved,
                  current: observationIdentity, observing: observingWine) else {
            detailModeError = "醒酒记录已更新，请重新确认"; return
        }
        if mode != nil {
            guard bluetooth.modeSupported, !bluetooth.modeBusy,
                  !bluetooth.calibrationSessionActive, !bluetooth.calibrationBusy else {
                detailModeError = "连接设备并等待当前操作完成后重试"; return
            }
        }
        endWineObservation()
        if let mode { setUseMode(mode) }
    }
    func retryModeWiFi() { bluetooth.retryModeWiFi() }
    var dataSource: TemperatureSource {
        DataSourcePolicy.select(cloud: cloud, reachable: cloudReachable,
            bleFresh: receiver.fresh(at: Date()) || broadcast.probes?.fresh(at: Date()) == true,
            bleSampledAt: prefersReceiver ? receiver.confirmedAt : broadcast.probes?.confirmedAt, at: Date(),
            bluetoothConnected: bluetooth.ready, bluetoothAvailable: bluetooth.isPoweredOn)
    }
    var fresh: Bool { dataSource != .unavailable }
    var average: Double? {
        guard fresh else { return nil }
        return dataSource == .hermes ? cloud?.average : prefersReceiver ? receiver.latest?.average : broadcast.probes?.average
    }
    var values: [Double?] {
        guard fresh else { return [nil, nil, nil] }
        return dataSource == .hermes ? cloud?.values ?? [nil, nil, nil] : prefersReceiver ? receiver.latest?.values ?? [nil, nil, nil] :
                (broadcast.probes?.values ?? [nil, nil]) + [broadcast.values[2]]
    }
    var confirmedAt: Date? {
        dataSource == .hermes ? cloud?.confirmedAt : prefersReceiver ? receiver.confirmedAt : broadcast.probes?.confirmedAt
    }
    var validUntil: Date? {
        dataSource == .hermes ? cloud?.validUntil : prefersReceiver ?
            receiver.confirmedAt?.addingTimeInterval(90) : broadcast.probes?.validUntil
    }
    var dataSourceLabel: String {
        dataSource == .hermes ? "远程温度 · 云端采样" : dataSource == .bluetooth ? (prefersReceiver ? "蓝牙连接" : "蓝牙广播") : "等待温度更新"
    }
    func activity(localPoints: [SensorActivity.Point]? = nil) -> SensorActivity {
        func observed(_ state: SensorActivity) -> SensorActivity {
            ClientWineRecord.applying(wineRecords, to: state, deviceID: cloudHardwareID, userID: wineUserID, at: Date())
        }
        let points = localPoints ?? session.points.map { SensorActivity.Point(at: $0.date, values: [$0.p1, $0.p2, $0.room], segment: $0.segment.uuidString) }
        var result = SensorActivity.coolingEvidence(points, at: Date(), lifetime: 90)
        // Retain only the original server gas evidence lease while on BLE.
        if let remote = cloud?.activity {
            result.decant = remote.decant; result.decantAt = remote.decantAt; result.decantUntil = remote.decantUntil; result.decantSource = remote.decantSource
        }
        return observed(result)
    }
    var gasForDisplay: GasTrend? {
        guard !wineIdentityRevoked else { return nil }
        let gas = cloud?.gas?.points.isEmpty == false ? cloud?.gas : savedGas ?? cloud?.gas
        let active = wineRecords.filter { $0.owner == wineUserID && $0.confirmedAt != nil }.max { $0.onset < $1.onset }
        if let active, gas?.observationID != active.recordID { return nil }
        return gas
    }
    var activityRow: FleetActivityDevice {
        let state = activity()
        var rules = session; rules.recognizedActivity = state
        let target = rules.activeTemperatureTarget
        return FleetActivityDevice(id: id.uuidString, name: deviceName, code: deviceCode,
            temperature: average, arrow: arrow, confirmedAt: confirmedAt, fresh: fresh,
            monitoring: target != nil, target: target ?? session.target,
            decantTarget: state.isDecanting(at: Date()) ? target : nil,
            decantEnd: session.decantEnd, finished: session.decantEnd.map { $0 <= Date() } ?? false,
            validUntil: validUntil, dataSource: dataSource.rawValue, gas: gasForDisplay,
            activity: state, comparisonRole: cloud?.comparisonRole, manualUseMode: manualUseMode,
            reminderTarget: session.remindersEnabled == true ? session.reminderTarget : nil)
    }
    func saveTemperatureReminder() {
        guard TemperatureArrival.validTarget(decantTargetDraft) != nil else { message = "目标温度请设在 9–16°C"; return }
        Task { @MainActor in WatchReminderBridge.shared.cancel(deviceID: self.id.uuidString) }
        session.configureReminder(target: decantTargetDraft, enabled: true)
        save(); requestNotificationPermission(); updateActivity(source: "temperature_reminder")
        updateBluetoothMonitoring()
        message = "每次降到目标温度都会提醒，优先发送到手表"
    }
    func disableTemperatureReminder() {
        Task { @MainActor in WatchReminderBridge.shared.cancel(deviceID: self.id.uuidString) }
        session.configureReminder(target: session.reminderTarget, enabled: false)
        save(); updateActivity(source: "temperature_reminder_disabled")
        updateBluetoothMonitoring()
    }
    private func updateBluetoothMonitoring() {
        // A locally verified device supplies daily live temperature even when
        // no wine observation or arrival reminder is running. Remote/shared
        // devices have no AppModel and remain cloud/broadcast observers.
        bluetooth.setMonitoring(isActive && identity?.valid == true)
    }
    func applyCloud(_ value: HermesSnapshot.Device?, reachable: Bool) {
        let before = dataSource
        let beforeMaintenance = calibrationMaintenanceActive()
        if reachable {
            if let value, value.deviceID == cloudHardwareID {
                cloud = DataSourcePolicy.retainNewestTemperature(value, previous: cloud)
            } else { cloud = nil }
        }
        let afterMaintenance = calibrationMaintenanceActive()
        if beforeMaintenance != afterMaintenance { session.breakContinuity() }
        syncCalibrationReminderGate()
        if let receipt = cloud?.arrivalReceipt {
            session.acknowledgeArrival(configurationID: receipt.configurationID, eventID: receipt.eventID,
                                       at: receipt.evidenceAt, now: Date())
            save()
        }
        if let gas = cloud?.gas, !gas.points.isEmpty { savedGas = gas }
        var segments: [String: UUID] = [:]
        cloudHistory = (cloud?.recent ?? []).compactMap { point in
            guard point.values.count == 3, point.at <= Date() else { return nil }
            if segments[point.segment] == nil { segments[point.segment] = UUID() }
            return WinePoint(date: point.at, p1: point.values[0], p2: point.values[1], room: point.values[2], segment: segments[point.segment]!)
        }
        cloudReachable = reachable
        updateBluetoothMonitoring()
        session.recognizedActivity = activity()
        if dataSource == .hermes, let temperature = cloud?.average, let at = cloud?.confirmedAt,
           DataSourcePolicy.remoteCanAlert(sampledAt: at, lastBluetoothAt: lastBluetoothAt, at: Date()),
           !calibrationAlertSuppressed(sampledAt: at),
           session.observeRemoteTemperature(temperature, at: at, now: Date()) {
            save(); notify(.ready)
        }
        if before != dataSource {
            ActivityDiagnosticLog.shared.record("data_source_changed", ["code": deviceCode, "from": before.rawValue, "to": dataSource.rawValue])
        }
        objectWillChange.send(); updateActivity(source: "hermes_snapshot")
    }
    var arrow: String {
        guard fresh else { return "—" }
        if dataSource == .hermes { return cloud?.arrow ?? "—" }
        let recent = session.points.filter { $0.segment == session.points.last?.segment }.suffix(3).compactMap(\.average)
        guard let first = recent.first, let last = recent.last, recent.count >= 2 else { return "→" }
        return last-first < -0.1 ? "↓" : last-first > 0.1 ? "↑" : "→"
    }
    var status: String { fresh ? session.status(average: average) : "等待有效数据" }
    func start() {
        session.start(at: Date()); save(); requestNotificationPermission(); updateActivity(startIfNeeded: true, recreate: true, source: "user_start")
    }
    func end() {
        bluetooth.requestFinalBatch(mode: 3)
        session.end(); save(); endActivity()
        onActivityChanged?(false, "user_end")
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["decant-"+session.id.uuidString])
    }
    func stopCooling() {
        bluetooth.requestFinalBatch(mode: 1)
        session.endCooling(); save()
        if session.decantStarted == nil { endActivity() } else { updateActivity() }
    }
    func cancelCooling() { session.cancelCooling(); save(); updateActivity() }
    func setTarget() {
        guard savedDevice != nil else { message = "请先选择目标设备"; return }
        pendingDraft = true; save()
        guard bluetooth.ready else {
            message = "正在连接设备并同步目标"
            bluetooth.reconnect(userInitiated: true)
            return
        }
        message = "正在写入并等待设备确认"; bluetooth.setTarget(targetDraft)
    }
    func beginDecant(minutes: Int) {
        guard minutes > 0 else { return }
        // A trial reminder is independent of detection and temperature settings.
        session.decantStarted = Date(); session.decantMinutes = minutes
        addObservationEvent("设置试饮提醒 · \(minutes) 分钟"); save()
        requestNotificationPermission()
        restoreDecantReminder()
        updateActivity(startIfNeeded: true, source: "decant_start")
    }
    func extendDecant(minutes: Int) {
        let now = Date(), previousEnd = session.decantEnd
        guard session.extendDecant(by: minutes, at: now) else { return }
        addObservationEvent("延长试饮提醒 · \(minutes) 分钟")
        save()
        let center = UNUserNotificationCenter.current()
        let identifier = "decant-" + session.id.uuidString
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        restoreDecantReminder()
        updateActivity(startIfNeeded: true, source: "decant_extended")
        message = previousEnd.map { $0 > now } == true ? "已延长 \(minutes) 分钟" : "从现在继续计时 \(minutes) 分钟"
        ActivityDiagnosticLog.shared.record("decant_extended", ["code": deviceCode, "minutes": minutes,
            "previousEnd": previousEnd?.timeIntervalSince1970 ?? 0, "end": session.decantEnd?.timeIntervalSince1970 ?? 0])
    }
    func setDecantTarget() {
        session.setDecantTarget(decantTargetDraft)
        save(); requestNotificationPermission(); updateActivity(source: "decant_temperature_target")
        message = session.decantStarted == nil ? "醒酒温度已保存，开始醒酒后启用提醒" : "醒酒温度提醒已更新"
    }
    func disableDecantTemperature() {
        session.setDecantTarget(nil)
        save(); updateActivity(source: "decant_temperature_disabled")
        message = "已关闭本次醒酒温度提醒"
    }
    func setWine(_ wine: WineIdentity) {
        var value = wine.cleaned()
        guard !value.isEmpty else { return }
        if let hardware = cloudHardwareID {
            if let current = currentWineRecord, current.endedAt == nil,
               let index = wineRecords.firstIndex(where: { $0.recordID == current.recordID }) {
                // Editing/photographing the current wine never creates a new bottle or moves its start.
                wineRecords[index].updateWine(value)
                value = wineRecords[index].wine
            } else {
                wineRecords.append(ClientWineRecord(deviceID: hardware, wine: value, source: value.source,
                    onset: value.observedStart ?? Date()))
            }
        }
        session.wine = value
        addObservationEvent("已核对酒款")
        save()
        objectWillChange.send()
        wineSyncStatus = "已保存，等待同步到 Hermes"
        onWineChanged?()
    }
    var visibleWineRecords: [ClientWineRecord] {
        guard !wineIdentityRevoked else { return [] }
        return wineRecords.filter { $0.owner == nil || $0.owner == wineUserID }
    }
    var currentWineRecord: ClientWineRecord? { visibleWineRecords.last }
    func history(for record: ClientWineRecord?) -> ObservationHistory? {
        guard !wineIdentityRevoked, let record else { return nil }
        return observationHistories.last { $0.matches(record, userID: wineUserID) }
    }
    @MainActor func refreshHistory(client: HermesClient, record requested: ClientWineRecord? = nil) async {
        guard let record = requested ?? currentWineRecord, record.confirmedAt != nil else { return }
        guard client.authenticated else { historyStatus = "登录后自动补齐本次气体历史。"; return }
        do {
            let result = try await client.observationHistory(record: record)
            guard !wineIdentityRevoked, wineUserID == result.userID,
                  let current = visibleWineRecords.first(where: { $0.recordID == record.recordID }),
                  current.revision == result.revision, result.matches(current, userID: wineUserID) else { return }
            if let index = observationHistories.firstIndex(where: { $0.matches(current, userID: wineUserID) }) {
                observationHistories[index] = observationHistories[index].merging(result)
            } else { observationHistories.append(result) }
            historyStatus = result.points.isEmpty ? "气体响应记录中，收到有效片段后自动显示。" : ""
            save()
        } catch {
            guard !wineIdentityRevoked, client.userID == wineUserID else { return }
            historyStatus = error.localizedDescription
        }
    }
    private func addObservationEvent(_ title: String) {
        guard let record = currentWineRecord else { return }
        observationEvents.append(.init(observationID: record.recordID, title: title))
    }
    func startWineObservation() {
        guard canStartWineObservation, let hardware = cloudHardwareID else { return }
        if currentWineRecord == nil || currentWineRecord?.endedAt != nil {
            wineRecords.append(ClientWineRecord(deviceID: hardware, wine: WineIdentity(), source: "manual", onset: Date(), owner: wineUserID))
            session.wine = nil
        }
        confirmWineObservation()
    }
    func confirmWineObservation() {
        guard canStartWineObservation else { return }
        guard let record = currentWineRecord, let index = wineRecords.firstIndex(where: { $0.recordID == record.recordID }) else { return }
        wineRecords[index].confirm(at: Date()); savedGas = nil
        addObservationEvent("确认开始醒酒")
        save(); updateActivity(source: "wine_confirmed"); onWineChanged?()
    }
    func endWineObservation() {
        guard let record = currentWineRecord, let index = wineRecords.firstIndex(where: { $0.recordID == record.recordID }) else { return }
        wineRecords[index].end(at: Date())
        stopDecant()
        save(); updateActivity(source: "wine_ended"); onWineChanged?()
    }
    func prepareWineSync(userID: String, remote: [ClientWineRecord]) {
        if wineUserID != userID { savedGas = nil }
        wineUserID = userID; wineIdentityRevoked = false
        // Old reviewed labels are migrated as drafts, never as proof of insertion.
        if wineRecords.isEmpty, let wine = session.wine, !wine.isEmpty, let hardware = cloudHardwareID {
            wineRecords.append(ClientWineRecord(recordID: session.id.uuidString.lowercased(), deviceID: hardware, wine: wine, source: wine.source,
                onset: wine.observedStart ?? Date(), owner: userID))
        }
        for var record in remote {
            record.owner = userID; record.syncedRevision = record.revision
            if let index = wineRecords.firstIndex(where: { $0.recordID == record.recordID && $0.owner == userID }) {
                if record.revision >= wineRecords[index].revision { wineRecords[index] = record }
            } else { wineRecords.append(record) }
        }
        for index in wineRecords.indices where wineRecords[index].owner == nil { wineRecords[index].owner = userID }
        wineRecords.sort { $0.onset < $1.onset }
        save()
        updateActivity(source: "hermes_wine_reconciled")
    }
    func clearWineAccount() {
        wineUserID = nil; wineIdentityRevoked = true; savedGas = nil; cloud = nil
        historyStatus = ""
        save(); updateActivity(source: "wine_account_cleared")
    }
    func acknowledgeWine(_ record: ClientWineRecord, userID: String) {
        guard let index = wineRecords.firstIndex(where: { $0.recordID == record.recordID }) else { return }
        wineRecords[index].acknowledge(revision: record.revision, userID: userID)
        save()
        wineSyncStatus = wineRecords.contains(where: { $0.owner == userID && $0.pending }) ? "还有记录等待同步" : "已同步到 Hermes 分析"
    }
    func setDecantPresentation(_ value: Bool) {
        guard prefersDecantPresentation != value else { return }
        prefersDecantPresentation = value
        save(); updateActivity(source: "presentation_change")
    }
    @MainActor private static func authorizeReminders() async -> Bool {
        if let pending = reminderAuthorization { return await pending.value }
        let pending = Task { (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false }
        reminderAuthorization = pending
        defer { reminderAuthorization = nil }
        return await pending.value
    }
    func restoreDecantReminder() {
        Task { @MainActor [weak self] in
            guard let self, self.isActive, !self.restoringDecantReminder,
                  let end = self.session.decantEnd, end > Date() else { return }
            self.restoringDecantReminder = true
            let identifier = "decant-" + self.session.id.uuidString
            let name = self.deviceName
            defer {
                self.restoringDecantReminder = false
                if self.session.decantEnd != end || self.deviceName != name { self.restoreDecantReminder() }
            }
            let center = UNUserNotificationCenter.current()
            do {
                guard await Self.authorizeReminders() else {
                    self.message = "通知未获允许，醒酒计时仍继续"
                    ActivityDiagnosticLog.shared.record("decant_reminder_denied", ["code": self.deviceCode])
                    return
                }
                let requests = await center.pendingNotificationRequests()
                guard self.isActive, self.session.decantEnd == end, self.deviceName == name, end > Date() else { return }
                let body = "\(name)：已到设定的试饮提醒时间。"
                if requests.contains(where: { request in
                    request.identifier == identifier && request.content.body == body &&
                    (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate().map { abs($0.timeIntervalSince(end)) < 2 } == true
                }) { return }
                let content = UNMutableNotificationContent()
                content.title = "试饮提醒"; content.body = body; content.sound = .default
                let delay = end.timeIntervalSinceNow
                guard delay > 0 else { return }
                try await center.add(UNNotificationRequest(identifier: identifier, content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)))
                guard self.isActive, self.session.decantEnd == end else {
                    center.removePendingNotificationRequests(withIdentifiers: [identifier]); return
                }
                let confirmed = await center.pendingNotificationRequests().contains {
                    $0.identifier == identifier &&
                    ($0.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate().map { abs($0.timeIntervalSince(end)) < 2 } == true
                }
                ActivityDiagnosticLog.shared.record("decant_reminder_restored", ["code": self.deviceCode,
                    "end": end.timeIntervalSince1970, "pendingConfirmed": confirmed])
            } catch {
                self.message = "醒酒通知未安排成功"
                ActivityDiagnosticLog.shared.record("decant_reminder_restore_failed", ["code": self.deviceCode])
            }
        }
    }
    func stopDecant() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["decant-"+session.id.uuidString])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["decant-"+session.id.uuidString])
        if session.decantEnd != nil { addObservationEvent("取消试饮提醒") }
        session.stopDecant(); save()
        onActivityChanged?(false, "decant_stop")
        updateActivity(startIfNeeded: true)
    }
    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert,.sound,.badge]) { [weak self] allowed, _ in
            if !allowed { DispatchQueue.main.async { self?.message = "通知未获允许，仍可查看温度" } }
        }
    }
    private func notify(_ notice: WineNotice) {
        guard isActive, !calibrationMaintenanceActive() else { return }
        let texts: [WineNotice: String] = [.cooling:"识别到持续降温", .ready:"已到目标温度", .cold:"温度偏低，请留意继续降温", .warm:"温度回升，已超出设定范围"]
        message = texts[notice]!
        let content = UNMutableNotificationContent(); content.title = "驭酒仪"; content.body = message; content.sound = .default
        let decantTemperature = session.usesDecantTemperature
        let ruleTarget = session.activeTemperatureTarget ?? session.target
        let measured = average ?? ruleTarget
        if decantTemperature && notice != .cooling {
            switch notice {
            case .ready:
                content.title = "醒酒温度已到目标附近"
                content.body = String(format: "当前 %.1f°C · 目标 %.1f°C。", measured, ruleTarget)
            case .cold:
                content.title = "醒酒温度偏低"
                content.body = String(format: "当前 %.1f°C · 目标 %.1f°C，请留意环境温度。", measured, ruleTarget)
            case .warm:
                content.title = "醒酒温度偏高"
                content.body = String(format: "当前 %.1f°C · 目标 %.1f°C，请留意环境温度。", measured, ruleTarget)
            case .cooling: break
            }
            message = content.title + " · " + content.body
            content.userInfo = ["wineNotice": notice.rawValue, "temperatureMode": "decant"]
        } else if notice == .ready {
            content.title = measured < ruleTarget-1 ? "温度已降过目标" : "温度已到目标附近"
            content.body = String(format: "当前 %.1f°C · 目标 %.1f°C。", measured, ruleTarget)
            message = content.title + " · " + content.body
            content.userInfo = ["wineNotice": "ready"]
        }
        content.title = deviceName + " · " + content.title
        content.userInfo["deviceID"] = id.uuidString
        if notice == .ready {
            content.title = deviceName + " · 已到目标温度"
            content.body = String(format: "当前 %.1f°C · 目标 %.1f°C。", measured, ruleTarget)
            let intendedReminder = session.reminderID
            let intendedEvent = session.arrivalEventID
            Task { @MainActor [weak self] in
                guard let self, self.isActive, self.session.remindersEnabled == true,
                      self.session.reminderID == intendedReminder,
                      let intendedEvent, self.session.arrivalEventID == intendedEvent,
                      !self.calibrationMaintenanceActive() else { return }
                WatchReminderBridge.shared.deliver(title: content.title, body: content.body, deviceID: self.id.uuidString, eventID: intendedEvent) { [weak self] result in
                    self?.reminderStatus = result
                }
            }
            return
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: session.id.uuidString+"-"+notice.rawValue+"-"+String(Int(Date().timeIntervalSince1970)), content: content, trigger: nil)) { [weak self] error in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                DispatchQueue.main.async {
                    let time = Date().formatted(date: .omitted, time: .shortened)
                    if error != nil { self?.reminderStatus = "\(time) 提醒发送失败" }
                    else if settings.authorizationStatus == .denied || settings.authorizationStatus == .notDetermined {
                        self?.reminderStatus = "\(time) 已触发提醒，但系统通知未获允许"
                    } else {
                        self?.reminderStatus = "\(time) 提醒已提交系统" + (settings.soundSetting == .enabled ? "" : "（通知声音未开启）")
                    }
                }
            }
        }
        if notice == .cooling { updateActivity(startIfNeeded: true) }
    }
    func testArrivalNotification() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] allowed, _ in
            guard self?.isActive == true else { return }
            guard allowed else { DispatchQueue.main.async { self?.message = "请在系统设置中允许驭酒仪通知与声音" }; return }
            let content = UNMutableNotificationContent()
            content.title = "到温提醒测试"
            content.body = "\(self?.deviceName ?? "设备")：这是测试提醒，不代表实际酒温已达标。"
            content.sound = .default; content.userInfo = ["wineNotice": "ready"]
            center.add(UNNotificationRequest(identifier: "arrival-test-" + (self?.id.uuidString ?? "unknown"), content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))) { error in
                DispatchQueue.main.async { self?.message = error == nil ? "5秒后提醒；锁屏可检查手表通知" : "测试提醒发送失败" }
            }
        }
    }
    func testDecantTemperatureNotification() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] allowed, _ in
            guard self?.isActive == true else { return }
            guard allowed else { DispatchQueue.main.async { self?.message = "请在系统设置中允许驭酒仪通知与声音" }; return }
            let content = UNMutableNotificationContent()
            content.title = "\(self?.deviceName ?? "设备") · 醒酒温度提醒测试"
            content.body = String(format: "目标 %.1f°C；这是测试提醒，不代表当前酒温已超出范围。", self?.decantTargetDraft ?? 16)
            content.sound = .default; content.userInfo = ["wineNotice": "ready", "temperatureMode": "decant"]
            center.add(UNNotificationRequest(identifier: "decant-temperature-test-" + (self?.id.uuidString ?? "unknown"), content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))) { error in
                DispatchQueue.main.async { self?.message = error == nil ? "5秒后发送醒酒温度测试提醒" : "测试提醒发送失败" }
            }
        }
    }
    func updateActivity(startIfNeeded: Bool = false, recreate: Bool = false, source: String = "model_change") {
        guard isActive else { return }
        updateBluetoothMonitoring()
        scheduleMaintenance()
        onActivityChanged?(startIfNeeded || recreate, source)
    }
    private func scheduleMaintenance(now: Date = Date()) {
        maintenanceWork?.cancel(); maintenanceWork = nil
        guard isActive, sceneForeground else { return }
        syncCalibrationReminderGate(at: now)
        let freshness = [receiver.confirmedAt?.addingTimeInterval(90.05),
                         broadcast.validUntil, broadcast.probes?.validUntil,
                         cloud?.validUntil]
        let uiDecision = DeviceMaintenancePolicy.evaluate(
            now: now, deadlines: freshness + [session.decantEnd],
            previouslyHandledThrough: stateDeadlineHandledThrough)
        if uiDecision.due, let handled = uiDecision.handledThrough {
            stateDeadlineHandledThrough = max(stateDeadlineHandledThrough ?? handled, handled)
            objectWillChange.send()
            onActivityChanged?(false, "state_deadline")
        }
        if let linkDue = bluetooth.maintenanceDeadline(
            confirmedAt: receiver.confirmedAt, now: now), linkDue <= now {
            bluetooth.maintainConnection(confirmedAt: receiver.confirmedAt, now: now)
        }
        let currentNow = Date()
        let nextUI = DeviceMaintenancePolicy.evaluate(
            now: currentNow, deadlines: freshness + [session.decantEnd],
            previouslyHandledThrough: stateDeadlineHandledThrough).nextDeadline
        let nextLink = bluetooth.maintenanceDeadline(
            confirmedAt: receiver.confirmedAt, now: currentNow)
        let nextCalibration = calibrationMaintenanceActive(at: currentNow) ?
            cloud?.calibrationMaintenanceUntil : nil
        guard let deadline = [nextUI, nextLink, nextCalibration].compactMap({ $0 }).min() else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            self.scheduleMaintenance()
        }
        maintenanceWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0.05, deadline.timeIntervalSince(currentNow)),
            execute: work)
    }

    private func calibrationMaintenanceActive(at now: Date = Date()) -> Bool {
        CalibrationAlertPolicy.maintenanceActive(
            bleActive: bluetooth.calibrationSessionActive,
            maintenanceUntil: cloud?.calibrationMaintenanceUntil, at: now)
    }
    private func calibrationAlertSuppressed(sampledAt: Date?, at now: Date = Date()) -> Bool {
        CalibrationAlertPolicy.suppress(
            bleActive: bluetooth.calibrationSessionActive,
            maintenanceUntil: cloud?.calibrationMaintenanceUntil,
            suppressThrough: cloud?.calibrationSuppressThrough,
            sampledAt: sampledAt, at: now)
    }
    private func syncCalibrationReminderGate(at now: Date = Date()) {
        let deviceID = id.uuidString
        let active = calibrationMaintenanceActive(at: now)
        Task { @MainActor in
            WatchReminderBridge.shared.setCalibrationMaintenance(active,
                deviceID: deviceID)
        }
    }
    private func endActivity() {
        onActivityChanged?(false, "end_activity")
    }
    func setSceneForeground(_ active: Bool) {
        sceneForeground = active
        maintenanceWork?.cancel(); maintenanceWork = nil
        if active { scheduleMaintenance() }
    }
    func deactivate() {
        Task { @MainActor in WatchReminderBridge.shared.cancel(deviceID: self.id.uuidString) }
        isActive = false; maintenanceWork?.cancel(); maintenanceWork = nil
        end(); subscriptions.removeAll(); bluetooth.shutdown()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [
            "arrival-test-" + id.uuidString, "decant-temperature-test-" + id.uuidString
        ])
    }
    func suspendForAccountChange() {
        isActive = false
        maintenanceWork?.cancel(); maintenanceWork = nil
        subscriptions.removeAll()
        bluetooth.shutdown()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [
            "arrival-test-" + id.uuidString, "decant-temperature-test-" + id.uuidString
        ])
    }
    func backupBeforeRemoval() throws {
        // Preserve a private recovery copy; it is not a phone history entry.
        guard FileManager.default.fileExists(atPath:storeURL.path) else { return }
        let directory = storeURL.deletingLastPathComponent().appendingPathComponent("RemovedDeviceRecovery", isDirectory:true)
        try FileManager.default.createDirectory(at:directory, withIntermediateDirectories:true)
        try Data(contentsOf:storeURL).write(to:directory.appendingPathComponent(id.uuidString+"-"+UUID().uuidString+".json"),
            options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    func clearRemovedDeviceState() {
        manualUseMode = nil
        session = WineSession(); wineRecords = []; observationHistories = []; observationEvents = []
        savedGas = nil; cloud = nil; wineUserID = nil; wineIdentityRevoked = true
        pendingDraft = false; save()
    }
}

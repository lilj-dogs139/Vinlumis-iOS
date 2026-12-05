import Foundation
import CoreBluetooth
import Combine

final class BluetoothMonitor: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static func uuid(_ suffix: String) -> CBUUID { CBUUID(string: "1530\(suffix)-88b0-4f2f-8d3c-2c0b9e5b1530") }
    static let legacy = uuid("0000"), service = uuid("0100"), temperature = uuid("0101"), health = uuid("0102"), ack = uuid("0103"), target = uuid("0011")
    static let timeStatus = uuid("0002"), timeSync = uuid("0003")
    static let deviceAlias = uuid("000e")
    struct Device: Identifiable { let peripheral: CBPeripheral; let name: String; let canPair: Bool; var id: UUID { peripheral.identifier } }
    @Published var devices: [Device] = []
    @Published var status = "蓝牙准备中"
    @Published var ready = false
    @Published var wifiState: DeviceWiFiStatus?
    @Published var wifiMessage = "请先连接蓝牙设备"
    @Published var wifiBusy = false
    @Published var wifiNetworks: [NearbyWiFi] = []
    private var wifiScanning = false
    private var wifiScanGeneration: UInt32?
    private var wifiPreviousScan: UInt32?
    private var pendingWiFiCredentials: Data?
    private var wifiPoll: DispatchWorkItem?
    private var wifiDeadline: Date?
    var wifiSupported: Bool { ready && characteristics[Self.wifiStatus] != nil && characteristics[Self.wifiCommand] != nil }
    static let wifiStatus = uuid("0006"), wifiCommand = uuid("0007")
    static let wifiScan = uuid("0104")
    static let identityCharacteristic = uuid("0105"), identifyCharacteristic = uuid("0106")
    static let registrationCharacteristic = uuid("0107")
    static let accessService = uuid("0300"), accessGrant = uuid("0108"), accessControl = uuid("0109")
    static let modeCharacteristic = uuid("010a")
    static let calibrationStatusCharacteristic = uuid("0016")
    static let calibrationControlCharacteristic = uuid("0017")
    static let calibrationComparisonCharacteristic = uuid("0018")
    private var calibrationReadCharacteristic: CBUUID {
        characteristics[Self.calibrationComparisonCharacteristic] != nil ? Self.calibrationComparisonCharacteristic : Self.calibrationStatusCharacteristic
    }
    var calibrationComparisonSupported: Bool { calibrationSupported && characteristics[Self.calibrationComparisonCharacteristic] != nil }
    @Published private(set) var modeState: DeviceModeState? {
        didSet { updatePhoneRelayPolicy(blocked: pendingTemperatureUpload != nil) }
    }
    @Published private(set) var modeMessage = "设备实际模式未知"
    @Published private(set) var modeBusy = false
    private var pendingMode: DeviceUseMode?
    private var pendingModeRetry = false
    private var pendingTemperatureUpload: Bool?
    private var modeDeadline: Date?
    private var modePoll: DispatchWorkItem?
    private var modeRequestID: UInt16?
    private var modeExpectedRevision: UInt32?
    private var modeCommandSent = false
    private var modeObservingExistingTransition = false
    private var modeTransaction: UInt64 = 0
    private var modeStartedAt: TimeInterval?
    private var modeTimeout: DispatchWorkItem?
    private var modeAccessAdmitted = false
    private var activeModeTransaction: UInt64?
    private var modeRecoveryNeeded = false
    private var timeSyncAttempts = 0
    var modeSupported: Bool { ready && characteristics[Self.modeCharacteristic] != nil }
    @Published private(set) var calibrationState: NTCCalibrationStatus?
    @Published private(set) var calibrationMessage = "连接设备后读取现有校准"
    @Published private(set) var calibrationBusy = false
    @Published private(set) var calibrationMaintenanceActive = false
    @Published private(set) var calibrationSessionActive = false
    @Published private(set) var calibrationSessionOwned = false
    var onCalibrationSessionChanged: ((Bool) -> Void)?
    var onCalibrationActivityChanged: ((Bool) -> Void)?
    private var pendingCalibrationCommand: NTCCalibrationCommand?
    private var pendingCalibrationIntent: NTCCalibrationWriteIntent?
    private var calibrationAttemptGate = NTCCalibrationAttemptGate()
    private var pendingCalibrationAttempt: NTCCalibrationAttempt?
    private var calibrationCommandDispatched = false
    private var pendingComparisonCancellation: (id: UInt32, generation: UInt64)?
    private var calibrationDeadline: Date?
    private var calibrationPoll: DispatchWorkItem?
    private var calibrationCommandGeneration: UInt32?
    private var calibrationLeaseExpiry: DispatchWorkItem?
    private var calibrationSessionDeadline: TimeInterval?
    private var calibrationCloudLeaseExpiry: DispatchWorkItem?
    private var calibrationCloudLeaseDeadline: TimeInterval?
    var calibrationSupported: Bool {
        ready && characteristics[Self.calibrationStatusCharacteristic] != nil &&
            characteristics[Self.calibrationControlCharacteristic] != nil
    }
    var calibrationModeReadiness: CalibrationModeReadiness {
        CalibrationModeReadiness.evaluate(modeState)
    }
    var calibrationSessionValid: Bool {
        calibrationSessionOwned && NTCCalibrationLeasePolicy.active(
            deadline: calibrationSessionDeadline, now: ProcessInfo.processInfo.systemUptime)
    }
    var calibrationPrerequisiteMessage: String {
        guard ready else { return "请靠近设备并连接后再校准" }
        guard calibrationSupported else { return "当前设备固件需要更新后才能安全校准" }
        guard modeSupported, let modeState else { return "正在读取设备实际工作状态" }
        if operationState?.canOperate == false { return "当前账号只能观察，不能切换模式或修改设备校准" }
        switch calibrationModeReadiness {
        case .switchRequired: return "设备当前仍为\(modeState.applied.label)，请切换为测温后继续"
        case .transitioning: return "设备正在切换：期望\(modeState.desired.label)，当前仍为\(modeState.applied.label)"
        case .gasStopUnconfirmed: return "设备已回读测温，但气体采集关闭尚未确认"
        case .unknown: return "正在读取设备实际工作状态"
        case .ready: break
        }
        if calibrationSessionOwned && !calibrationSessionValid {
            return "设备校准会话已到期，请重新读取后继续"
        }
        return ""
    }
    @Published private(set) var operationState: DeviceOperationState?
    @Published private(set) var operationMessage = ""
    var accessSupported: Bool { ready && characteristics[Self.accessGrant] != nil && characteristics[Self.accessControl] != nil }
    var authorizeOperation: (@MainActor () async throws -> Void)?
    private var accessContinuation: CheckedContinuation<Data, Error>?
    private var accessCharacteristic: CBUUID?
    private var accessTimeout: DispatchWorkItem?
    private var accessTask: Task<Void, Error>?
    private var preparingPublicWrite = false
    private var publicWriteAdmitted = false
    private var publicWriteAdmission: (CBUUID, Data?)?
    private var publicAuthorizationTask: Task<Void, Never>?
    private var publicAuthorizationSequence: UInt64 = 0
    private var publicAuthorizationMode: UInt64?
    @MainActor func accessExchange(_ uuid: CBUUID, data: Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard accessSupported, accessContinuation == nil else { throw DeviceOperationError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            accessContinuation = continuation; accessCharacteristic = uuid
            let generation = connectionGeneration
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.connectionGeneration == generation else { return }
                if let peripheral = self.peripheral { self.central?.cancelPeripheralConnection(peripheral) }
                self.clearConnection()
            }
            accessTimeout = timeout; DispatchQueue.main.asyncAfter(deadline: .now()+15, execute: timeout)
            // Authorization must pass a waiting public write in the ATT queue.
            operations.insert((uuid, data), at: 0); pump()
        }
    }
    private func completeAccess(_ result: Result<Data, Error>) {
        accessTimeout?.cancel(); accessTimeout = nil
        let continuation = accessContinuation; accessContinuation = nil; accessCharacteristic = nil
        continuation?.resume(with: result)
    }
    @MainActor func refreshOperationState() async throws {
        let data = try await accessExchange(Self.accessControl)
        guard let state = DeviceOperationState(data, uptime: ProcessInfo.processInfo.systemUptime) else { throw RegistrationError.invalid }
        operationState = state
    }
    @MainActor func ensureOperationAccess() async throws {
        try Task.checkCancellation()
        guard accessSupported else { return }
        if let state = operationState, state.remaining(at: ProcessInfo.processInfo.systemUptime) > 300 { return }
        if let task = accessTask { return try await task.value }
        let generation = connectionGeneration
        let task = Task { @MainActor in
            guard let authorizeOperation else { throw DeviceOperationError.expired }
            try await authorizeOperation()
            try Task.checkCancellation()
            guard generation == connectionGeneration else { throw DeviceOperationError.changed }
        }
        accessTask = task
        defer { if generation == connectionGeneration { accessTask = nil } }
        do {
            try await task.value
            if generation == connectionGeneration { operationMessage = "" }
        } catch {
            if generation == connectionGeneration { operationMessage = error.localizedDescription }
            throw error
        }
    }
    @MainActor func setOperationLock(_ enabled: Bool) async {
        do {
            try await ensureOperationAccess()
            try await refreshOperationState()
            guard let before = operationState, before.canOperate else { throw DeviceOperationError.locked }
            _ = try await accessExchange(Self.accessControl, data: before.lockCommand(enabled))
            try await refreshOperationState()
            guard operationState?.locked == enabled else { throw DeviceOperationError.changed }
            operationMessage = enabled ? "仅此账号可操作" : "已向设备使用者开放操作"
        } catch { operationMessage = error.localizedDescription }
    }
    var registrationSupported: Bool { ready && identity != nil && characteristics[Self.registrationCharacteristic] != nil }
    private var registrationContinuation: CheckedContinuation<Data, Error>?
    private var registrationTimeout: DispatchWorkItem?
    @MainActor func registrationProof(_ command: Data) async throws -> Data {
        guard registrationSupported, registrationContinuation == nil else { throw RegistrationError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            registrationContinuation = continuation
            let work = DispatchWorkItem { [weak self] in self?.completeRegistration(.failure(RegistrationError.disconnected)) }
            registrationTimeout = work; DispatchQueue.main.asyncAfter(deadline: .now()+15, execute: work)
            enqueue(Self.registrationCharacteristic, command)
        }
    }
    private func completeRegistration(_ result: Result<Data, Error>) {
        registrationTimeout?.cancel(); registrationTimeout = nil
        let continuation = registrationContinuation; registrationContinuation = nil
        continuation?.resume(with: result)
    }
    static let backupService = uuid("0200"), batchStatus = uuid("0201"), backupControl = uuid("0202"), backupData = uuid("0203")
    @Published var batchMessage = "批量上传状态待设备回读"
    @Published var backupMessage = "手机备份待命"
    private var backupToken: UInt32 = 0
    private var backupBytes = Data()
    private var backupLength: UInt32 = 0
    private var backupAcknowledging = false
    private var backupBlocks = 0
    private var backupNextPoll = Date.distantPast
    private var backupPoll: DispatchWorkItem?
    @Published private(set) var identity: DeviceIdentity?
    @Published private(set) var identifyBusy = false
    @Published private(set) var identifyMessage = ""
    var identifySupported: Bool { ready && identity != nil && characteristics[Self.identifyCharacteristic] != nil }
    var onIdentity: ((DeviceIdentity) -> Void)?
    private var identifyRequest: IdentifyRequest?
    private var identifyDeadline: Date?
    private var identifyPoll: DispatchWorkItem?
    private var connectionGeneration: UInt32 = 0
    @Published var targetValue: Double?
    @Published private(set) var screenName: String?
    @Published private(set) var screenNameMessage = ""
    @Published private(set) var screenNameBusy = false
    private var pendingScreenName: String?
    private var screenNameDeadline: Date?
    private var screenNamePoll: DispatchWorkItem?
    var screenNameSupported: Bool { ready && characteristics[Self.deviceAlias] != nil }
    @Published var hasSelection = false
    var onTemperature: ((TemperaturePacket) -> Void)?
    var onBroadcast: ((BroadcastFrame, Date) -> Void)?
    var onHealth: ((HealthPacket) -> Void)?
    var onDisconnect: (() -> Void)?
    var onTarget: ((Double) -> Void)?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var desired: UUID?
    private let boundDevice: UUID?
    private let discoveryOnly: Bool
    private var connectionRequested: Bool
    private var idleRelease: DispatchWorkItem?
    private var operationSessions = 0
    private var operations: [(CBUUID, Data?)] = []
    private var activeOperation: CBUUID?
    private var operationTimeout: DispatchWorkItem?
    private var setupTimeout: DispatchWorkItem?
    private var discoveredServices = Set<CBUUID>()
    private var pendingTarget: Double?
    private var targetRetries = 0
    private var lastResync = Date.distantPast
    private var retry: DispatchWorkItem?
    private var retryAttempt = 0
    private var readyAt: Date?
    private var lastStaleProbe = Date.distantPast
    private let diagnostics: LinkDiagnostics?
    private var monitoringIntent = BluetoothMonitoringIntent()
    private var discoveryPurpose: MonitoringPowerPolicy.DiscoveryPurpose = .none
    private var discoveryStartedAt: Date?
    private var discoveryStop: DispatchWorkItem?
    private var monitoringRequested: Bool { monitoringIntent.requested }
    var isPoweredOn: Bool { central?.state == .poweredOn }
    var allowsAutomaticConnection: Bool { monitoringIntent.allowsAutomaticConnection }
    func setMonitoring(_ enabled: Bool) {
        guard monitoringIntent.update(enabled) else { return }
        diagnose("monitoring=\(enabled)")
        if enabled { reconnect() } else { releaseAfterIdle() }
    }
    init(deviceID: UUID? = nil, discoveryOnly: Bool = false) {
        self.boundDevice = deviceID
        self.discoveryOnly = discoveryOnly
        self.connectionRequested = false
        self.diagnostics = deviceID.map(LinkDiagnostics.init(device:))
        super.init()
        desired = deviceID
        central = CBCentralManager(delegate: self, queue: .main,
            options: deviceID.map { [CBCentralManagerOptionRestoreIdentifierKey: "vinlumis.device." + $0.uuidString] })
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        diagnose("central_state=\(central.state.rawValue)")
        guard central.state == .poweredOn else {
            clearConnection(); status = central.state == .unauthorized ? "请在设置中允许蓝牙" : "蓝牙不可用"; return
        }
        if !discoveryOnly { startRecoveryDiscovery(resetWindow: true) }
        if connectionRequested, let desired,
           let p = central.retrievePeripherals(withIdentifiers: [desired]).first {
            connect(p)
        }
    }
    func scan() {
        startDiscovery(.nearbyDevices, resetWindow: true)
    }
    private func startRecoveryDiscovery(resetWindow: Bool) {
        startDiscovery(.recoverKnownDevice, resetWindow: resetWindow)
    }
    private func startDiscovery(_ purpose: MonitoringPowerPolicy.DiscoveryPurpose, resetWindow: Bool) {
        guard let central, central.state == .poweredOn else { return }
        let now = Date()
        if resetWindow || discoveryStartedAt == nil { discoveryStartedAt = now }
        discoveryPurpose = purpose
        let decision = MonitoringPowerPolicy.evaluate(.init(
            knownDevice: !discoveryOnly, subscriptionHealthy: ready,
            discoveryPurpose: purpose, discoveryStartedAt: discoveryStartedAt,
            scene: .foreground, remoteViewing: false,
            lastNonCriticalCloudQuery: nil, now: now))
        guard decision.shouldScan, let deadline = decision.scanDeadline else {
            central.stopScan(); return
        }
        central.scanForPeripherals(withServices: [Self.legacy],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        status = "正在搜索附近设备"
        discoveryStop?.cancel()
        let generation = connectionGeneration
        let stop = DispatchWorkItem { [weak self] in
            guard let self, generation == self.connectionGeneration else { return }
            self.central?.stopScan(); self.discoveryPurpose = .none
            if self.discoveryOnly { self.status = "附近设备搜索已结束" }
        }
        discoveryStop = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSince(now)), execute: stop)
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central else { return }
        guard let raw = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              (raw.count == 22 || raw.count == 26), raw[0] == 0xff, raw[1] == 0xff else { return }
        let frame = BroadcastFrame(raw)
        if let frame { onBroadcast?(frame, Date()) }
        // Non-connectable data beacons can use another BLE address. Identify
        // them by the full signed-up hardware identity, never by the address.
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        if connectable == false { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let named = advertised.map(DeviceIdentity.validAdvertisement) == true
        guard named || frame != nil && connectable == true else { return }
        let name = advertised.flatMap { DeviceIdentity.validAdvertisement($0) ? $0 : nil }
            ?? frame.map { "I53" + String($0.hardwareID.suffix(8)) } ?? ""
        // A connectable device still requires encrypted GATT identity proof.
        let canPair = raw.count == 22 && raw[3] & 0x60 != 0
        let device = Device(peripheral: peripheral, name: name, canPair: canPair)
        devices.removeAll { $0.id == device.id }; devices.append(device)
        if !discoveryOnly && connectionRequested && desired == device.id && self.peripheral == nil { connect(peripheral) }
    }
    func choose(_ device: Device) {
        guard let central, !discoveryOnly, device.id == boundDevice else { return }
        if let old = peripheral, old.identifier != device.id { central.cancelPeripheralConnection(old); clearConnection() }
        connectionRequested = true
        desired = device.id; reconnect(userInitiated: true)
    }
    func reconnect(userInitiated: Bool = false) {
        guard let central, let boundDevice, !discoveryOnly else { return }
        guard monitoringIntent.requestConnection(userInitiated: userInitiated) else { return }
        idleRelease?.cancel(); idleRelease = nil
        connectionRequested = true
        desired = boundDevice; hasSelection = true
        guard central.state == .poweredOn else { return }
        if ready { return }
        if let p = central.retrievePeripherals(withIdentifiers: [boundDevice]).first { connect(p) }
        else { startRecoveryDiscovery(resetWindow: true) }
    }
    func beginOperationSession() {
        operationSessions += 1
        reconnect(userInitiated: true)
    }
    func endOperationSession() {
        operationSessions = max(0, operationSessions - 1)
        if operationSessions == 0 { releaseAfterIdle(delay: 10) }
    }
    private func connect(_ p: CBPeripheral) {
        guard let central, connectionRequested, desired == p.identifier, central.state == .poweredOn else { return }
        guard peripheral == nil || peripheral?.identifier == p.identifier else { return }
        retry?.cancel(); retry = nil; hasSelection = true
        if p.state == .disconnecting { scheduleRetry(); return }
        peripheral = p; p.delegate = self; status = "正在连接并验证加密订阅"
        diagnose("connect state=\(p.state.rawValue)")
        if p.state == .connected { discover(p) }
        else { central.connect(p, options: nil); armSetupTimeout() }
    }
    func diagnose(_ event: String) { diagnostics?.record(event) }
    private func armSetupTimeout() {
        setupTimeout?.cancel()
        let generation = connectionGeneration
        let task = DispatchWorkItem { [weak self] in
            guard let self, generation == self.connectionGeneration, !self.ready, self.desired != nil else { return }
            self.recoverConnection("setup_timeout")
        }
        setupTimeout = task; DispatchQueue.main.asyncAfter(deadline: .now()+20, execute: task)
    }
    private func scheduleRetry() {
        guard connectionRequested, desired != nil, retry == nil else { return }
        let delay = LinkRecovery.delay(attempt: retryAttempt)
        retryAttempt += 1; diagnose("retry delay=\(delay)")
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }; self.retry = nil
            guard self.connectionRequested, let desired = self.desired,
                  let central = self.central, central.state == .poweredOn else { return }
            if let p = central.retrievePeripherals(withIdentifiers: [desired]).first { self.connect(p) }
            else { self.startRecoveryDiscovery(resetWindow: false); self.scheduleRetry() }
        }
        retry = task; DispatchQueue.main.asyncAfter(deadline: .now()+delay, execute: task)
    }
    private func recoverConnection(_ reason: String) {
        guard connectionRequested, desired != nil else { return }
        diagnose("recover reason=\(reason)")
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        clearConnection(); status = "正在自动恢复连接"; scheduleRetry()
    }
    func maintainConnection(confirmedAt: Date?, now: Date = Date()) {
        ResearchBackup.shared.poll()
        guard desired != nil, ready else { return }
        if now >= backupNextPoll && backupToken == 0 && characteristics[Self.batchStatus] != nil {
            if !modeBusy { enqueue(Self.modeCharacteristic, nil) }
            backupNextPoll = now.addingTimeInterval(30); enqueue(Self.batchStatus, nil)
        }
        switch LinkRecovery.action(now: now, readyAt: readyAt, confirmedAt: confirmedAt) {
        case .none: break
        case .snapshot:
            if now.timeIntervalSince(lastStaleProbe) >= 20 {
                lastStaleProbe = now; diagnose("stale_snapshot"); requestSnapshot()
            }
        case .reconnect: recoverConnection("sample_stalled_120s")
        }
    }
    func maintenanceDeadline(confirmedAt: Date?, now: Date = Date()) -> Date? {
        guard desired != nil, ready, let readyAt else { return nil }
        var deadlines: [Date] = []
        if backupToken == 0, characteristics[Self.batchStatus] != nil {
            deadlines.append(backupNextPoll <= now ? now : backupNextPoll)
        }
        deadlines.append(LinkRecovery.nextCheck(now: now, readyAt: readyAt, confirmedAt: confirmedAt, lastProbe: lastStaleProbe))
        return deadlines.min()
    }
    private func scheduleBackupStatus() {
        backupPoll?.cancel()
        let generation = connectionGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.ready, generation == self.connectionGeneration else { return }
            if !self.modeBusy { self.enqueue(Self.modeCharacteristic, nil) }
            self.enqueue(Self.batchStatus, nil)
        }
        backupPoll = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.12, execute: work)
    }
    private func stopBackup(_ message: String) {
        backupPoll?.cancel(); backupToken = 0; backupLength = 0; backupBytes = Data()
        backupAcknowledging = false; backupBlocks = 0
        backupNextPoll = Date().addingTimeInterval(60); backupMessage = message
    }
    private func handleBatchStatus(_ data: Data) throws {
        let state = try ResearchBatchStatus(data); batchMessage = state.text
        guard modeState?.allowsPhoneRelay == true, pendingTemperatureUpload == nil else {
            stopBackup("测温上传关闭或状态待确认，备份保留在本地"); return
        }
        if backupToken == 0 {
            guard state.network == 2, identity != nil, backupBlocks < 4,
                  characteristics[Self.backupControl] != nil, characteristics[Self.backupData] != nil else { return }
            backupToken = UInt32.random(in: 1...UInt32.max); backupBytes = Data(); backupLength = 0
            backupAcknowledging = false
            enqueue(Self.backupControl, ResearchBatchStatus.command(1, token: backupToken))
            return
        }
        guard state.token == backupToken else { throw ResearchError.invalid }
        if state.transfer == 1 { scheduleBackupStatus(); return }
        if state.transfer == 3 {
            stopBackup(state.error == -2 ? "本轮可备份数据已保存" : "设备备份暂不可用，稍后重试"); return
        }
        if backupAcknowledging {
            if state.transfer == 0 {
                backupToken = 0; backupBlocks += 1; backupBytes = Data(); backupLength = 0
                backupAcknowledging = false; backupMessage = "手机备份已落盘，等待服务器确认"
                if backupBlocks < 4 { scheduleBackupStatus() }
                else { stopBackup("本轮手机备份已保存，稍后继续") }
            } else { scheduleBackupStatus() }
            return
        }
        guard state.transfer == 2, state.length >= 208 else { throw ResearchError.invalid }
        if backupLength == 0 { backupLength = state.length }
        guard state.length == backupLength else { throw ResearchError.invalid }
        if state.offset != backupBytes.count { scheduleBackupStatus(); return }
        enqueue(Self.backupData, nil)
    }
    private func handleBackupData(_ data: Data) throws {
        guard backupToken != 0, data.count > 8, data.count <= 188,
              data.le32(0) == backupToken, data.le32(4) == backupBytes.count,
              backupBytes.count + data.count - 8 <= backupLength else { throw ResearchError.invalid }
        backupBytes.append(data.dropFirst(8))
        if backupBytes.count == backupLength {
            let archive = try ResearchArchive(backupBytes)
            guard let identity, archive.deviceID == "i53_" + identity.hardwareID.lowercased() else { throw ResearchError.invalid }
            try ResearchBackup.shared.save(backupBytes)
            backupAcknowledging = true
            enqueue(Self.backupControl, ResearchBatchStatus.command(3, token: backupToken, value: ResearchArchive.crc(backupBytes)))
        } else {
            backupMessage = "正在保存手机备份 \(backupBytes.count * 100 / Int(backupLength))%"
            enqueue(Self.backupControl, ResearchBatchStatus.command(2, token: backupToken, value: UInt32(backupBytes.count)))
        }
    }
    func disconnect() {
        monitoringIntent.disconnect()
        idleRelease?.cancel(); idleRelease = nil; connectionRequested = false; operationSessions = 0
        retry?.cancel(); retry = nil; hasSelection = false
        diagnose("user_disconnect")
        desired = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        clearConnection(); central?.stopScan(); status = "已主动断开"
    }
    /// Retired account models may still be retained by a navigation screen.
    /// Release the restoration identifier before its replacement is created.
    func shutdown() {
        peripheral?.delegate = nil
        disconnect()
        central?.delegate = nil
        central = nil
        authorizeOperation = nil
        onTemperature = nil; onHealth = nil; onIdentity = nil
        onBroadcast = nil; onDisconnect = nil; onTarget = nil
        diagnose("central_released")
    }
    func releaseAfterIdle(delay: TimeInterval = 30) {
        guard connectionRequested, operationSessions == 0, !monitoringRequested else { return }
        idleRelease?.cancel()
        let generation = connectionGeneration
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == generation,
                  self.connectionRequested, self.operationSessions == 0, !self.monitoringRequested else { return }
            if self.activeOperation != nil || !self.operations.isEmpty ||
                self.registrationContinuation != nil || self.accessTask != nil || self.accessContinuation != nil || self.wifiBusy ||
                self.screenNameBusy || self.modeBusy || self.calibrationBusy ||
                self.pendingTarget != nil || self.backupToken != 0 {
                self.releaseAfterIdle(delay: 5)
                return
            }
            self.connectionRequested = false
            self.retry?.cancel(); self.retry = nil; self.hasSelection = false
            if let peripheral = self.peripheral { self.central?.cancelPeripheralConnection(peripheral) }
            self.clearConnection()
            self.status = "蓝牙广播观察中"
            self.startRecoveryDiscovery(resetWindow: true)
        }
        idleRelease = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }
    func requestFinalBatch(mode: UInt32) {
        guard ready, characteristics[Self.backupControl] != nil else { return }
        enqueue(Self.backupControl, ResearchBatchStatus.command(4, token: UInt32.random(in: 1...UInt32.max), value: mode))
    }
    private func clearConnection() {
        updatePhoneRelayPolicy(blocked: true)
        pendingTemperatureUpload = nil
        if modeBusy { recordMode("disconnected") }
        modeTimeout?.cancel(); modeTimeout = nil; modeStartedAt = nil
        modeTransaction &+= 1; modeAccessAdmitted = false; activeModeTransaction = nil
        modeRecoveryNeeded = false
        publicAuthorizationSequence &+= 1
        publicAuthorizationTask?.cancel(); publicAuthorizationTask = nil; publicAuthorizationMode = nil
        publicWriteAdmission = nil
        completeAccess(.failure(DeviceOperationError.unavailable))
        accessTask?.cancel(); accessTask = nil; operationState = nil
        preparingPublicWrite = false; publicWriteAdmitted = false
        completeRegistration(.failure(RegistrationError.disconnected))
        backupPoll?.cancel(); backupPoll = nil; backupToken = 0; backupBytes = Data()
        backupLength = 0; backupAcknowledging = false; backupBlocks = 0
        backupNextPoll = .distantPast; batchMessage = "蓝牙未连接，上传状态待确认"
        connectionGeneration &+= 1
        discoveryStop?.cancel(); discoveryStop = nil
        readyAt = nil
        identifyPoll?.cancel(); identifyRequest = nil; identifyDeadline = nil
        if identifyBusy { identifyMessage = "连接已中断，未确认识别结果" }
        identifyBusy = false; identity = nil
        wifiPoll?.cancel(); wifiDeadline = nil; wifiBusy = false; wifiState = nil; wifiMessage = "蓝牙未连接，配网状态待确认"
        wifiNetworks = []; wifiScanning = false; wifiScanGeneration = nil; wifiPreviousScan = nil
        pendingWiFiCredentials = nil
        modePoll?.cancel(); modePoll = nil; pendingMode = nil; pendingModeRetry = false
        modeRequestID = nil; modeExpectedRevision = nil; modeCommandSent = false
        modeObservingExistingTransition = false
        timeSyncAttempts = 0
        modeDeadline = nil; modeBusy = false; modeState = nil; modeMessage = "设备实际模式未知"
        calibrationPoll?.cancel(); calibrationPoll = nil
        calibrationLeaseExpiry?.cancel(); calibrationLeaseExpiry = nil
        calibrationSessionDeadline = nil
        calibrationCloudLeaseExpiry?.cancel(); calibrationCloudLeaseExpiry = nil
        calibrationCloudLeaseDeadline = nil
        pendingCalibrationCommand = nil; pendingCalibrationIntent = nil; calibrationDeadline = nil
        calibrationAttemptGate = NTCCalibrationAttemptGate()
        pendingCalibrationAttempt = nil; calibrationCommandDispatched = false
        pendingComparisonCancellation = nil
        calibrationCommandGeneration = nil; calibrationBusy = false
        let ownedCalibration = calibrationSessionOwned
        let activeCalibration = calibrationSessionActive
        calibrationSessionOwned = false; calibrationSessionActive = false
        calibrationMaintenanceActive = false; calibrationState = nil
        if ownedCalibration { onCalibrationSessionChanged?(false) }
        if activeCalibration { onCalibrationActivityChanged?(false) }
        calibrationMessage = "连接设备后读取现有校准"
        setupTimeout?.cancel(); operationTimeout?.cancel(); operations.removeAll(); activeOperation = nil
        characteristics.removeAll(); discoveredServices.removeAll(); ready = false; targetValue = nil
        screenNamePoll?.cancel(); screenNamePoll = nil
        pendingScreenName = nil; screenNameDeadline = nil; screenNameBusy = false
        screenName = nil; screenNameMessage = ""
        pendingTarget = nil; peripheral = nil; onDisconnect?()
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central else { return }
        discover(peripheral)
    }
    private func discover(_ p: CBPeripheral) {
        guard let central else { return }
        guard p.identifier == desired else { central.cancelPeripheralConnection(p); return }
        peripheral = p; p.delegate = self; characteristics.removeAll(); discoveredServices.removeAll()
        p.discoverServices([Self.legacy, Self.service, Self.backupService, Self.accessService])
        diagnose("discover_services"); armSetupTimeout()
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard self.central === central else { return }
        guard p.identifier == peripheral?.identifier else { return }
        let reconnect = desired == p.identifier; clearConnection()
        diagnose("disconnected error=\((error as NSError?)?.code ?? 0)")
        if reconnect { status = "连接中断，等待设备恢复"; scheduleRetry() } else { status = "已断开" }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard self.central === central else { return }
        guard desired == p.identifier else { return }
        diagnose("connect_failed error=\((error as NSError?)?.code ?? 0)")
        clearConnection(); status = "暂时连接失败，稍后自动重试"; scheduleRetry()
    }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard self.central === central else { return }
        guard let desired, let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first(where: { $0.identifier == desired }) else { return }
        connectionRequested = monitoringRequested || operationSessions > 0
        peripheral = p; p.delegate = self
        if p.state == .connected { discover(p) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p.identifier == desired, error == nil else { status = "服务发现失败"; return }
        guard let services = p.services, services.contains(where: { $0.uuid == Self.service }) else { status = "设备需要配套 2.12 系列固件"; return }
        for service in services { p.discoverCharacteristics([Self.temperature, Self.health, Self.ack, Self.target, Self.timeStatus, Self.timeSync, Self.deviceAlias, Self.wifiStatus, Self.wifiCommand, Self.wifiScan, Self.identityCharacteristic, Self.identifyCharacteristic, Self.registrationCharacteristic, Self.batchStatus, Self.backupControl, Self.backupData, Self.accessGrant, Self.accessControl, Self.modeCharacteristic, Self.calibrationStatusCharacteristic, Self.calibrationControlCharacteristic, Self.calibrationComparisonCharacteristic], for: service) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p.identifier == desired, error == nil else { return }
        for c in service.characteristics ?? [] { characteristics[c.uuid] = c }
        discoveredServices.insert(service.uuid)
        guard Set((p.services ?? []).map(\.uuid)).isSubset(of: discoveredServices) else { return }
        guard discoveredServices.contains(Self.legacy), discoveredServices.contains(Self.service),
              let temp = characteristics[Self.temperature], let health = characteristics[Self.health],
              characteristics[Self.ack] != nil, characteristics[Self.target] != nil else { return }
        p.setNotifyValue(true, for: temp)
        // Serialize CCC writes: subscribe health from temperature's callback.
        if temp.isNotifying { p.setNotifyValue(true, for: health) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p.identifier == desired else { return }
        guard error == nil, c.isNotifying else { status = "加密订阅失败，请检查设备配对"; ready = false; return }
        if c.uuid == Self.temperature, let h = characteristics[Self.health] { p.setNotifyValue(true, for: h) }
        if characteristics[Self.temperature]?.isNotifying == true && characteristics[Self.health]?.isNotifying == true {
            guard !ready else { return }
            readyAt = Date(); retryAttempt = 0; diagnose("subscriptions_ready")
            ready = true; setupTimeout?.cancel(); status = "蓝牙长连接 · 变化上报"
            discoveryStop?.cancel(); discoveryStop = nil; discoveryPurpose = .none
            discoveryStartedAt = nil; central?.stopScan(); enqueue(Self.target, nil)
            if characteristics[Self.deviceAlias] != nil { enqueue(Self.deviceAlias, nil) }
            if characteristics[Self.identityCharacteristic] != nil { enqueue(Self.identityCharacteristic, nil) }
            if characteristics[Self.timeStatus] != nil { enqueue(Self.timeStatus, nil) }
            if characteristics[Self.modeCharacteristic] != nil { enqueue(Self.modeCharacteristic, nil) }
            if characteristics[Self.calibrationStatusCharacteristic] != nil { enqueue(calibrationReadCharacteristic, nil) }
            requestSnapshot()
        }
    }
    func requestSnapshot() {
        guard ready, Date().timeIntervalSince(lastResync) > 5 else { return }
        lastResync = Date(); enqueue(Self.temperature, nil)
    }
    func setTarget(_ value: Double) {
        guard ready, (0.1...40).contains(value), pendingTarget == nil else { return }
        let n = UInt16((value*10).rounded()); pendingTarget = Double(n)/10; targetRetries = 0
        enqueue(Self.target, Data([UInt8(truncatingIfNeeded: n), UInt8(n >> 8)]))
    }
    func setDeviceMode(_ value: DeviceUseMode) {
        guard modeSupported else { modeMessage = "设备实际模式未知 · 需要 2.15.24w"; return }
        guard !modeBusy else { return }
        guard let state = modeState else {
            beginModeTransaction()
            pendingMode = value; pendingModeRetry = false; modeBusy = true
            recordMode("target_\(value.rawValue)")
            modeRequestID = nil
            modeExpectedRevision = nil; modeCommandSent = false
            modeObservingExistingTransition = false
            modeDeadline = Date().addingTimeInterval(12)
            modeMessage = "正在读取设备实际模式"; enqueueMode(nil); return
        }
        if state.applied == value && state.desired == value && !state.isTransitionPending {
            modeMessage = Self.modeDescription(state); return
        }
        beginModeTransaction()
        pendingMode = value; pendingModeRetry = false; modeBusy = true
        recordMode("target_\(value.rawValue)")
        modeRequestID = state.nextRequestID
        modeExpectedRevision = state.revision
        modeObservingExistingTransition = state.desired == value && state.isTransitionPending
        modeCommandSent = !modeObservingExistingTransition
        modeDeadline = Date().addingTimeInterval(12)
        modeMessage = "正在请求设备切换到\(value.label)"
        if modeCommandSent, let modeRequestID {
            enqueueMode(state.setCommand(value, requestID: modeRequestID))
        } else {
            scheduleModeRead(after: 0)
        }
    }
    func retryModeWiFi() {
        guard modeSupported, !modeBusy, let state = modeState,
              state.isWiFiLatched || state.requiresUploadIntervention else { return }
        beginModeTransaction()
        pendingMode = nil; pendingModeRetry = true; modeBusy = true
        modeRequestID = state.nextRequestID
        modeExpectedRevision = state.revision; modeCommandSent = true
        modeObservingExistingTransition = false
        modeDeadline = Date().addingTimeInterval(12)
        modeMessage = "正在请求设备重新尝试 Wi-Fi"
        enqueueMode(state.retryWiFiCommand(requestID: modeRequestID!))
    }
    func setTemperatureUpload(_ enabled: Bool) {
        guard modeSupported, !modeBusy, let state = modeState,
              state.supportsTemperatureUpload, state.applied == .temperature,
              state.desired == .temperature, !state.isTransitionPending else {
            modeMessage = "请连接设备并确认测温模式后设置上传"; return
        }
        guard state.temperatureUploadEnabled != enabled else { return }
        if !enabled, let identity,
           !ResearchBackup.shared.revokeBacklog(device: "i53_" + identity.hardwareID.lowercased()) {
            modeMessage = "手机上传设置未保存，请重试"; return
        }
        beginModeTransaction()
        pendingTemperatureUpload = enabled; pendingMode = nil; pendingModeRetry = false
        modeBusy = true; modeRequestID = state.nextRequestID
        modeExpectedRevision = state.revision; modeCommandSent = true
        modeObservingExistingTransition = false; modeDeadline = Date().addingTimeInterval(12)
        modeMessage = enabled ? "正在开启测温上传" : "正在关闭上传和 Wi-Fi"
        updatePhoneRelayPolicy(blocked: true)
        enqueueMode(state.temperatureUploadCommand(enabled, requestID: state.nextRequestID))
    }
    private func updatePhoneRelayPolicy(blocked: Bool = false) {
        guard let identity else { return }
        let state = modeState
        let explicitlyOff = state?.supportsTemperatureUpload == true &&
            (state?.desired == .temperature || state?.applied == .temperature) &&
            state?.temperatureUploadEnabled == false
        ResearchBackup.shared.setAllowed(!blocked && !modeBusy && state?.allowsPhoneRelay == true,
            device: "i53_" + identity.hardwareID.lowercased(),
            decant: state?.applied != .temperature || state?.supportsTemperatureUpload == false,
            revoke: explicitlyOff || pendingTemperatureUpload == false)
    }
    private func beginModeTransaction() {
        modeRecoveryNeeded = false
        modeTransaction &+= 1; modeAccessAdmitted = false
        modeStartedAt = ProcessInfo.processInfo.systemUptime
        // Drop old background reads; an in-flight ATT request still drains normally.
        operations.removeAll { $0.0 == Self.modeCharacteristic }
        let transaction = modeTransaction
        let work = DispatchWorkItem { [weak self] in self?.expireMode(transaction) }
        modeTimeout?.cancel(); modeTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
        recordMode("requested")
    }
    private func recordMode(_ phase: String) {
        let elapsed = modeStartedAt.map { max(0, ProcessInfo.processInfo.systemUptime - $0) } ?? 0
        diagnose("mode tx=\(modeTransaction) phase=\(phase) ms=\(Int(elapsed * 1000)) queue=\(operations.count)")
    }
    private func expireMode(_ transaction: UInt64) {
        guard modeBusy, modeTransaction == transaction else { return }
        recordMode("timeout")
        if publicAuthorizationMode == transaction {
            // Cancellation is checked before every subsequent access exchange. An
            // already-sent ATT request drains before any new request can be sent.
            publicAuthorizationTask?.cancel(); accessTask?.cancel()
        }
        finishMode("未在时限内确认切换，请重试；以设备回读状态为准")
        // The write may have reached hardware. Do not keep a stale "settled"
        // mode which could turn the user's next selection into a false no-op.
        modeState = nil; modeRecoveryNeeded = true
        updatePhoneRelayPolicy(blocked: true)
        resumeModeRecovery()
        pump()
    }
    private func resumeModeRecovery() {
        guard modeRecoveryNeeded, !modeBusy, modeSupported,
              activeOperation == nil, !preparingPublicWrite else { return }
        modeRecoveryNeeded = false
        diagnose("mode recovery_read_queued")
        // Exactly one new read after the old transport/auth drains. Its own
        // current admission and transaction identity are required as usual.
        enqueueMode(nil)
    }
    private func enqueueMode(_ data: Data?) {
        // Never overtake an access exchange needed to release a waiting caller.
        // In-flight ATT is untouched. Coalesce pending mode reads.
        if data == nil, operations.contains(where: { $0.0 == Self.modeCharacteristic && $0.1 == nil }) { return }
        let index = operations.prefix { $0.0 == Self.accessGrant || $0.0 == Self.accessControl }.count
        operations.insert((Self.modeCharacteristic, data), at: index)
        pump()
    }
    private func scheduleModeRead(after delay: TimeInterval = 0.1) {
        modePoll?.cancel()
        let generation = connectionGeneration
        let transaction = modeTransaction
        let work = DispatchWorkItem { [weak self] in
            guard let self, generation == self.connectionGeneration,
                  transaction == self.modeTransaction,
                  self.modeBusy, self.modeSupported else { return }
            self.enqueueMode(nil)
        }
        modePoll = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func finishMode(_ message: String) {
        if modeBusy { recordMode("finished result=\(message)") }
        modeTimeout?.cancel(); modeTimeout = nil
        modeAccessAdmitted = false; modeStartedAt = nil; modeTransaction &+= 1
        operations.removeAll { $0.0 == Self.modeCharacteristic }
        modePoll?.cancel(); modePoll = nil; pendingMode = nil; pendingModeRetry = false
        modeDeadline = nil; modeBusy = false; modeRequestID = nil
        modeExpectedRevision = nil; modeCommandSent = false
        modeObservingExistingTransition = false; modeMessage = message
        pendingTemperatureUpload = nil
        updatePhoneRelayPolicy()
    }
    private static func modeDescription(_ state: DeviceModeState) -> String {
        if state.isTransitionPending { return "切换中：\(state.desired.label) · 当前仍为\(state.applied.label)" }
        if state.applied == .temperature {
            if state.requiresUploadIntervention { return "已生效：测温 · 上传响应需处理，自动联网已暂停" }
            if state.isWiFiLatched { return "已生效：测温 · 仅蓝牙 / Wi-Fi 连续 5 次未成功" }
            return state.isGasStopped ? "已生效：测温 · 气体关闭" : "测温状态异常：气体关闭未确认"
        }
        return "已生效：\(state.applied.label)"
    }
    func refreshCalibration() {
        guard ready else { calibrationMessage = "请靠近设备并连接后再校准"; return }
        if modeSupported, activeOperation != Self.modeCharacteristic,
           !operations.contains(where: { $0.0 == Self.modeCharacteristic }) {
            enqueue(Self.modeCharacteristic, nil)
        }
        guard calibrationSupported else {
            calibrationState = nil
            calibrationMessage = "当前设备固件需要更新后才能安全校准"
            return
        }
        guard activeOperation != calibrationReadCharacteristic,
              !operations.contains(where: { $0.0 == calibrationReadCharacteristic }) else { return }
        enqueue(calibrationReadCharacteristic, nil)
    }
    func beginCalibrationAttempt(deadline: TimeInterval) -> NTCCalibrationAttempt? {
        guard !calibrationBusy else { return nil }
        let attempt = calibrationAttemptGate.begin(deadline: deadline, now: ProcessInfo.processInfo.systemUptime)
        if attempt != nil { pendingComparisonCancellation = nil }
        return attempt
    }
    func completeCalibrationAttempt(_ attempt: NTCCalibrationAttempt) {
        calibrationAttemptGate.revoke(attempt)
    }
    func cancelCalibrationAttempt(_ attempt: NTCCalibrationAttempt) {
        guard calibrationAttemptGate.revoke(attempt) else { return }
        if let id = calibrationAttemptGate.dispatchedRoundID {
            pendingComparisonCancellation = (id, attempt.generation)
        }
        if pendingCalibrationAttempt == attempt, !calibrationCommandDispatched {
            // Remove only the revoked request. A stale grant must neither send
            // this write nor finish/clear a newer attempt's pending command.
            let data = pendingCalibrationCommand?.data
            operations.removeAll { $0.0 == Self.calibrationControlCharacteristic && $0.1 == data }
            finishCalibration("本次测量已取消，未发送后续校准操作")
            pump()
        } else {
            drainComparisonCancellation()
        }
    }
    func beginCalibration(replaceDraft: Bool, attempt: NTCCalibrationAttempt) {
        guard calibrationAttemptGate.remainingBudget(for: attempt, now: ProcessInfo.processInfo.systemUptime) != nil else { return }
        guard !calibrationBusy, calibrationPrerequisiteMessage.isEmpty,
              let state = calibrationState else {
            calibrationMessage = calibrationPrerequisiteMessage.isEmpty ? "正在读取设备校准状态" : calibrationPrerequisiteMessage
            refreshCalibration(); return
        }
        guard !state.sessionActive || state.sessionOwned else {
            calibrationMessage = "另一台已授权手机正在校准，请稍后刷新"
            return
        }
        let request = UInt32.random(in: 1...UInt32.max)
        let token = state.sessionOwned ? state.sessionToken : UInt32.random(in: 1...UInt32.max)
        guard let command = NTCCalibrationCommand.begin(status: state, replace: replaceDraft,
                                                        requestID: request, sessionToken: token) else {
            calibrationMessage = "无法建立校准会话，请刷新后重试"; return
        }
        startCalibration(command, message: replaceDraft ? "正在创建新校准草稿" : "正在取得校准草稿", attempt: attempt)
    }
    func captureCalibration(point: Int, referenceCelsius: Double) {
        guard !calibrationBusy, calibrationPrerequisiteMessage.isEmpty,
              let state = calibrationState else {
            calibrationMessage = calibrationPrerequisiteMessage.isEmpty ? "正在读取设备校准状态" : calibrationPrerequisiteMessage; return
        }
        guard state.isStable(.probe1), state.isStable(.probe2) else {
            calibrationMessage = "请等待 P1、P2 各收集 5 个稳定样本（窗口跨度不超过 0.3°C）"; return
        }
        guard let command = NTCCalibrationCommand.capture(
            status: state, point: point, referenceCelsius: referenceCelsius,
            requestID: UInt32.random(in: 1...UInt32.max)) else {
            calibrationMessage = "参考温度或校准会话无效，请刷新后重试"; return
        }
        startCalibration(command, message: "正在把第\(point + 1)点保存为设备草稿")
    }
    @discardableResult func startCalibrationComparison(point: Int, attempt: NTCCalibrationAttempt) -> UInt32? {
        guard !calibrationBusy, calibrationPrerequisiteMessage.isEmpty, calibrationSessionValid,
              let state = calibrationState,
              let budget = calibrationAttemptGate.remainingBudget(for: attempt, now: ProcessInfo.processInfo.systemUptime),
              let command = NTCCalibrationCommand.startComparison(status: state, point: point,
                budgetMilliseconds: budget, requestID: UInt32.random(in: 1...UInt32.max)) else { return nil }
        startCalibration(command, message: "正在对比温度", attempt: attempt)
        return command.requestID
    }
    func bindCalibrationComparison(referenceCelsius: Double) {
        guard !calibrationBusy, calibrationPrerequisiteMessage.isEmpty, calibrationSessionValid,
              let state = calibrationState,
              let command = NTCCalibrationCommand.bindComparison(status: state,
                referenceCelsius: referenceCelsius, requestID: UInt32.random(in: 1...UInt32.max)) else {
            calibrationMessage = "参考温度或已记录温度无效，请重新核对"; return
        }
        startCalibration(command, message: "正在保存参考温度")
    }
    func cancelCalibrationComparison(id: UInt32) {
        pendingComparisonCancellation = (id, calibrationAttemptGate.generation)
        drainComparisonCancellation()
    }
    private func drainComparisonCancellation() {
        guard let cancellation = pendingComparisonCancellation else { return }
        guard cancellation.generation == calibrationAttemptGate.generation else {
            pendingComparisonCancellation = nil; return
        }
        guard !calibrationBusy, let state = calibrationState,
              state.sessionOwned, state.comparison?.id == cancellation.id,
              let command = NTCCalibrationCommand.cancelComparison(status: state,
                comparisonID: cancellation.id, requestID: UInt32.random(in: 1...UInt32.max)) else { return }
        pendingComparisonCancellation = nil
        startCalibration(command, message: "本次对比已结束")
    }
    func commitCalibration() {
        guard !calibrationBusy, calibrationPrerequisiteMessage.isEmpty,
              let state = calibrationState, state.readyToCommit,
              NTCCalibrationPreview(status: state) != nil,
              let command = NTCCalibrationCommand.finish(
                status: state, commit: true,
                requestID: UInt32.random(in: 1...UInt32.max)) else {
            calibrationMessage = calibrationPrerequisiteMessage.isEmpty ? "两点尚未通过设备校验，未提交" : calibrationPrerequisiteMessage; return
        }
        startCalibration(command, message: "正在提交并回读设备校准")
    }
    func abortCalibration() {
        guard !calibrationBusy, let state = calibrationState,
              let command = NTCCalibrationCommand.finish(
                status: state, commit: false,
                requestID: UInt32.random(in: 1...UInt32.max)) else {
            calibrationMessage = "当前没有由此手机持有的校准草稿"; return
        }
        startCalibration(command, message: "正在取消草稿；原有已生效校准会保留")
    }
    private func startCalibration(_ command: NTCCalibrationCommand, message: String,
                                  attempt: NTCCalibrationAttempt? = nil) {
        guard let state = calibrationState else {
            calibrationMessage = "设备校准状态已变化，请重新读取后继续"
            return
        }
        pendingCalibrationIntent = NTCCalibrationWriteIntent(command: command, status: state)
        pendingCalibrationAttempt = attempt; calibrationCommandDispatched = false
        pendingCalibrationCommand = command; calibrationBusy = true
        calibrationDeadline = Date().addingTimeInterval(5.5)
        calibrationCommandGeneration = connectionGeneration
        calibrationMessage = message
        enqueue(Self.calibrationControlCharacteristic, command.data)
    }
    private func scheduleCalibrationRead(after delay: TimeInterval = 0.25) {
        calibrationPoll?.cancel()
        let generation = calibrationCommandGeneration ?? connectionGeneration
        let requestID = pendingCalibrationCommand?.requestID
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == generation,
                  self.pendingCalibrationCommand?.requestID == requestID,
                  self.calibrationSupported else { return }
            self.enqueue(self.calibrationReadCharacteristic, nil)
        }
        calibrationPoll = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func finishCalibration(_ message: String) {
        calibrationPoll?.cancel(); calibrationPoll = nil
        pendingCalibrationCommand = nil; pendingCalibrationIntent = nil; calibrationDeadline = nil
        calibrationCommandGeneration = nil; calibrationBusy = false
        pendingCalibrationAttempt = nil; calibrationCommandDispatched = false
        calibrationMessage = message
        drainComparisonCancellation()
    }
    func setCalibrationMaintenanceConfirmed(_ confirmed: Bool,
                                             validForSeconds: TimeInterval? = nil) {
        calibrationCloudLeaseExpiry?.cancel(); calibrationCloudLeaseExpiry = nil
        calibrationCloudLeaseDeadline = nil
        let now = ProcessInfo.processInfo.systemUptime
        let deadline = validForSeconds.flatMap {
            HermesCalibrationLeasePolicy.deadline(now: now, validForSeconds: $0)
        }
        calibrationMaintenanceActive = calibrationSessionOwned && confirmed && deadline != nil
        calibrationCloudLeaseDeadline = calibrationMaintenanceActive ? deadline : nil
        if let deadline = calibrationCloudLeaseDeadline {
            let generation = connectionGeneration
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.connectionGeneration == generation,
                      self.calibrationCloudLeaseDeadline == deadline else { return }
                self.calibrationCloudLeaseDeadline = nil
                self.calibrationCloudLeaseExpiry = nil
                self.calibrationMaintenanceActive = false
            }
            calibrationCloudLeaseExpiry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now), execute: work)
        }
        // Best-effort remote reminder state must never replace a BLE operation
        // result, nor gate recording or saving a locally owned calibration.
    }
    private func updateCalibrationSession(active: Bool, owned: Bool,
                                          remainingSeconds: UInt16? = nil,
                                          invalidateStatusOnExpiry: Bool = false) {
        let previousOwned = calibrationSessionOwned
        let ownershipChanged = previousOwned != owned
        let activityChanged = calibrationSessionActive != active
        calibrationSessionOwned = owned
        calibrationSessionActive = active
        if !owned {
            calibrationCloudLeaseExpiry?.cancel(); calibrationCloudLeaseExpiry = nil
            calibrationCloudLeaseDeadline = nil; calibrationMaintenanceActive = false
        }
        calibrationLeaseExpiry?.cancel(); calibrationLeaseExpiry = nil
        calibrationSessionDeadline = nil
        let now = ProcessInfo.processInfo.systemUptime
        if active, owned, let remainingSeconds,
           let expires = NTCCalibrationLeasePolicy.deadline(
                now: now, remainingSeconds: remainingSeconds) {
            // The grace below belongs only to reminder suppression. Writes
            // stop at the device's reported expiry, even if the timer is late.
            calibrationSessionDeadline = now + TimeInterval(remainingSeconds)
            let generation = connectionGeneration
            let deadline = DispatchTime.now() + max(0, expires - now)
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.connectionGeneration == generation,
                      self.calibrationSessionOwned else { return }
                self.updateCalibrationSession(active: false, owned: false)
                if invalidateStatusOnExpiry { self.calibrationState = nil }
                self.calibrationMessage = "设备校准会话已到期；原有校准保持不变，请重新读取"
            }
            calibrationLeaseExpiry = work
            DispatchQueue.main.asyncAfter(deadline: deadline, execute: work)
        }
        if NTCCalibrationLeasePolicy.shouldReportOwnership(
                previousOwned: previousOwned, owned: owned) {
            onCalibrationSessionChanged?(owned)
        }
        if activityChanged { onCalibrationActivityChanged?(active) }
    }

    private func observeCalibrationActivity(_ active: Bool) {
        if active {
            if !calibrationSessionActive {
                updateCalibrationSession(active: true, owned: false)
                calibrationMessage = "另一台已授权手机正在校准；本机提醒已临时暂停"
            }
        } else if calibrationSessionActive {
            updateCalibrationSession(active: false, owned: false)
            if calibrationState?.sessionActive == true { calibrationState = nil }
            calibrationMessage = "校准维护已结束；等待新的连续温度样本"
        }
    }
    private static func calibrationError(_ error: Int16) -> String {
        switch error {
        case -11: return "温度尚未稳定，请继续等待后重新采集"
        case -16: return "另一台已授权手机正在校准，请刷新状态"
        case -34, -22: return "两点间距、方向或修正幅度未通过设备校验"
        case -116: return "校准草稿已由其他控制端更新，请重新读取"
        case -5, -74: return "设备未能安全保存草稿，原有校准保持不变"
        default: return "设备拒绝本次校准操作（\(error)），原有校准保持不变"
        }
    }
    func setScreenName(_ value: String) {
        guard DeviceShortName.valid(value), screenNameSupported else {
            screenNameMessage = "请输入1至8位英文字母或数字"; return
        }
        guard !screenNameBusy else { return }
        pendingScreenName = value; screenNameDeadline = Date().addingTimeInterval(8)
        screenNameBusy = true
        screenNameMessage = "正在写入设备"
        enqueue(Self.deviceAlias, Data(value.utf8))
    }
    private func scheduleScreenNameRead(after delay: TimeInterval = 0.5) {
        screenNamePoll?.cancel()
        let generation = connectionGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == generation,
                  self.pendingScreenName != nil, self.ready else { return }
            self.enqueue(Self.deviceAlias, nil)
        }
        screenNamePoll = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func finishScreenNameWrite(_ message: String) {
        screenNamePoll?.cancel(); screenNamePoll = nil
        pendingScreenName = nil; screenNameDeadline = nil; screenNameBusy = false
        screenNameMessage = message
    }
    private func enqueue(_ uuid: CBUUID, _ data: Data?) { operations.append((uuid, data)); pump() }
    func identify() {
        guard identifySupported, !identifyBusy, let identity else { return }
        let request = IdentifyRequest(id: UInt32.random(in: 1...UInt32.max), hardwareID: identity.hardwareID)
        identifyRequest = request; identifyBusy = true; identifyDeadline = Date().addingTimeInterval(7)
        identifyMessage = "正在请求设备显示编号…"
        enqueue(Self.identifyCharacteristic, request.command)
    }
    private func scheduleIdentityRead(after delay: Double = 0.35) {
        identifyPoll?.cancel()
        let generation = connectionGeneration
        let requestID = identifyRequest?.id
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == generation, self.ready,
                  let requestID, self.identifyRequest?.id == requestID else { return }
            self.enqueue(Self.identityCharacteristic, nil)
        }
        identifyPoll = work; DispatchQueue.main.asyncAfter(deadline: .now()+delay, execute: work)
    }
    func refreshWiFi() {
        guard wifiSupported else { wifiMessage = ready ? "当前固件未提供 Wi-Fi 配网" : "请先连接蓝牙设备"; return }
        guard activeOperation != Self.wifiStatus, !operations.contains(where: { $0.0 == Self.wifiStatus }) else { return }
        enqueue(Self.wifiStatus, nil)
    }
    @discardableResult func configureWiFi(ssid: String, password: String, open: Bool) -> Bool {
        guard wifiSupported, !wifiBusy, let data = DeviceWiFiCommand.credentials(ssid: ssid, password: password, open: open),
              let p = peripheral, data.count <= min(p.maximumWriteValueLength(for: .withResponse), p.maximumWriteValueLength(for: .withoutResponse)) else {
            wifiMessage = "无法发送，请检查连接、名称及密码长度"; return false
        }
        wifiBusy = true
        if wifiState?.associated == true || wifiState?.connecting == true {
            pendingWiFiCredentials = data; wifiDeadline = Date().addingTimeInterval(30)
            wifiMessage = "正在切换设备网络"; enqueue(Self.wifiCommand, DeviceWiFiCommand.disconnect)
        } else {
            wifiMessage = "正在发送网络配置"; enqueue(Self.wifiCommand, data)
        }
        return true
    }
    func connectWiFi() {
        guard wifiSupported, !wifiBusy, wifiState?.configured == true else { return }
        wifiBusy = true; wifiDeadline = Date().addingTimeInterval(60)
        wifiMessage = "正在请求设备连接"; enqueue(Self.wifiCommand, DeviceWiFiCommand.connect)
    }
    func searchWiFi() {
        guard wifiSupported, !wifiBusy else { return }
        guard characteristics[Self.wifiScan] != nil else { wifiMessage = "设备需要2.13系列固件才能搜索网络"; return }
        wifiNetworks = []; wifiBusy = true; wifiScanning = true
        wifiPreviousScan = nil; wifiDeadline = Date().addingTimeInterval(30)
        wifiMessage = "设备正在搜索附近 Wi-Fi"
        enqueue(Self.wifiScan, nil)
    }
    private func scheduleWiFiRead() {
        wifiPoll?.cancel()
        let device = peripheral?.identifier
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.peripheral?.identifier == device, self.wifiSupported else { return }
            if self.wifiScanning { self.enqueue(Self.wifiScan, nil) } else { self.refreshWiFi() }
        }
        wifiPoll = work; DispatchQueue.main.asyncAfter(deadline: .now()+2, execute: work)
    }
    private func calibrationAttemptAllows(_ command: NTCCalibrationCommand) -> Bool {
        guard command.requiresMeasurementAttempt else { return true }
        guard let attempt = pendingCalibrationAttempt else { return false }
        return calibrationAttemptGate.remainingBudget(for: attempt, now: ProcessInfo.processInfo.systemUptime) != nil
    }
    private func calibrationAuthorizationStillQueued(command: NTCCalibrationCommand?,
                                                    attempt: NTCCalibrationAttempt?) -> Bool {
        guard let command else { return true }
        return pendingCalibrationCommand == command && pendingCalibrationAttempt == attempt &&
            calibrationAttemptAllows(command) && operations.contains {
                $0.0 == Self.calibrationControlCharacteristic && $0.1 == command.data
            }
    }
    private func pump() {
        guard activeOperation == nil, !operations.isEmpty, let p = peripheral, p.state == .connected else { return }
        let next = operations[0]
        if next.0 == Self.calibrationControlCharacteristic, next.1 != nil {
            guard let intent = pendingCalibrationIntent,
                  pendingCalibrationCommand == intent.command,
                  next.1 == intent.command.data else {
                // Orphaned old queue item cannot finish a newer command.
                operations.removeFirst(); pump(); return
            }
            guard calibrationAttemptAllows(intent.command),
                  calibrationCommandGeneration == connectionGeneration,
                  intent.canSend(status: calibrationState,
                    modeReady: calibrationModeReadiness == .ready,
                    ownedSessionValid: calibrationSessionValid) else {
                operations.removeFirst()
                finishCalibration(SimpleCalibrationUserMessage.localWriteRejected)
                pump()
                return
            }
        }
        let publicWrite = next.1 != nil && [Self.target, Self.timeSync, Self.deviceAlias, Self.wifiCommand,
                                            Self.backupControl, Self.modeCharacteristic,
                                            Self.calibrationControlCharacteristic].contains(next.0)
        let requiresAccess = publicWrite || next.0 == Self.modeCharacteristic
        if next.0 == Self.modeCharacteristic, modeBusy,
           let started = modeStartedAt, ProcessInfo.processInfo.systemUptime - started >= 12 {
            expireMode(modeTransaction); return
        }
        // A mode command is still checked by firmware on every ATT request.
        // Reuse the current connection's existing valid operation lease, just
        // as ensureOperationAccess does; no extra RTT is needed to preflight
        // a permission that hardware will authoritatively check at the write.
        if next.0 == Self.modeCharacteristic, modeBusy, !modeAccessAdmitted,
           !preparingPublicWrite, operationState?.canOperate == true,
           (operationState?.remaining(at: ProcessInfo.processInfo.systemUptime) ?? 0) > 300 {
            modeAccessAdmitted = true; recordMode("authorized_cached")
        }
        let modeAdmission = next.0 == Self.modeCharacteristic && modeBusy && modeAccessAdmitted &&
            operationState?.canOperate == true &&
            (operationState?.remaining(at: ProcessInfo.processInfo.systemUptime) ?? 0) > 0
        let itemAdmission = publicWriteAdmitted && publicWriteAdmission?.0 == next.0 && publicWriteAdmission?.1 == next.1
        if requiresAccess && accessSupported && !itemAdmission && !modeAdmission {
            guard !preparingPublicWrite else { return }
            preparingPublicWrite = true
            publicWriteAdmitted = false; publicWriteAdmission = nil
            let generation = connectionGeneration
            publicAuthorizationSequence &+= 1
            let authorizationSequence = publicAuthorizationSequence
            let authorizationMode = next.0 == Self.modeCharacteristic ? modeTransaction : nil
            publicAuthorizationMode = authorizationMode
            let authorizationCommand = next.0 == Self.calibrationControlCharacteristic ? pendingCalibrationCommand : nil
            let authorizationAttempt = authorizationCommand == nil ? nil : pendingCalibrationAttempt
            if authorizationMode != nil, modeBusy { recordMode("authorization_started") }
            publicAuthorizationTask = Task { @MainActor in
                defer {
                    if generation == connectionGeneration && authorizationSequence == publicAuthorizationSequence {
                        preparingPublicWrite = false; publicAuthorizationMode = nil
                        publicAuthorizationTask = nil; resumeModeRecovery(); pump()
                    }
                }
                @MainActor func stillQueued() -> Bool {
                    generation == connectionGeneration && authorizationSequence == publicAuthorizationSequence &&
                    (authorizationMode == nil || authorizationMode == modeTransaction) &&
                    operations.contains { $0.0 == next.0 && $0.1 == next.1 } &&
                    calibrationAuthorizationStillQueued(command: authorizationCommand, attempt: authorizationAttempt)
                }
                do {
                    try await ensureOperationAccess()
                    try Task.checkCancellation()
                    guard stillQueued() else { return }
                    try await refreshOperationState()
                    try Task.checkCancellation()
                    guard stillQueued() else { return }
                    guard operationState?.canOperate == true else { throw DeviceOperationError.locked }
                    publicWriteAdmitted = true
                    publicWriteAdmission = next
                    if authorizationMode != nil, modeBusy {
                        modeAccessAdmitted = true; recordMode("authorized")
                    }
                } catch {
                    guard stillQueued() else { return }
                    // Remove only this rejected write; observation/read requests continue.
                    if let index = operations.firstIndex(where: { $0.0 == next.0 && $0.1 == next.1 }) { operations.remove(at: index) }
                    operationMessage = error.localizedDescription; status = operationMessage
                    if next.0 == Self.target { pendingTarget = nil }
                    if next.0 == Self.deviceAlias { finishScreenNameWrite(operationMessage) }
                    if next.0 == Self.wifiCommand { pendingWiFiCredentials = nil; wifiBusy = false; wifiMessage = operationMessage }
                    if next.0 == Self.backupControl { stopBackup(operationMessage) }
                    if next.0 == Self.modeCharacteristic { finishMode(operationMessage) }
                    if next.0 == Self.calibrationControlCharacteristic { finishCalibration(operationMessage) }
                    if next.0 == Self.timeSync { timeSyncAttempts = 2 }
                }
            }
            return
        }
        if requiresAccess { publicWriteAdmitted = false; publicWriteAdmission = nil }
        let (uuid,queuedData) = operations.removeFirst()
        var data = queuedData
        if uuid == Self.calibrationControlCharacteristic,
           let command = pendingCalibrationCommand, command.opcode == .roundStart {
            guard let attempt = pendingCalibrationAttempt, let state = calibrationState,
                  let budget = calibrationAttemptGate.remainingBudget(for: attempt, now: ProcessInfo.processInfo.systemUptime),
                  let updated = NTCCalibrationCommand.startComparison(status: state, point: Int(command.pointIndex),
                    budgetMilliseconds: budget, requestID: command.requestID) else {
                finishCalibration("本次对比已到期，请搅匀水后重新测量"); pump(); return
            }
            pendingCalibrationCommand = updated
            pendingCalibrationIntent = NTCCalibrationWriteIntent(command: updated, status: state)
            data = updated.data
        }
        if uuid == Self.deviceAlias && data != nil { screenNameDeadline = Date().addingTimeInterval(8) }
        guard let c = characteristics[uuid] else {
            if uuid == Self.calibrationControlCharacteristic { finishCalibration("设备校准通道无效，未发送写入") }
            pump(); return
        }
        if uuid == Self.calibrationControlCharacteristic, let command = pendingCalibrationCommand {
            if command.requiresMeasurementAttempt {
                guard let attempt = pendingCalibrationAttempt,
                      calibrationAttemptGate.admitTransport(command, attempt: attempt, now: ProcessInfo.processInfo.systemUptime) else {
                    finishCalibration("本次测量已取消或到期，未发送写入"); pump(); return
                }
            }
            calibrationCommandDispatched = true
        }
        activeOperation = uuid
        if uuid == Self.modeCharacteristic {
            activeModeTransaction = modeTransaction
            if modeBusy { recordMode(data == nil ? "read_sent" : "write_sent") }
        }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }; self.status = "蓝牙请求超时，正在重新连接"
            if let p = self.peripheral { self.central?.cancelPeripheralConnection(p) }
        }
        operationTimeout = timeout; DispatchQueue.main.asyncAfter(deadline: .now()+10, execute: timeout)
        if let data { p.writeValue(data, for: c, type: .withResponse) } else { p.readValue(for: c) }
    }
    private func finish(_ uuid: CBUUID) {
        if activeOperation == uuid {
            operationTimeout?.cancel(); activeOperation = nil
            if uuid == Self.modeCharacteristic { activeModeTransaction = nil }
            resumeModeRecovery()
            pump()
        }
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p.identifier == desired else { return }
        let modeCallback = activeModeTransaction
        if c.uuid != Self.modeCharacteristic { finish(c.uuid) }
        defer { if c.uuid == Self.modeCharacteristic { finish(c.uuid) } }
        if c.uuid == accessCharacteristic {
            completeAccess(error.map { .failure($0) } ?? .success(Data()))
            return
        }
        if c.uuid == Self.registrationCharacteristic {
            if let error { completeRegistration(.failure(error)) }
            else if registrationContinuation != nil { enqueue(Self.registrationCharacteristic, nil) }
            return
        }
        if c.uuid == Self.backupControl {
            if error != nil { stopBackup("备份传输中断，设备保留未确认数据") }
            else { scheduleBackupStatus() }
            return
        }
        if c.uuid == Self.identifyCharacteristic {
            if error != nil {
                identifyBusy = false; identifyRequest = nil; identifyDeadline = nil
                identifyMessage = "设备未接受识别请求，请稍后重试"
            } else if identifyRequest != nil {
                identifyMessage = "设备已收到请求，等待屏幕确认…"
                scheduleIdentityRead()
            }
            return
        }
        if c.uuid == Self.wifiCommand {
            if error != nil { pendingWiFiCredentials = nil; wifiBusy = false; wifiScanning = false; wifiDeadline = nil; wifiMessage = "设备未接受请求，请刷新状态后重试" }
            else { wifiMessage = "设备已接收请求，等待状态回读"; scheduleWiFiRead() }
            return
        }
        if c.uuid == Self.modeCharacteristic {
            guard modeCallback == modeTransaction, modeBusy else { return }
            recordMode(error == nil ? "write_ack" : "write_rejected")
            if error != nil {
                // A lock/lease may have changed since the cached admission.
                // A retry must obtain fresh state instead of reusing it again.
                operationState = nil
                finishMode("设备未接受模式请求，请刷新后重试")
            }
            else { modeMessage = "设备已收到请求，等待实际状态回读"; scheduleModeRead() }
            return
        }
        if c.uuid == Self.calibrationControlCharacteristic {
            if error != nil {
                finishCalibration("设备未接受校准请求；原有校准保持不变")
            } else {
                calibrationMessage = "设备已接收请求，正在回读持久状态"
                scheduleCalibrationRead()
            }
            return
        }
        if c.uuid == Self.timeSync {
            if error == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.enqueue(Self.timeStatus, nil)
                }
            } else {
                timeSyncAttempts = 2
            }
            return
        }
        if c.uuid == Self.deviceAlias {
            if error != nil { finishScreenNameWrite("设备未接受名称") }
            else {
                screenNameMessage = "正在确认设备已保存名称"
                scheduleScreenNameRead()
            }
            return
        }
        if error != nil { status = "写入未确认"; pendingTarget = nil; return }
        if c.uuid == Self.target {
            DispatchQueue.main.asyncAfter(deadline: .now()+0.5) { [weak self] in self?.enqueue(Self.target, nil) }
        }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p.identifier == desired else { return }
        let modeCallback = activeModeTransaction
        // Publish calibration/mode readback before a queued calibration write
        // is revalidated. Otherwise pump() could send against the old snapshot.
        let calibrationReadback = c.uuid == Self.calibrationStatusCharacteristic || c.uuid == Self.calibrationComparisonCharacteristic || c.uuid == Self.modeCharacteristic
        if !calibrationReadback { finish(c.uuid) }
        defer { if calibrationReadback { finish(c.uuid) } }
        if c.uuid == accessCharacteristic {
            if let error { completeAccess(.failure(error)) }
            else if let data = c.value { completeAccess(.success(data)) }
            else { completeAccess(.failure(RegistrationError.invalid)) }
            return
        }
        if c.uuid == Self.registrationCharacteristic {
            if let error { completeRegistration(.failure(error)) }
            else if let data = c.value { completeRegistration(.success(data)) }
            else { completeRegistration(.failure(RegistrationError.invalid)) }
            return
        }
        if c.uuid == Self.deviceAlias {
            guard error == nil, let data = c.value, let value = String(data: data, encoding: .utf8) else {
                if pendingScreenName != nil, Date() < (screenNameDeadline ?? .distantPast) {
                    scheduleScreenNameRead(after: 0.8)
                } else { finishScreenNameWrite("设备名称回读失败") }
                return
            }
            screenName = value
            if let pendingScreenName {
                if value == pendingScreenName {
                    finishScreenNameWrite("设备已保存名称：" + value)
                } else if Date() < (screenNameDeadline ?? .distantPast) {
                    screenNameMessage = "正在确认设备已保存名称"
                    scheduleScreenNameRead(after: 0.8)
                } else {
                    finishScreenNameWrite("设备未确认新名称，当前仍为：" + value)
                }
            } else { screenNameMessage = "设备屏幕名称：" + value }
            return
        }
        if c.uuid == Self.batchStatus || c.uuid == Self.backupData {
            guard error == nil, let data = c.value else { stopBackup("备份读取失败，稍后重试"); return }
            do {
                if c.uuid == Self.batchStatus { try handleBatchStatus(data) }
                else { try handleBackupData(data) }
            } catch { stopBackup("备份未通过校验或存储已满，未确认设备数据") }
            return
        }
        if c.uuid == Self.identityCharacteristic {
            guard error == nil, let data = c.value, let packet = try? DeviceIdentityPacket(data) else {
                identifyBusy = false; identifyRequest = nil; identifyDeadline = nil
                identifyMessage = "设备编号读取失败，请重新连接后重试"; return
            }
            if let identity, identity.hardwareID != packet.identity.hardwareID {
                identifyMessage = "设备身份变化，识别已取消"; disconnect(); return
            }
            identity = packet.identity; onIdentity?(packet.identity)
            updatePhoneRelayPolicy(blocked: pendingTemperatureUpload != nil)
            guard ready, let request = identifyRequest else { return }
            if request.confirmed(by: packet) {
                identifyMessage = "\(packet.identity.name) 正在显示大编号，随后自动恢复"
                // Keep the button disabled until the device's own timer has expired.
                scheduleIdentityRead(after: Double(packet.remainingMS)/1000 + 0.15)
            } else if packet.requestID == request.id && packet.applied && packet.remainingMS == 0 {
                identifyMessage = "\(packet.identity.name) 识别显示已结束"
                identifyBusy = false; identifyRequest = nil; identifyDeadline = nil
            } else if let deadline = identifyDeadline, Date() < deadline {
                scheduleIdentityRead()
            } else {
                identifyMessage = "未确认屏幕显示，请查看设备后重试"
                identifyBusy = false; identifyRequest = nil; identifyDeadline = nil
            }
            return
        }
        if c.uuid == Self.wifiStatus {
            guard error == nil, let data = c.value, let state = try? DeviceWiFiStatus(data) else {
                pendingWiFiCredentials = nil; wifiBusy = false; wifiDeadline = nil; wifiMessage = "Wi-Fi 状态读取失败，请重试"; return
            }
            wifiState = state
            if wifiScanning { return }
            if let credentials = pendingWiFiCredentials {
                if !state.associated && !state.connecting {
                    pendingWiFiCredentials = nil; wifiDeadline = nil
                    enqueue(Self.wifiCommand, credentials)
                } else if let deadline = wifiDeadline, Date() < deadline { scheduleWiFiRead() }
                else { pendingWiFiCredentials = nil; wifiBusy = false; wifiDeadline = nil; wifiMessage = "设备网络未断开，未发送新配置" }
                return
            }
            if let deadline = wifiDeadline, !state.connected, Date() < deadline {
                wifiMessage = "等待设备联网确认"; scheduleWiFiRead()
            } else {
                wifiBusy = false
                wifiMessage = wifiDeadline != nil && !state.connected ? "暂未确认联网，请检查网络及密码后重试" : "已读取设备当前状态"
                wifiDeadline = nil
            }
            return
        }
        if c.uuid == Self.wifiScan {
            guard error == nil, let data = c.value, let scan = try? WiFiScanSnapshot(data) else {
                wifiScanning = false; wifiBusy = false; wifiDeadline = nil; wifiMessage = "搜索结果读取失败"; return
            }
            wifiScanGeneration = scan.generation
            if wifiScanning && wifiPreviousScan == nil {
                wifiPreviousScan = scan.generation
                enqueue(Self.wifiCommand, DeviceWiFiCommand.scan); return
            }
            if let deadline = wifiDeadline, Date() < deadline, scan.active || scan.generation == wifiPreviousScan || scan.generation == 0 {
                scheduleWiFiRead(); return
            }
            let timedOut = scan.active || scan.generation == wifiPreviousScan || scan.generation == 0
            wifiNetworks = timedOut || scan.failed ? [] : scan.networks
            wifiMessage = timedOut ? "搜索超时，请重试" : scan.failed ? "设备搜索失败，请重试" : wifiNetworks.isEmpty ? "未发现可见网络，请靠近路由器重试" : "请选择 Wi-Fi"
            wifiScanning = false; wifiBusy = false; wifiDeadline = nil; return
        }
        if c.uuid == Self.calibrationStatusCharacteristic || c.uuid == Self.calibrationComparisonCharacteristic {
            guard error == nil, let data = c.value, let state = NTCCalibrationStatus(data) else {
                calibrationState = nil
                calibrationMaintenanceActive = false
                if pendingCalibrationCommand != nil {
                    finishCalibration("设备校准状态回读失败；未确认写入结果，请重新读取后决定")
                } else {
                    calibrationMessage = "设备校准协议不兼容或状态损坏，需要更新固件"
                }
                return
            }
            calibrationState = state
            updateCalibrationSession(active: state.sessionActive, owned: state.sessionOwned,
                remainingSeconds: state.sessionRemainingSeconds,
                invalidateStatusOnExpiry: true)
            if pendingCalibrationCommand == nil {
                drainComparisonCancellation()
                if pendingCalibrationCommand != nil { return }
            }
            guard let command = pendingCalibrationCommand else {
                if state.sessionActive && !state.sessionOwned {
                    calibrationMessage = "另一台已授权手机正在校准"
                } else if state.sessionOwned {
                    calibrationMessage = "此手机持有校准草稿；会话剩余 \(state.sessionRemainingSeconds) 秒"
                } else if state.hasActiveCalibration {
                    calibrationMessage = state.hasDraft ? "已读取生效校准和未提交草稿" : "已读取设备生效校准"
                } else {
                    calibrationMessage = state.hasDraft ? "已读取未提交草稿" : "设备尚未保存两点校准"
                }
                return
            }
            guard calibrationCommandGeneration == connectionGeneration else {
                finishCalibration("连接已变化，未用旧回包确认校准；请重新读取")
                return
            }
            let expired = Date() >= (calibrationDeadline ?? .distantPast)
            switch NTCCalibrationConfirmation.evaluate(state, command: command, deadlineExpired: expired) {
            case .complete:
                guard pendingCalibrationIntent?.matchesCompletedReadback(state) == true else {
                    finishCalibration("校准结果与本次记录不符，未确认完成；请刷新后核对")
                    return
                }
                switch command.opcode {
                case .begin, .beginNew:
                    finishCalibration("校准草稿已由此手机取得；等待 P1、P2 稳定后采集")
                case .capture:
                    finishCalibration("第\(Int(command.pointIndex) + 1)点已保存为设备草稿")
                case .roundStart:
                    finishCalibration("正在对比温度")
                case .roundBind:
                    finishCalibration(command.pointIndex == 0 ? "常温已完成" : "冷水已完成")
                case .roundCancel:
                    finishCalibration("本次对比已结束")
                case .commit:
                    finishCalibration("校准已保存到设备；请在独立约 13°C 点复核 P1、P2")
                case .abort:
                    finishCalibration("草稿已取消；原有已生效校准保持不变")
                }
            case .poll:
                calibrationMessage = "设备正在处理并保存，请勿重复提交"
                scheduleCalibrationRead(after: 0.4)
            case .conflict:
                finishCalibration("校准状态已由其他控制端更新，请重新读取后再操作")
            case .rejected(let code):
                finishCalibration(Self.calibrationError(code))
            case .fail:
                finishCalibration("未在时限内确认校准结果；请重新读取，勿盲目重试")
            }
            return
        }
        if c.uuid == Self.modeCharacteristic {
            // A timed-out/old ATT response must drain but cannot confirm a retry.
            guard modeCallback == modeTransaction else { return }
            guard error == nil, let data = c.value, let state = DeviceModeState(data) else {
                operationState = nil
                if modeBusy { finishMode("设备模式回读失败，请重试") }
                else { modeState = nil; modeMessage = "设备实际模式未知" }
                return
            }
            modeState = state
            updatePhoneRelayPolicy(blocked: pendingTemperatureUpload != nil)
            if let enabled = pendingTemperatureUpload, let requestID = modeRequestID,
               let revision = modeExpectedRevision {
                switch TemperatureUploadConfirmation.evaluate(state, enabled: enabled,
                    requestID: requestID, expectedRevision: revision,
                    expired: Date() >= (modeDeadline ?? .distantFuture)) {
                case .complete:
                    finishMode(enabled ? "测温上传已开启 · 每5分钟一批" : "测温上传已关闭 · Wi-Fi 已停止")
                case .poll: scheduleModeRead(after: 0.25)
                case .conflict: finishMode("设置已变化，请重新读取后操作")
                default: finishMode("尚未确认 Wi-Fi 已停止，请重新读取")
                }
                return
            }
            if modeBusy {
                recordMode("readback applied=\(state.applied.rawValue) desired=\(state.desired.rawValue) pending=\(state.isTransitionPending) gas_stopped=\(state.isGasStopped) request=\(state.lastRequestID) revision=\(state.revision)")
            }
            let expired = Date() >= (modeDeadline ?? .distantFuture)
            if modeObservingExistingTransition, let pendingMode {
                if state.desired != pendingMode {
                    finishMode("设备模式已由其他控制端更新，请重新选择")
                } else if state.applied == pendingMode && !state.isTransitionPending {
                    finishMode(Self.modeDescription(state))
                } else if expired {
                    finishMode("设备未确认模式切换，当前为\(state.applied.label)")
                } else {
                    modeMessage = Self.modeDescription(state); scheduleModeRead(after: 0.25)
                }
                return
            }
            switch DeviceModeConfirmation.evaluate(state, target: pendingMode,
                                                   retryWiFi: pendingModeRetry,
                                                   deadlineExpired: expired,
                                                   requestID: modeRequestID,
                                                   expectedRevision: modeExpectedRevision,
                                                   commandSent: modeCommandSent) {
            case .complete:
                finishMode(Self.modeDescription(state))
            case .write:
                let requestID = modeRequestID ?? state.nextRequestID
                modeRequestID = requestID
                if let pendingMode, state.desired == pendingMode && state.isTransitionPending {
                    modeObservingExistingTransition = true
                    modeExpectedRevision = state.revision
                    modeMessage = Self.modeDescription(state); scheduleModeRead(after: 0.25)
                } else {
                    modeExpectedRevision = state.revision; modeCommandSent = true
                    let command = pendingMode.map { state.setCommand($0, requestID: requestID) } ??
                        state.retryWiFiCommand(requestID: requestID)
                    enqueueMode(command)
                }
            case .conflict:
                finishMode("设备模式已由其他控制端更新，请重新选择")
            case .poll:
                modeMessage = Self.modeDescription(state); scheduleModeRead(after: 0.25)
            case .fail:
                if pendingMode != nil { finishMode("设备未确认模式切换，当前为\(state.applied.label)") }
                else { finishMode("设备仍处于仅蓝牙模式，请检查网络配置") }
            }
            return
        }
        if c.uuid == Self.timeStatus {
            guard error == nil, let data = c.value, let state = DeviceTimeStatus(data) else { return }
            let now = Date()
            guard state.needsAuthenticatedPhoneSync(at: now), timeSyncAttempts < 2,
                  characteristics[Self.timeSync] != nil,
                  let request = DeviceTimeStatus.request(at: now) else { return }
            timeSyncAttempts += 1
            enqueue(Self.timeSync, request)
            return
        }
        guard error == nil, let data = c.value else { status = "读取失败"; return }
        do {
            if c.uuid == Self.temperature {
                let packet = try TemperaturePacket(data); onTemperature?(packet); enqueue(Self.ack, packet.acknowledgement)
            } else if c.uuid == Self.health {
                let health = try HealthPacket(data)
                observeCalibrationActivity(health.calibrationSessionActive)
                onHealth?(health)
            }
            else if c.uuid == Self.target {
                let b = Array(data)
                guard b.count == 6, b[0] == 1 else { throw WireError.invalidPacket }
                let value = Double(UInt16(b[4]) | UInt16(b[5]) << 8)/10
                guard (0.1...40).contains(value) else { throw WireError.invalidPacket }
                // Firmware bit1 means persistence is still pending; don't claim saved yet.
                if b[1] & 2 != 0 || pendingTarget.map({ abs($0-value) > 0.01 }) == true {
                    targetRetries += 1
                    if targetRetries < 8 { DispatchQueue.main.asyncAfter(deadline: .now()+1) { [weak self] in self?.enqueue(Self.target, nil) } }
                    else { status = "目标尚未同步，请重试"; pendingTarget = nil }
                    return
                }
                pendingTarget = nil; targetValue = value; onTarget?(value)
            }
        } catch { status = "收到不兼容或损坏的数据"; onDisconnect?() }
    }
}

import Foundation
import Combine
#if !PRODUCT1203_TEST
import CoreBluetooth
import OSLog
#endif

// The local CoreBluetooth UUID is only meaningful on this phone. These rows
// never enter the I53 roster or cloud telemetry.
final class Product1203Client: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Row: Identifiable {
        let id: UUID
        var sample: Broadcast
        var received: Date
        var sampleTick: TimeInterval
        var alias: String?
        var publicCode: String?
        var connectable: Bool?
        var radioAvailable = true
        var verifiedOnThisPhone = false
        var targetMilli: Int32?
        struct LampReading: Equatable {
            let value: ProbeLamp
            let date: Date
        }
        private(set) var lampReading: LampReading?
        fileprivate var lampOffUptime: UInt32?
        fileprivate var radioCandidate: (uptime: UInt32, tick: TimeInterval)?
        mutating func radioTick(for uptime: UInt32, arrival: TimeInterval) -> TimeInterval? {
            let advance = Int32(bitPattern: uptime &- sample.uptime)
            let expected = sampleTick + Double(advance)
            if advance >= 0 && (-5...15).contains(arrival - expected) {
                radioCandidate = nil
                return min(arrival, expected)
            }
            if advance < 0 && arrival - sampleTick <= 15 { return nil }
            // Radio callbacks may be batched after sleep. Only a paced pair
            // establishes a new device clock after a reboot or long gap.
            guard radioCandidate?.uptime != uptime else { return nil }
            let prior = radioCandidate
            radioCandidate = (uptime, arrival)
            guard let prior else { return nil }
            let elapsed = arrival - prior.tick
            let step = Int32(bitPattern: uptime &- prior.uptime)
            guard step >= 2, step <= 15, elapsed >= 1, abs(elapsed - Double(step)) <= 3.6 else { return nil }
            radioCandidate = nil
            lampOffUptime = nil
            setLamp(nil)
            return arrival
        }
        var isMeasuring = false
        var isKnownOnThisPhone = false
        var wineTemperature: Double? {
            guard let p1 = sample.temperatures[0], let p2 = sample.temperatures[1] else { return nil }
            return (Double(p1) + Double(p2)) / 20
        }
        static func targetLabel(_ value: Int32?) -> String {
            value.map { TemperatureRange.format($0) + "°C" } ?? "—"
        }
        static func title(_ alias: String?, publicCode: String? = nil, id: UUID) -> String {
            if let alias, !alias.isEmpty, DeviceAlias.publicCode(alias) == nil { return alias }
            return publicCode ?? alias.flatMap { $0.isEmpty ? nil : $0 } ?? "1203 · \(id.uuidString.prefix(4))"
        }
        var targetLabel: String { Self.targetLabel(targetMilli) }
        @discardableResult mutating func setLamp(_ value: ProbeLamp?) -> Bool {
            if value != nil && sample.usesZoneLamp && lampOffUptime == sample.uptime { return false }
            // The firmware expires or invalidates a conversion by advertising off
            // with its original uptime. Late snapshots cannot revive it.
            if sample.usesZoneLamp && value?.code == 203 { lampOffUptime = sample.uptime }
            let next = value.map { LampReading(value: $0, date: received) }
            guard next != lampReading else { return false }
            lampReading = next
            return true
        }
        func currentLamp(at date: Date) -> ProbeLamp? {
            guard isFresh(at: date), let reading = lampReading,
                  (0...15).contains(date.timeIntervalSince(reading.date)) else { return nil }
            return reading.value
        }
        var title: String { Self.title(alias, publicCode: publicCode, id: id) }
        func isFresh(at now: Date) -> Bool { radioAvailable && (0..<15).contains(now.timeIntervalSince(received)) }
        func isDisplayable(at now: Date) -> Bool {
            (0...Product1203Client.nearbyRetention).contains(now.timeIntervalSince(received))
        }
    }
    struct Session: Identifiable, Equatable {
        let id = UUID()
        let device: UUID
    }
    enum Phase: Equatable {
        case idle, connecting, discovering, waitingForButton, authenticating, readingAlias
        case ready, writing, verifying, failed
    }
    private struct Pending {
        let field: CBUUID
        let data: Data
    }
    static let serviceID = CBUUID(string: Broadcast.serviceID)
    static let accessID = CBUUID(string: Broadcast.accessID)
    static let rangeID = CBUUID(string: Broadcast.rangeID)
    static let aliasID = CBUUID(string: DeviceAlias.characteristicID)
    static let temperatureID = CBUUID(string: Broadcast.temperatureID)
    static let sampleTargetID = CBUUID(string: Broadcast.sampleTargetID)
    static let sampleLampID = CBUUID(string: Broadcast.sampleLampID)
    static let nearbyCapacity = 32
    static let nearbyRetention: TimeInterval = 600
    @Published private(set) var rows: [Row] = []
    @Published private(set) var knownProbeIDs: [UUID] = []
    @Published private(set) var measuringID: UUID?
    let measurementLog = Product1203MeasurementLog()
    var onNearbyMeasurementChanged: (() -> Void)?
    var onMeasurementChanged: ((_ startIfNeeded: Bool) -> Void)?
    var onBluetoothTemperature: ((Date) -> Void)?
    @Published private(set) var session: Session?
    @Published private(set) var phase: Phase = .idle { didSet { if phase != oldValue { log("phase=\(phase)") } } }
    @Published private(set) var range: TemperatureRange?
    @Published private(set) var alias: String?
    @Published private(set) var message: String?
    @Published private(set) var scanIssue: String?
    private var central: CBCentralManager!
    private var devices: [UUID: (peripheral: CBPeripheral, lastSeen: Date)] = [:]
    private var active: CBPeripheral?
    private var retiring: CBPeripheral?
    private var foreground = false
    private var rangeField: CBCharacteristic?
    private var aliasField: CBCharacteristic?
    private var accessField: CBCharacteristic?
    private var temperatureField: CBCharacteristic?
    private var sampleTargetField: CBCharacteristic?
    private var sampleTargetReadAt: TimeInterval?
    private var sampleLampField: CBCharacteristic?
    private var sampleLampReadAt: TimeInterval?
    private var streamAccess: CBCharacteristic?
    private var lastNotificationUptime: UInt32?
    private var clockConfirmedOnLink = false
    private var clockCandidate: (uptime: UInt32, tick: TimeInterval)?
    private let tick: () -> TimeInterval
    private static let clockStart = ContinuousClock.now
    private static func continuousSeconds() -> TimeInterval {
        let elapsed = clockStart.duration(to: .now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }
    private var streamDeadline: DispatchWorkItem?
    private var nextStreamAttempt = Date.distantPast
    private var retryStream: DispatchWorkItem?
    private var restoredLink: CBPeripheral?
    private var authorizationRetries = 0
    private var deadline: DispatchWorkItem?
    private var poll: DispatchWorkItem?
    private var pending: [UUID: Pending] = [:]
    private var guestCandidate: UUID?
    private var guestVerified = false
    private var recoveryRead: Session?
    private var nextMetadataAttempt = Date.distantPast
    private static let guestSelection = "vinlumis.1203.measuring.local"
    private let defaults: UserDefaults
    private(set) var targetAccount: String?
    private var scope: String { targetAccount.map { "user." + $0 } ?? "local" }
    private var targetKey: String { "vinlumis.1203.targets." + scope }
    private var aliasKey: String { "vinlumis.1203.aliases." + scope }
    private var publicCodesKey: String { "vinlumis.1203.publicCodes." + scope }
    private var measuringKey: String { "vinlumis.1203.measuring." + scope }
    private var knownKey: String { "vinlumis.1203.known." + scope }
    private var targets: [String: Int] = [:]
    private var aliases: [String: String] = [:]
    private var publicCodes: [String: String] = [:]

    init(account: String? = nil, defaults: UserDefaults = .standard, tick: (() -> TimeInterval)? = nil) {
        self.defaults = defaults
        self.tick = tick ?? Self.continuousSeconds
        targetAccount = account
        super.init()
        restoreAccountState()
        guestCandidate = eligibleGuestSelection
        if measuringID != nil || !measurementLog.broadcastReminders.isEmpty { makeCentral() }
    }

    private func restoreAccountState() {
        targets = defaults.dictionary(forKey: targetKey) as? [String: Int] ?? [:]
        aliases = defaults.dictionary(forKey: aliasKey) as? [String: String] ?? [:]
        measuringID = defaults.string(forKey: measuringKey).flatMap(UUID.init(uuidString:))
        let saved = defaults.stringArray(forKey: knownKey) ?? []
        var known = Set(saved.compactMap(UUID.init(uuidString:)))
        // Earlier builds only retained a verified target, alias, or selected session.
        known.formUnion(targets.keys.compactMap(UUID.init(uuidString:)))
        known.formUnion(aliases.keys.compactMap(UUID.init(uuidString:)))
        if let measuringID { known.insert(measuringID) }
        knownProbeIDs = known.sorted { $0.uuidString < $1.uuidString }
        if measuringID == nil, defaults.bool(forKey: measuringKey + ".stopped"),
           let id = knownProbeIDs.first(where: { targets[$0.uuidString] != nil || aliases[$0.uuidString] != nil }) {
            measuringID = id
            defaults.set(id.uuidString, forKey: measuringKey)
            defaults.set(id.uuidString, forKey: measuringKey + ".stream")
            defaults.removeObject(forKey: measuringKey + ".stopped")
        }
        let cached = defaults.dictionary(forKey: publicCodesKey) as? [String: String] ?? [:]
        publicCodes = Dictionary(uniqueKeysWithValues: knownProbeIDs.lazy.compactMap { id -> (String, String)? in
            guard let code = DeviceAlias.publicCode(cached[id.uuidString]) else { return nil }
            return (id.uuidString, code)
        }.prefix(Self.nearbyCapacity))
        if knownProbeIDs.map(\.uuidString) != saved { defaults.set(knownProbeIDs.map(\.uuidString), forKey: knownKey) }
        measurementLog.switchAccount(targetAccount)
    }

    func knownTitle(_ id: UUID) -> String {
        rows.first { $0.id == id }?.title ?? Row.title(aliases[id.uuidString], publicCode: publicCodes[id.uuidString], id: id)
    }
    func homeProbeIDs(at now: Date) -> [UUID] {
        let known = Set(knownProbeIDs)
        return rows.filter {
            (known.contains($0.id) || $0.publicCode != nil) && $0.isFresh(at: now)
                && $0.sample.temperatures.contains(where: { $0 != nil })
        }.map(\.id)
    }
    func knownTargetLabel(_ id: UUID) -> String {
        if let row = rows.first(where: { $0.id == id }) { return row.targetLabel }
        return Row.targetLabel(targets[id.uuidString].flatMap(Int32.init(exactly:)))
    }

    func hasMeasurementLink(_ id: UUID) -> Bool {
        active?.identifier == id && active?.state == .connected && temperatureField?.isNotifying == true
    }

    func setArrivalReminder(_ enabled: Bool, for id: UUID) {
        if enabled {
            let broadcast = rows.first(where: { $0.id == id })?.sample.supportsBroadcastTarget == true
            measurementLog.requestReminders(for: id, broadcast: broadcast) { [weak self] in self?.updateScan() }
        } else {
            measurementLog.setReminders(false, for: id)
            updateScan()
        }
    }

    private func rememberProbe(_ id: UUID) {
        guard !knownProbeIDs.contains(id) else { return }
        knownProbeIDs.append(id)
        defaults.set(knownProbeIDs.map(\.uuidString), forKey: knownKey)
        if let i = rows.firstIndex(where: { $0.id == id }) {
            rows[i].isKnownOnThisPhone = true
            rememberPublicCode(rows[i].publicCode, for: id)
        }
    }

    private func rememberPublicCode(_ code: String?, for id: UUID) {
        if let i = rows.firstIndex(where: { $0.id == id }), rows[i].publicCode != code {
            rows[i].publicCode = code
            if id != measuringID { onNearbyMeasurementChanged?() }
        }
        let key = id.uuidString
        guard knownProbeIDs.contains(id), publicCodes[key] != code else { return }
        if code != nil, publicCodes[key] == nil, publicCodes.count >= Self.nearbyCapacity,
           let evicted = publicCodes.keys.min() { publicCodes.removeValue(forKey: evicted) }
        publicCodes[key] = code
        defaults.set(publicCodes, forKey: publicCodesKey)
    }

    // Build 94 could start this phone's measurement as a guest during a
    // device-scope 403. Resume only its explicitly selected peripheral, after
    // verifying the destination account and seeing that device on the radio.
    private var eligibleGuestSelection: UUID? {
        guard let targetAccount, measuringID == nil,
              !defaults.bool(forKey: measuringKey + ".stopped"),
              let id = defaults.string(forKey: Self.guestSelection).flatMap(UUID.init(uuidString:)) else { return nil }
        let destinationKey = Self.guestSelection + ".destination"
        if let reserved = defaults.string(forKey: destinationKey), reserved != targetAccount { return nil }
        return id
    }
    struct ActivityMeasurement {
        let id: UUID
        let name: String
        let sample: Row?
        var lastValid: Row? = nil
        var linkInterrupted = false
    }
    private var lastValidMeasurement: Row?
    private var measurementLinkInterrupted = false
    var activityMeasurement: ActivityMeasurement? {
        if let id = measuringID {
            return .init(id: id, name: knownTitle(id), sample: rows.first { $0.id == id && $0.radioAvailable },
                         lastValid: lastValidMeasurement?.id == id ? lastValidMeasurement : nil,
                         linkInterrupted: measurementLinkInterrupted)
        }
        // Keep the already-running Activity updateable while locked. Before
        // identity and radio recovery, expose only the anonymous peripheral.
        return guestCandidate.map { .init(id: $0, name: "1203", sample: nil) }
    }
    func resumeGuestMeasurementIfNeeded() {
        guard let id = eligibleGuestSelection, let targetAccount else { return }
        defaults.set(targetAccount, forKey: Self.guestSelection + ".destination")
        guestCandidate = id
        guestVerified = true
        updateScan()
        if let row = rows.first(where: { $0.id == id && $0.isFresh(at: Date()) }) { resumeGuestMeasurement(row) }
    }

    private func resumeGuestMeasurement(_ row: Row) {
        guard guestVerified, guestCandidate == row.id, row.sample.hasBonds, measuringID == nil else { return }
        guestCandidate = nil
        defaults.removeObject(forKey: Self.guestSelection)
        rememberTarget(nil, for: row.id)
        rememberAlias(nil, for: row.id)
        startMeasuring(row.id)
        defaults.set(row.id.uuidString, forKey: measuringKey + ".metadata")
        recoverMetadataIfNeeded(row)
    }
    private func recoverMetadataIfNeeded(_ row: Row) {
        // When the pairing window is closed, access=1 proves this phone is
        // already bonded. This background read cannot open pairing or write.
        guard measuringID == row.id, row.sample.hasBonds, !row.sample.pairingOpen, session == nil,
              row.connectable != false || active?.state == .connected && active?.identifier == row.id,
              defaults.string(forKey: measuringKey + ".metadata") == row.id.uuidString,
              Date() >= nextMetadataAttempt else { return }
        nextMetadataAttempt = Date().addingTimeInterval(60)
        recoveryRead = open(row.id)
    }

    func startMeasuring(_ id: UUID) {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].isFresh(at: Date()), measuringID != id else { return }
        measurementLog.breakContinuity()
        lastValidMeasurement = nil
        if let previous = rows.firstIndex(where: { $0.isMeasuring }) { rows[previous].isMeasuring = false }
        rememberProbe(id)
        measurementLog.resetObservedArrival(id)
        guestCandidate = nil
        defaults.removeObject(forKey: measuringKey + ".stopped")
        if targetAccount == nil { defaults.removeObject(forKey: Self.guestSelection + ".destination") }
        measuringID = id
        resetStreamRetry()
        rows[i].isMeasuring = true
        defaults.set(id.uuidString, forKey: measuringKey)
        updateScan()
        if let p = active, owns(p), streamDevice == p.identifier, rows[i].verifiedOnThisPhone,
           let temperatureField, !temperatureField.isNotifying { p.setNotifyValue(true, for: temperatureField) }
        syncMeasurementLink()
        recordSample(rows[i], startIfNeeded: true)
    }

    func stopMeasuring() {
        guard measuringID != nil || guestCandidate != nil else { return }
        if guestCandidate != nil { defaults.removeObject(forKey: Self.guestSelection) }
        guestCandidate = nil; guestVerified = false
        if let recoveryRead { close(recoveryRead) }
        defaults.removeObject(forKey: measuringKey + ".metadata")
        measurementLog.breakContinuity()
        measuringID = nil
        lastValidMeasurement = nil
        if let p = active, owns(p), let temperatureField, temperatureField.isNotifying {
            p.setNotifyValue(false, for: temperatureField)
        }
        resetStreamRetry()
        defaults.removeObject(forKey: measuringKey + ".stream")
        defaults.removeObject(forKey: measuringKey)
        defaults.set(true, forKey: measuringKey + ".stopped")
        if let i = rows.firstIndex(where: { $0.isMeasuring }) { rows[i].isMeasuring = false }
        updateScan()
        syncMeasurementLink()
        onMeasurementChanged?(false)
    }

    private func recordSample(_ row: Row, startIfNeeded: Bool) {
        measurementLinkInterrupted = false
        if row.wineTemperature != nil { lastValidMeasurement = row }
        measurementLog.accept(device: row.id, name: row.title, at: row.received, uptime: row.sample.uptime,
            temperatures: row.sample.temperatures, targetMilli: row.sample.supportsBroadcastTarget ? nil : row.targetMilli, drink: row.sample.drink,
            requiresTarget: row.sample.supportsBroadcastTarget)
        let mean = row.wineTemperature.map { String(format: "%.2f", $0) } ?? "missing"
        log("measurement foreground=\(foreground) uptime=\(row.sample.uptime) wine=\(mean)")
        onMeasurementChanged?(startIfNeeded)
    }
    private func interruptMeasurement(_ id: UUID) {
        guard id == measuringID else { return }
        measurementLog.breakContinuity()
        measurementLog.resetObservedArrival(id)
        measurementLinkInterrupted = true
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].radioAvailable = false }
        onMeasurementChanged?(false)
    }

    private func rememberAlias(_ alias: String?, for id: UUID) {
        let key = id.uuidString
        if let i = rows.firstIndex(where: { $0.id == id }), rows[i].alias != alias { rows[i].alias = alias }
        guard aliases[key] != alias else { return }
        aliases[key] = alias
        defaults.set(aliases, forKey: aliasKey)
    }

    private func rememberTarget(_ target: Int32?, for id: UUID) {
        let key = id.uuidString
        if let i = rows.firstIndex(where: { $0.id == id }), rows[i].targetMilli != target {
            rows[i].targetMilli = target
        }
        let value = target.map(Int.init)
        guard targets[key] != value else { return }
        targets[key] = value
        defaults.set(targets, forKey: targetKey)
    }
    #if !PRODUCT1203_TEST
    private let logger = Logger(subsystem: "com.vinlumis.ios", category: "Product1203")
    #endif
    private func log(_ text: String) {
        #if !PRODUCT1203_TEST
        logger.notice("\(text, privacy: .public)")
        #endif
    }

    private func makeCentral() {
        central = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "vinlumis.1203.central"])
    }
    func setForeground(_ value: Bool) {
        if value && !foreground { measurementLog.maintainHistory() }
        foreground = value
        if value && central == nil {
            makeCentral()
        } else { updateScan(); syncMeasurementLink() }
    }
    private func updateScan() {
        guard let central, central.state == .poweredOn else { return }
        let shouldScan = foreground || measuringID != nil || guestCandidate != nil || !measurementLog.broadcastReminders.isEmpty
        if shouldScan && !central.isScanning {
            central.scanForPeripherals(withServices: [Self.serviceID],
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if !shouldScan && central.isScanning { central.stopScan() }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        if central.state == .poweredOn { scanIssue = nil; updateScan(); syncMeasurementLink(); return }
        scanIssue = central.state == .unauthorized ? "请在系统设置允许蓝牙访问" : "蓝牙暂不可用"
        measurementLog.breakContinuity()
        measurementLog.resetObservedArrivals()
        retiring = nil
        if session != nil { fail("蓝牙暂不可用，恢复后请重新连接") }
        else { clearLink() }
        resetStreamRetry()
        devices.removeAll()
        for i in rows.indices {
            rows[i].radioAvailable = false
            rows[i].setLamp(nil)
            rows[i].verifiedOnThisPhone = false
        }
        onMeasurementChanged?(false)
    }
    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, foreground || p.identifier == measuringID || p.identifier == guestCandidate ||
                measurementLog.broadcastReminders.contains(p.identifier) else { return }
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else {
            // A separate scan response may deliver the local name after the
            // payload. It cannot create a row or extend a reading's lifetime.
            if let localName, let index = rows.firstIndex(where: { $0.id == p.identifier && $0.isFresh(at: Date()) }),
               devices[p.identifier]?.peripheral === p {
                rememberPublicCode(DeviceAlias.publicCode(localName), for: rows[index].id)
            }
            return
        }
        guard let sample = Broadcast(data) else { return }
        // The target-bearing layouts share a sample counter. Only V3 also carries the lamp.
        if sample.supportsBroadcastTarget && !sample.carriesTarget { return }
        if sample.carriesTarget { measurementLog.migrateBroadcastReminder(for: p.identifier) }
        // A queued advertisement from before connection must never replace a
        // newer connected sample or refresh the clock after the CCC is live.
        if active === p && temperatureField?.isNotifying == true {
            if let localName { rememberPublicCode(DeviceAlias.publicCode(localName), for: p.identifier) }
            if sample.carriesTarget, let i = rows.firstIndex(where: { $0.id == p.identifier }),
               sample.uptime == rows[i].sample.uptime {
                if sample.usesZoneLamp, rows[i].sample.firmware == sample.firmware,
                   rows[i].lampOffUptime == sample.uptime, sample.lamp?.code != 203 { return }
                guard rows[i].sample.firmware == sample.firmware else { return }
                let changedTarget = rows[i].targetMilli != sample.broadcastTarget
                if changedTarget { rows[i].targetMilli = sample.broadcastTarget }
                let changedLamp = sample.carriesLamp && rows[i].sample.uptime == sample.uptime && rows[i].setLamp(sample.lamp)
                if (changedTarget || changedLamp) && measuringID == p.identifier { onMeasurementChanged?(false) }
            }
            return
        }
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        accept(sample, from: p, isNotification: false, localName: localName, connectable: connectable)
        syncMeasurementLink()
    }
    // Across suspension the firmware keeps sampling. Map advancing firmware
    // seconds onto a clock that includes iPhone sleep. A late callback cannot
    // push that sample's timestamp forward.
    private func mappedSampleTick(_ uptime: UInt32, after row: Row?, receivedAt now: TimeInterval) -> TimeInterval? {
        if let row {
            let delta = Int32(bitPattern: uptime &- row.sample.uptime)
            if delta >= 0 {
                let expected = row.sampleTick + Double(delta)
                if abs(now - expected) <= 15 {
                    clockCandidate = nil
                    return min(now, expected)
                }
            }
            // A backlog on an established link must never change its clock.
            // Across a disconnect the device may have rebooted, even if its
            // new uptime already exceeds the previous sample's counter.
            if clockConfirmedOnLink { return nil }
        }
        // After restoration with no advertisement, or a device reboot without
        // a new advertisement, require hardware and phone time to advance
        // together before establishing the new clock. A burst is not a clock.
        if clockCandidate?.uptime == uptime { return nil }
        defer { clockCandidate = (uptime, now) }
        guard let previous = clockCandidate else { return nil }
        let elapsed = now - previous.tick
        let advance = Int32(bitPattern: uptime &- previous.uptime)
        guard advance >= 2, elapsed >= 2, abs(elapsed - Double(advance)) <= 1.5 else { return nil }
        measurementLog.breakContinuity()
        return now
    }
    private func accept(_ sample: Broadcast, from p: CBPeripheral, isNotification: Bool,
                        localName: String? = nil, connectable: Bool? = nil) {
        let id = p.identifier
        let now = Date()
        let arrival = tick()
        let index = rows.firstIndex(where: { $0.id == id })
        let changedFirmware = index.map { rows[$0].sample.firmware != sample.firmware } ?? false
        let sameSample = index.map { rows[$0].sample.uptime == sample.uptime && !changedFirmware } ?? false
        let oldLamp = index.flatMap { rows[$0].lampReading }
        let oldTarget = index.flatMap { rows[$0].targetMilli }
        let previous = index.map { rows[$0] }
        let oldDate = previous?.received
        defer {
            // V3 can arrive after V2 with the same probe conversion. Repaint
            // the activity without recording or extending the temperature.
            if sameSample, id == measuringID, let row = rows.first(where: { $0.id == id }),
               oldLamp != row.lampReading || oldTarget != row.targetMilli { onMeasurementChanged?(false) }
            if id != measuringID, let row = rows.first(where: { $0.id == id }),
               row.publicCode != nil || row.isKnownOnThisPhone,
               oldDate != row.received || oldLamp != row.lampReading || oldTarget != row.targetMilli {
                onNearbyMeasurementChanged?()
                // Reuse the selected instrument's recovery proof only after a real
                // advancing conversion. Two advertising layouts can share one
                // conversion, and queued callbacks may arrive together after sleep.
                if !isNotification, !changedFirmware, let previous, row.sample.uptime == sample.uptime,
                   row.wineTemperature != nil, row.isFresh(at: now), measurementLog.broadcastReminders.contains(id) {
                    let advance = Int32(bitPattern: sample.uptime &- previous.sample.uptime)
                    let elapsed = arrival - previous.sampleTick
                    if (1...15).contains(advance), (1...15).contains(elapsed), abs(elapsed - Double(advance)) <= 3.6 {
                        onBluetoothTemperature?(row.received)
                    }
                }
            }
        }
        var sampleTick = arrival
        if isNotification {
            guard let time = mappedSampleTick(sample.uptime, after: index.map { rows[$0] }, receivedAt: arrival),
                  arrival - time <= 15 else {
                measurementLog.breakContinuity()
                return
            }
            sampleTick = time
            clockConfirmedOnLink = true
        } else if id == measuringID, changedFirmware {
            // An upgrade starts a new clock domain. The first genuine status
            // advertisement also establishes the capabilities of the new image.
            clockCandidate = nil; clockConfirmedOnLink = false
            measurementLog.breakContinuity()
        } else if let index, id == measuringID, sample.supportsTemperatureNotifications, !sample.supportsLamp {
            guard let time = mappedSampleTick(sample.uptime, after: rows[index], receivedAt: arrival) else { return }
            sampleTick = time
        } else if let index, sample.supportsLamp, !changedFirmware {
            guard let time = rows[index].radioTick(for: sample.uptime, arrival: arrival) else { return }
            sampleTick = time
        }
        if id == measuringID, !sample.supportsTemperatureNotifications,
           defaults.string(forKey: measuringKey + ".stream") == id.uuidString {
            defaults.removeObject(forKey: measuringKey + ".stream")
        }
        let sampledAt = now.addingTimeInterval(sampleTick - arrival)
        if let index, !changedFirmware, sample.usesZoneLamp, rows[index].lampOffUptime == sample.uptime,
           sample.lamp?.code != 203 { return }
        if index == nil && pending[id] == nil && rows.count + pending.count >= Self.nearbyCapacity {
            // Uncertain writes and recently seen devices keep bounded slots across radio power cycles.
            expireNearby(at: now)
            guard Set(rows.map(\.id)).union(pending.keys).count < Self.nearbyCapacity else { return }
        }
        devices[id] = (p, now)
        let publicCode = DeviceAlias.publicCode(localName)
        if localName != nil { rememberPublicCode(publicCode, for: id) }
        if !sample.hasBonds, targets[id.uuidString] != nil { rememberTarget(nil, for: id) }
        if !sample.hasBonds, aliases[id.uuidString] != nil { rememberAlias(nil, for: id) }
        var previousUptime: UInt32?
        if let index {
            if changedFirmware || sample.uptime < rows[index].sample.uptime { rows[index].lampOffUptime = nil }
            if changedFirmware || sample.uptime < rows[index].sample.uptime ||
                (!isNotification && sample.carriesTarget && sample.broadcastTarget != rows[index].targetMilli) ||
                (!sample.carriesLamp && rows[index].lampReading?.value.conflicts(with: sample) == true) {
                rows[index].setLamp(nil)
            }
            if sample.carriesTarget || !sample.hasBonds || changedFirmware || sample.uptime < rows[index].sample.uptime {
                rows[index].targetMilli = sample.broadcastTarget
            }
            if !rows[index].radioAvailable, !sameSample { rows[index].radioAvailable = true }
            if let connectable, rows[index].connectable != connectable { rows[index].connectable = connectable }
            previousUptime = rows[index].sample.uptime
            if rows[index].verifiedOnThisPhone && !sample.hasBonds {
                rows[index].verifiedOnThisPhone = false
            }
            guard rows[index].sample != sample else { return }
            // A repeated radio packet must not extend the sample lifetime.
            if rows[index].sample.uptime != sample.uptime || changedFirmware {
                rows[index].received = sampledAt
                rows[index].sampleTick = sampleTick
            }
            rows[index].sample = sample
        } else {
            let target = targets[id.uuidString].flatMap { Int32(exactly: $0) }
            rows.append(Row(id: id, sample: sample, received: sampledAt, sampleTick: sampleTick, alias: aliases[id.uuidString],
                            publicCode: publicCode ?? publicCodes[id.uuidString], connectable: connectable,
                            targetMilli: sample.carriesTarget ? sample.broadcastTarget : target, isMeasuring: measuringID == id,
                            isKnownOnThisPhone: knownProbeIDs.contains(id)))
        }
        if sample.carriesLamp, let i = rows.firstIndex(where: { $0.id == id }) { rows[i].setLamp(sample.lamp) }
        if !isNotification, sample.carriesTarget, (sample.drink <= 2 || sample.usesZoneLamp),
           measurementLog.broadcastReminders.contains(id),
           let row = rows.first(where: { $0.id == id && $0.isFresh(at: now) }) {
            measurementLog.receivedBroadcastForReminder(id: id, name: row.title, tick: arrival,
                uptime: sample.uptime, drink: sample.drink, target: sample.broadcastTarget,
                probesValid: row.wineTemperature != nil, interleavedLampFrame: sample.supportsLamp)
        }
        if guestVerified, id == guestCandidate, sample.hasBonds, let row = rows.first(where: { $0.id == id && $0.isFresh(at: now) }) {
            resumeGuestMeasurement(row)
            return
        }
        if previousUptime != sample.uptime || changedFirmware {
            let t = sample.temperatures.map { $0.map { String(format: "%.1f", Double($0)/10) } ?? "missing" }
            log("\(isNotification ? "notify" : "broadcast") P1=\(t[0]) P2=\(t[1]) AMB=\(t[2]) drink=\(sample.drink)")
            if id == measuringID, let row = rows.first(where: { $0.id == id }) {
                recordSample(row, startIfNeeded: previousUptime == nil && foreground)
                if row.wineTemperature != nil { onBluetoothTemperature?(row.received) }
                recoverMetadataIfNeeded(row)
            }
        }
    }
    func expireNearby(at now: Date) {
        let expired = rows.compactMap { row -> UUID? in
            let id = row.id
            guard id != session?.device, id != measuringID, pending[id] == nil,
                  now.timeIntervalSince(devices[id]?.lastSeen ?? row.received) > Self.nearbyRetention else { return nil }
            return id
        }
        guard !expired.isEmpty else { return }
        for id in expired { devices.removeValue(forKey: id) }
        let removed = Set(expired)
        rows.removeAll { removed.contains($0.id) }
    }
    // Firmware before 0.1.35 stops advertising while connected and cannot
    // notify. Leave its advertisement-based measurement path uninterrupted.
    private var streamDevice: UUID? {
        guard let id = measuringID else { return nil }
        if let row = rows.first(where: { $0.id == id }) {
            if row.sample.supportsBroadcastTarget && !row.verifiedOnThisPhone &&
                defaults.string(forKey: measuringKey + ".stream") != id.uuidString { return nil }
            let subscribed = active?.identifier == id && temperatureField?.isNotifying == true
            if row.connectable == false && !(active?.identifier == id && active?.state == .connected) &&
                defaults.string(forKey: measuringKey + ".stream") != id.uuidString { return nil }
            guard row.sample.supportsTemperatureNotifications, row.sample.hasBonds,
                  !row.sample.pairingOpen || row.verifiedOnThisPhone || subscribed else { return nil }
            return id
        }
        return defaults.string(forKey: measuringKey + ".stream") == id.uuidString ? id : nil
    }
    // A failed sheet retains its operation/readback state for manual retry.
    // It no longer owns the physical link needed by the measurement.
    private var settingsOwnLink: Bool { session != nil && phase != .failed }
    private func resetStreamRetry() {
        nextStreamAttempt = .distantPast
        retryStream?.cancel(); retryStream = nil
    }
    private func syncMeasurementLink() {
        guard let central, central.state == .poweredOn, !settingsOwnLink, retiring == nil else { return }
        let selected = streamDevice
        if let restored = restoredLink {
            restoredLink = nil
            if restored.identifier == selected {
                active = restored
                restored.delegate = self
                devices[restored.identifier] = (restored, Date())
                if restored.state == .connected { discoverStream(restored) }
                else if restored.state == .disconnected { central.connect(restored, options: nil) }
                return
            }
            central.cancelPeripheralConnection(restored)
        }
        if let active {
            if selected != active.identifier { clearLink() }
            return
        }
        guard let id = selected, Date() >= nextStreamAttempt,
              let p = devices[id]?.peripheral ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        active = p
        p.delegate = self
        if p.state == .connected { discoverStream(p) }
        else { central.connect(p, options: nil) }
    }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard central === self.central else { return }
        for p in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
            if p.identifier == streamDevice { restoredLink = p }
            else { central.cancelPeripheralConnection(p) }
        }
        syncMeasurementLink()
    }
    private func discoverStream(_ p: CBPeripheral) {
        streamDeadline?.cancel()
        let item = DispatchWorkItem { [weak self, weak p] in
            guard let self, let p, self.active === p, !self.settingsOwnLink else { return }
            self.deferStream(p)
        }
        streamDeadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: item)
        p.discoverServices([Self.serviceID])
    }
    private func deferStream(_ p: CBPeripheral) {
        guard active === p, !settingsOwnLink else { return }
        delayStreamRetry(15)
        clearLink()
    }
    private func delayStreamRetry(_ seconds: TimeInterval) {
        resetStreamRetry()
        nextStreamAttempt = Date().addingTimeInterval(seconds)
        let item = DispatchWorkItem { [weak self] in self?.syncMeasurementLink() }
        retryStream = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }
    func open(_ id: UUID) -> Session? {
        if let recovery = recoveryRead {
            recoveryRead = nil
            if recovery.device == id { return recovery }
            close(recovery)
        }
        guard session == nil, devices[id] != nil else { return nil }
        let target = Session(device: id)
        session = target
        connect(target)
        return target
    }
    func retry(_ target: Session) {
        guard session == target, phase == .failed else { return }
        connect(target)
    }
    private func connect(_ target: Session) {
        guard central?.state == .poweredOn, devices[target.device] != nil else {
            fail("设备不可用，请返回设备页等待新的广播"); return
        }
        message = nil
        phase = .connecting
        armDeadline(15)
        streamDeadline?.cancel(); streamDeadline = nil
        streamAccess = nil
        if let active, active.identifier != target.device { clearLink(); armDeadline(15) }
        if retiring == nil { startConnection() }
    }
    private func startConnection() {
        guard phase == .connecting, let target = session, let p = devices[target.device]?.peripheral else { return }
        if active === p {
            if p.state == .connected { discoverSettings(p) }
            return
        }
        active = p
        p.delegate = self
        central.connect(p, options: nil)
    }
    private func owns(_ p: CBPeripheral) -> Bool {
        settingsOwnLink && active === p && session?.device == p.identifier
    }
    func close(_ target: Session) {
        guard session == target else { return }
        recoveryRead = nil
        session = nil
        if phase == .failed || (active != nil && streamDevice == active?.identifier && temperatureField?.isNotifying == true) {
            clearSettingsFields()
        } else { clearLink() }
        message = nil
        phase = .idle
        syncMeasurementLink()
    }
    func resetAccount(to account: String?) {
        lastValidMeasurement = nil
        if let previous = targetAccount, previous != account, defaults.string(forKey: Self.guestSelection) != nil {
            let destinationKey = Self.guestSelection + ".destination"
            if defaults.string(forKey: destinationKey) == nil { defaults.set(previous, forKey: destinationKey) }
            if account == nil, defaults.string(forKey: destinationKey) == previous { defaults.removeObject(forKey: Self.guestSelection) }
        }
        guestCandidate = nil
        guestVerified = false
        nextMetadataAttempt = .distantPast
        // Invalidate link ownership before restoring the next account, even
        // when both accounts selected the same local peripheral identifier.
        session = nil; recoveryRead = nil; phase = .idle; message = nil
        restoredLink = nil
        clearLink()
        resetStreamRetry()
        rows.removeAll(); devices.removeAll(); pending.removeAll()
        targetAccount = account
        restoreAccountState()
        updateScan()
        syncMeasurementLink()
    }
    private func clearSettingsFields() {
        deadline?.cancel(); deadline = nil
        poll?.cancel(); poll = nil
        rangeField = nil; aliasField = nil; accessField = nil
        range = nil; alias = nil; authorizationRetries = 0
    }
    private func clearStreamFields() {
        streamDeadline?.cancel(); streamDeadline = nil
        temperatureField = nil; streamAccess = nil; lastNotificationUptime = nil
        sampleTargetField = nil; sampleTargetReadAt = nil
        sampleLampField = nil; sampleLampReadAt = nil
        clockCandidate = nil; clockConfirmedOnLink = false
    }
    private func clearLink() {
        clearSettingsFields()
        clearStreamFields()
        if let p = active {
            interruptMeasurement(p.identifier)
            active = nil
            p.delegate = nil
            if central.state == .poweredOn {
                retiring = p
                central.cancelPeripheralConnection(p)
            }
        }
    }
    private func fail(_ reason: String) {
        if let recovery = recoveryRead { close(recovery); return }
        clearLink()
        message = reason
        phase = .failed
        syncMeasurementLink()
    }
    private func armDeadline(_ seconds: TimeInterval) {
        deadline?.cancel()
        guard let target = session else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.session == target else { return }
            if self.phase == .readingAlias {
                self.message = "名称未能读回，可继续设置目标温度"
                self.ready()
                return
            }
            self.fail(self.pending[target.device] == nil ? "连接超时，请重试" : "保存结果待核对，请重新连接读取设备设置")
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard central === self.central, active === p else { central.cancelPeripheralConnection(p); return }
        if owns(p), phase == .connecting { discoverSettings(p) }
        else if !settingsOwnLink, streamDevice == p.identifier { discoverStream(p) }
        else { clearLink() }
    }
    private func discoverSettings(_ p: CBPeripheral) {
        phase = .discovering
        p.discoverServices([Self.serviceID])
        armDeadline(12)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { ended(p, failed: true) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { ended(p, failed: false) }
    private func ended(_ p: CBPeripheral, failed: Bool) {
        if retiring === p {
            retiring = nil
            startConnection()
            syncMeasurementLink()
        } else if active === p {
            let settingsInterrupted = owns(p)
            if streamDevice == p.identifier && (failed || lastNotificationUptime == nil) {
                // Failure before a first sample can recur during encryption.
                // Rate-limit even if CoreBluetooth reported a short connection.
                delayStreamRetry(5)
            }
            clearStreamFields()
            active = nil
            p.delegate = nil
            interruptMeasurement(p.identifier)
            if settingsInterrupted {
                fail(pending[p.identifier] == nil ? "连接已断开，可重新连接" : "保存结果待核对，请重新连接读取设备设置")
                return
            }
            syncMeasurementLink()
        }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if active === p, !settingsOwnLink, streamDevice == p.identifier {
            guard error == nil, let service = p.services?.first(where: { $0.uuid == Self.serviceID }) else { deferStream(p); return }
            p.discoverCharacteristics([Self.accessID, Self.temperatureID, Self.sampleTargetID, Self.sampleLampID], for: service)
            return
        }
        guard owns(p), phase == .discovering else { return }
        guard error == nil, let service = p.services?.first(where: { $0.uuid == Self.serviceID })
        else { fail("未找到 1203 设置服务"); return }
        p.discoverCharacteristics([Self.accessID, Self.rangeID, Self.aliasID, Self.temperatureID, Self.sampleTargetID, Self.sampleLampID], for: service)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard active === p, service.uuid == Self.serviceID else { return }
        let fields = service.characteristics ?? []
        sampleTargetField = fields.first { $0.uuid == Self.sampleTargetID && $0.properties.contains(.read) }
        sampleLampField = fields.first { $0.uuid == Self.sampleLampID && $0.properties.contains(.read) }
        if !settingsOwnLink, streamDevice == p.identifier {
            guard error == nil, let field = fields.first(where: { $0.uuid == Self.temperatureID && $0.properties.contains(.notify) }),
                  let access = fields.first(where: { $0.uuid == Self.accessID && $0.properties.contains(.read) }) else { deferStream(p); return }
            temperatureField = field
            if field.isNotifying { streamReady(p); return }
            streamAccess = access
            p.readValue(for: access)
            return
        }
        guard owns(p), phase == .discovering else { return }
        guard error == nil,
              let access = fields.first(where: { $0.uuid == Self.accessID && $0.properties.contains(.read) }),
              let range = fields.first(where: { $0.uuid == Self.rangeID && $0.properties.contains([.read, .write]) })
        else { fail("此设备缺少安全设置特征，设置需要 1203 固件 0.1.33 或更新版本"); return }
        accessField = access; rangeField = range
        aliasField = fields.first { $0.uuid == Self.aliasID && $0.properties.contains([.read, .write]) }
        temperatureField = fields.first { $0.uuid == Self.temperatureID && $0.properties.contains(.notify) }
        phase = .waitingForButton
        armDeadline(65)
        p.readValue(for: access)
    }
    private func streamReady(_ p: CBPeripheral) {
        streamDeadline?.cancel(); streamDeadline = nil
        streamAccess = nil
        defaults.set(p.identifier.uuidString, forKey: measuringKey + ".stream")
        log("temperature notifications enabled")
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard active === p, streamDevice == p.identifier, c === temperatureField else { return }
        if error == nil, c.isNotifying { streamReady(p) }
        else { deferStream(p) }
    }
    private func readLater(_ c: CBCharacteristic, on p: CBPeripheral) {
        let expectedPhase = phase
        let target = session
        poll?.cancel()
        let item = DispatchWorkItem { [weak self, weak p] in
            guard let self, let p, self.owns(p), self.phase == expectedPhase, self.session == target else { return }
            p.readValue(for: c)
        }
        poll = item
        DispatchQueue.main.asyncAfter(deadline: .now()+1, execute: item)
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard active === p else { return }
        if c === sampleLampField {
            guard sampleLampReadAt != nil else { return }
            sampleLampReadAt = nil
            guard error == nil, measuringID == p.identifier,
                  let i = rows.firstIndex(where: { $0.id == p.identifier }),
                  let value = Broadcast.lampSnapshot(c.value, palette: rows[i].sample.lampPalette),
                  rows[i].sample.supportsLamp, value.uptime == rows[i].sample.uptime,
                  value.uptime == lastNotificationUptime, tick() - rows[i].sampleTick <= 15 else { return }
            if rows[i].setLamp(value.lamp) { onMeasurementChanged?(false) }
            return
        }
        if c === sampleTargetField {
            guard sampleTargetReadAt != nil else { return }
            sampleTargetReadAt = nil
            guard measuringID == p.identifier, let i = rows.firstIndex(where: { $0.id == p.identifier }),
                  rows[i].lampOffUptime != rows[i].sample.uptime,
                  rows[i].sample.uptime == lastNotificationUptime, tick() - rows[i].sampleTick <= 15 else { return }
            guard error == nil, let snapshot = Broadcast.targetSnapshot(in: c.value, uptime: rows[i].sample.uptime) else { return }
            let value = snapshot.value
            if rows[i].targetMilli != value {
                rows[i].targetMilli = value
                onMeasurementChanged?(false)
            }
            let row = rows[i]
            measurementLog.migrateBroadcastReminder(for: row.id)
            measurementLog.receivedBroadcastForReminder(id: row.id, name: row.title, tick: row.sampleTick,
                uptime: row.sample.uptime, drink: row.sample.drink, target: value, probesValid: row.wineTemperature != nil)
            return
        }
        if c === temperatureField {
            guard measuringID == p.identifier, c.isNotifying, error == nil, let data = c.value,
                  let frame = Broadcast(notification: data, lastReset: rows.first(where: { $0.id == p.identifier })?.sample.reset ?? 0),
                  frame.hasBonds else { return }
            // Duplicate and reordered packets on this connection cannot
            // extend freshness. A reboot creates a new BLE connection.
            if let last = lastNotificationUptime, Int32(bitPattern: frame.uptime &- last) <= 0 { return }
            lastNotificationUptime = frame.uptime
            accept(frame, from: p, isNotification: true)
            if frame.supportsBroadcastTarget, let field = sampleTargetField,
               sampleTargetReadAt.map({ tick() - $0 >= 15 }) ?? true {
                sampleTargetReadAt = tick()
                p.readValue(for: field)
            }
            if frame.supportsLamp, let field = sampleLampField,
               sampleLampReadAt.map({ tick() - $0 >= 15 }) ?? true {
                sampleLampReadAt = tick()
                p.readValue(for: field)
            }
            return
        }
        if c === streamAccess, !settingsOwnLink {
            streamAccess = nil
            guard streamDevice == p.identifier, error == nil, c.value == Data([1]),
                  let temperatureField else { deferStream(p); return }
            p.setNotifyValue(true, for: temperatureField)
            return
        }
        guard owns(p) else { return }
        if c === accessField && phase == .waitingForButton {
            guard error == nil, let data = c.value, data.count == 1, let flag = data.first, flag <= 1,
                  let rangeField else { fail("无法验证配对窗口"); return }
            if flag == 0 {
                if let recovery = recoveryRead { close(recovery); return }
                rememberTarget(nil, for: p.identifier)
                rememberAlias(nil, for: p.identifier)
                if let i = rows.firstIndex(where: { $0.id == p.identifier && $0.verifiedOnThisPhone }) {
                    rows[i].verifiedOnThisPhone = false
                }
                readLater(c, on: p)
                return
            }
            phase = .authenticating
            armDeadline(65)
            p.readValue(for: rangeField)
            return
        }
        let verifying = phase == .verifying && pending[p.identifier]?.field == c.uuid
        if c === rangeField && (phase == .authenticating || verifying) {
            // Firmware may finish committing the new bond just after encryption.
            if phase == .authenticating, let err = error as NSError?, err.domain == CBATTErrorDomain,
               err.code == CBATTError.insufficientAuthorization.rawValue, authorizationRetries < 3 {
                authorizationRetries += 1
                readLater(c, on: p); return
            }
            guard error == nil, let data = c.value, let value = TemperatureRange(data: data) else {
                rememberTarget(nil, for: p.identifier)
                rememberAlias(nil, for: p.identifier)
                if let i = rows.firstIndex(where: { $0.id == p.identifier }) { rows[i].verifiedOnThisPhone = false }
                fail(verifying ? "温区未能读回，请重新连接核对" : "未能验证此手机的绑定，请重新连接并完成系统配对"); return
            }
            range = value
            rememberProbe(p.identifier)
            rememberTarget(value.storedTarget, for: p.identifier)
            if measuringID == p.identifier { onMeasurementChanged?(false) }
            if let i = rows.firstIndex(where: { $0.id == p.identifier }) { rows[i].verifiedOnThisPhone = true }
            if measuringID == nil { startMeasuring(p.identifier) }
            else if streamDevice == p.identifier, let temperatureField, !temperatureField.isNotifying {
                p.setNotifyValue(true, for: temperatureField)
            }
            log("range read lower_mC=\(value.lower) upper_mC=\(value.upper)")
            reconcile(c, actual: data, id: p.identifier)
            if !verifying, let aliasField {
                phase = .readingAlias; armDeadline(12); p.readValue(for: aliasField)
            } else { ready() }
        } else if c === aliasField && (phase == .readingAlias || verifying) {
            if error == nil, let data = c.value, let actual = DeviceAlias.decode(data) {
                alias = actual
                rememberAlias(actual, for: p.identifier)
                if verifying { rememberPublicCode(DeviceAlias.publicCode(actual), for: p.identifier) }
                if measuringID == p.identifier { defaults.removeObject(forKey: measuringKey + ".metadata") }
                if measuringID == p.identifier { onMeasurementChanged?(false) }
                reconcile(c, actual: data, id: p.identifier)
            } else if verifying {
                fail("名称未能读回，请重新连接核对"); return
            }
            ready()
        }
    }
    private func ready() {
        if let recovery = recoveryRead { close(recovery); return }
        let initialRead = phase == .authenticating || phase == .readingAlias
        deadline?.cancel(); deadline = nil
        phase = .ready
        if initialRead, range?.isSet == false, let session, pending[session.device] == nil {
            saveRange(.defaultRange, in: session)
        }
    }
    private func reconcile(_ c: CBCharacteristic, actual: Data, id: UUID) {
        guard let sent = pending[id], sent.field == c.uuid else { return }
        let matches = sent.data == actual
        message = matches ? "设备已读回，设置已生效" : "设备读回值与上次保存不同，请核对"
        log("write readback field=\(c === rangeField ? "range" : "alias") matched=\(matches)")
        pending[id] = nil
    }
    func saveRange(_ value: TemperatureRange, in target: Session) {
        guard value.isSet, let field = rangeField else { return }
        write(value.data, field: field, in: target)
    }
    func saveAlias(_ input: String, in target: Session) {
        guard alias != nil, let value = DeviceAlias.normalized(input), let field = aliasField else { return }
        write(Data(value.utf8), field: field, in: target)
    }
    private func write(_ data: Data, field: CBCharacteristic, in target: Session) {
        guard target == session, phase == .ready, range != nil, let p = active, owns(p) else { return }
        pending[p.identifier] = Pending(field: field.uuid, data: data)
        message = nil; phase = .writing
        p.writeValue(data, for: field, type: .withResponse)
        armDeadline(15)
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard owns(p), phase == .writing, pending[p.identifier]?.field == c.uuid,
              c === rangeField || c === aliasField else { return }
        if let error = error as NSError?, error.domain == CBATTErrorDomain {
            pending[p.identifier] = nil
            fail("设备拒绝了设置，请重新连接核对"); return
        }
        phase = .verifying; armDeadline(12)
        p.readValue(for: c)
    }
}

// SwiftUI clears 'presented' before onDismiss. Keep the original owner until
// dismissal completes so a stale callback cannot release another BLE session.
struct Product1203Presentation {
    var presented: Product1203Client.Session?
    private(set) var owner: Product1203Client.Session?
    mutating func open(_ id: UUID, client: Product1203Client) {
        guard owner == nil, let target = client.open(id) else { return }
        owner = target
        presented = target
    }
    mutating func dismissed(_ target: Product1203Client.Session?, client: Product1203Client) {
        guard let target, owner == target else { return }
        client.close(target)
        owner = nil
        presented = nil
    }
}

import Foundation

final class Product1203MeasurementLog {
    private(set) var devices: [UUID] = []
    private(set) var breaks = 0
    var broadcastReminders = Set<UUID>()
    var receivedTargets: [Int32?] = []
    func migrateBroadcastReminder(for id: UUID) {}
    func receivedBroadcastForReminder(id: UUID, name: String, tick: TimeInterval, uptime: UInt32,
                                     drink: UInt8, target: Int32?, probesValid: Bool, interleavedLampFrame: Bool = false) { receivedTargets.append(target) }
    func requestReminders(for id: UUID, broadcast: Bool, completion: @escaping () -> Void) {
        if broadcast { broadcastReminders.insert(id) }; completion()
    }
    func setReminders(_ enabled: Bool, for id: UUID) { if !enabled { broadcastReminders.remove(id) } }
    func resetObservedArrivals() {}
    func resetObservedArrival(_ id: UUID) {}
    func switchAccount(_ id: String?) { devices.removeAll() }
    func breakContinuity() { breaks += 1 }
    func maintainHistory() {}
    func accept(device: UUID, name: String, at: Date, uptime: UInt32, temperatures: [Int16?],
                targetMilli: Int32?, drink: UInt8, requiresTarget: Bool = false) { devices.append(device) }
}

// A scripted peripheral exercises the production delegate methods without a radio.
protocol CBCentralManagerDelegate: AnyObject {}
protocol CBPeripheralDelegate: AnyObject {}
struct CBUUID: Hashable { let string: String }
let CBAdvertisementDataManufacturerDataKey = "manufacturer"
let CBAdvertisementDataLocalNameKey = "localName"
let CBAdvertisementDataIsConnectable = "connectable"
let CBCentralManagerScanOptionAllowDuplicatesKey = "duplicates"
let CBCentralManagerOptionRestoreIdentifierKey = "restore"
let CBCentralManagerRestoredStatePeripheralsKey = "peripherals"
let CBATTErrorDomain = "CBATTErrorDomain"
enum CBATTError: Int { case insufficientAuthorization = 8 }
enum TestManagerState { case poweredOn, poweredOff, unauthorized }
enum TestPeripheralState { case connected, connecting, disconnected }
struct TestProperties: OptionSet {
    let rawValue: Int
    static let read = Self(rawValue: 1)
    static let write = Self(rawValue: 2)
    static let notify = Self(rawValue: 4)
}
final class CBService {
    let uuid = Product1203Client.serviceID
    var characteristics: [CBCharacteristic]?
    init(_ fields: [CBCharacteristic]) { characteristics = fields }
}
final class CBCharacteristic {
    let uuid: CBUUID
    let properties: TestProperties
    var value: Data?
    var isNotifying = false
    init(_ id: CBUUID, _ properties: TestProperties) { self.uuid = id; self.properties = properties }
}
enum TestWrite { case withResponse }
final class CBPeripheral {
    let identifier = UUID()
    weak var delegate: CBPeripheralDelegate?
    var services: [CBService]?
    var state = TestPeripheralState.disconnected
    var lastRead: CBCharacteristic?
    var lastWrite: Data?
    var writeCount = 0
    var notificationRequests: [Bool] = []
    func setNotifyValue(_ enabled: Bool, for characteristic: CBCharacteristic) { notificationRequests.append(enabled) }
    func discoverServices(_ ids: [CBUUID]) { precondition(ids == [Product1203Client.serviceID]) }
    func discoverCharacteristics(_ ids: [CBUUID], for service: CBService) {}
    func readValue(for characteristic: CBCharacteristic) { lastRead = characteristic }
    func writeValue(_ data: Data, for field: CBCharacteristic, type: TestWrite) { lastWrite = data; writeCount += 1 }
}
final class CBCentralManager {
    static var latest: CBCentralManager!
    var state = TestManagerState.poweredOn
    var isScanning = false
    var connections: [UUID] = []
    var cancellations: [UUID] = []
    init(delegate: CBCentralManagerDelegate, queue: DispatchQueue, options: [String: Any]) { Self.latest = self }
    func retrievePeripherals(withIdentifiers ids: [UUID]) -> [CBPeripheral] { [] }
    func scanForPeripherals(withServices ids: [CBUUID], options: [String: Any]) {
        precondition(ids == [Product1203Client.serviceID])
        isScanning = true
    }
    func stopScan() { isScanning = false }
    func connect(_ p: CBPeripheral, options: [String: Any]?) { connections.append(p.identifier); p.state = .connecting }
    func cancelPeripheralConnection(_ p: CBPeripheral) { cancellations.append(p.identifier) }
}

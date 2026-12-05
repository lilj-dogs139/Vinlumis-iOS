import Foundation

struct RegisteredDevice: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    var identity: DeviceIdentity? = nil
    var instanceID: String? = nil
}
struct DeviceRoster: Codable {
    static let capacity = 4
    private(set) var devices: [RegisteredDevice] = []
    mutating func add(_ device: RegisteredDevice) -> Bool {
        guard devices.count < Self.capacity, !devices.contains(where: { $0.id == device.id }) else { return false }
        devices.append(device); return true
    }
    mutating func remove(_ id: UUID) { devices.removeAll { $0.id == id } }
    mutating func updateInstance(_ instanceID: String, for hardwareID: String) -> Bool {
        guard let index = devices.firstIndex(where: { $0.identity.map { "i53_" + $0.hardwareID.lowercased() } == hardwareID }),
              devices[index].instanceID != instanceID else { return false }
        devices[index].instanceID = instanceID
        return true
    }
    mutating func updateIdentity(_ identity: DeviceIdentity, for id: UUID) -> Bool {
        guard identity.valid, let index = devices.firstIndex(where: { $0.id == id }),
              devices[index].identity?.hardwareID == nil || devices[index].identity?.hardwareID == identity.hardwareID,
              devices[index].identity != identity else { return false }
        devices[index].identity = identity
        return true
    }
    static func validated(_ data: Data) throws -> DeviceRoster {
        let decoded = try JSONDecoder().decode(DeviceRoster.self, from: data)
        guard decoded.devices.count <= capacity, Set(decoded.devices.map(\.id)).count == decoded.devices.count,
              decoded.devices.allSatisfy({ $0.identity?.valid != false }) else { throw WireError.invalidPacket }
        return decoded
    }
}

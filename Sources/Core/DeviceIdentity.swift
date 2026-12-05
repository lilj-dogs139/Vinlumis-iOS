import Foundation

struct DeviceIdentity: Codable, Equatable {
    let number: UInt8
    let hardwareID: String
    var valid: Bool { number <= 99 && hardwareID.range(of: "^[0-9A-F]{12}$", options: .regularExpression) != nil && hardwareID != "000000000000" }
    var code: String { number > 0 ? String(format: "%02d", number) : String(hardwareID.suffix(4)) }
    var name: String { number > 0 ? "驭酒仪 " + code : "驭酒仪 · " + code }
    static func advertisedNumber(_ name: String) -> UInt8? {
        guard name.range(of: "^V[0-9]{2}[0-9A-F]{8}$", options: .regularExpression) != nil,
              let n = UInt8(name.dropFirst().prefix(2)), n > 0 && n <= 99 else { return nil }
        return n
    }
    static func validAdvertisement(_ name: String) -> Bool {
        advertisedNumber(name) != nil || name.range(of: "^I53[0-9A-F]{8}$", options: .regularExpression) != nil
    }
    static func fallbackName(_ name: String) -> String {
        if let n = advertisedNumber(name) { return String(format: "驭酒仪 %02d", n) }
        if validAdvertisement(name) { return "驭酒仪 · " + name.suffix(4) }
        return "驭酒仪 · 待识别"
    }
    static func fallbackCode(_ name: String) -> String {
        if let n = advertisedNumber(name) { return String(format: "%02d", n) }
        return validAdvertisement(name) ? String(name.suffix(4)) : "—"
    }
}

struct DeviceIdentityPacket {
    let identity: DeviceIdentity
    let requestID: UInt32
    let remainingMS: UInt16
    let applied: Bool
    init(_ data: Data) throws {
        let b = Array(data)
        guard b.count == 16, b[0] == 1, b[14] <= 1, b[15] == 0 else { throw WireError.invalidPacket }
        identity = DeviceIdentity(number: b[1], hardwareID: b[2..<8].map { String(format: "%02X", $0) }.joined())
        requestID = UInt32(b[8]) | UInt32(b[9]) << 8 | UInt32(b[10]) << 16 | UInt32(b[11]) << 24
        remainingMS = UInt16(b[12]) | UInt16(b[13]) << 8
        applied = b[14] == 1
        guard identity.valid, remainingMS <= 5000, requestID != 0 || (!applied && remainingMS == 0) else { throw WireError.invalidPacket }
    }
}

struct IdentifyRequest {
    let id: UInt32
    let hardwareID: String
    var command: Data { Data([1, UInt8(truncatingIfNeeded: id), UInt8(truncatingIfNeeded: id >> 8), UInt8(truncatingIfNeeded: id >> 16), UInt8(truncatingIfNeeded: id >> 24)]) }
    func confirmed(by packet: DeviceIdentityPacket) -> Bool {
        id != 0 && packet.identity.hardwareID == hardwareID && packet.requestID == id && packet.applied && packet.remainingMS > 0
    }
}

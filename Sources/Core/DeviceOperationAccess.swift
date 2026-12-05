import Foundation

struct DeviceOperationChallenge {
    let hardwareID: String
    let nonce: Data
    init?(_ packet: Data) {
        let p = Array(packet)
        guard p.count == 23, p[0] == 1, p[7..<23].contains(where: { $0 != 0 }) else { return nil }
        hardwareID = "i53_" + p[1..<7].map { String(format: "%02x", $0) }.joined()
        nonce = Data(p[7..<23])
    }
    var nonceHex: String { nonce.map { String(format: "%02x", $0) }.joined() }
    func validateGrant(_ hex: String, instanceID: String) -> Data? {
        guard hex.count == 456, let instance = UUID(uuidString: instanceID) else { return nil }
        var p = [UInt8](); p.reserveCapacity(228)
        var index = hex.startIndex
        while index != hex.endIndex {
            let end = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<end], radix: 16) else { return nil }
            p.append(byte); index = end
        }
        let ttl = (0..<4).reduce(UInt32(0)) { $0 | UInt32(p[31+$1]) << (8*$1) }
        var uuid = instance.uuid
        let bytes = withUnsafeBytes(of: &uuid) { Array($0) }
        guard p[0] == 1, "i53_" + p[1..<7].map({ String(format: "%02x", $0) }).joined() == hardwareID,
              Data(p[7..<23]) == nonce, Array(p[51..<67]) == bytes,
              ttl > 0, ttl <= 86_400, p[67] <= 8 else { return nil }
        return Data(p)
    }
    static func resume(instanceID: String) -> Data? {
        guard let instance = UUID(uuidString: instanceID) else { return nil }
        var uuid = instance.uuid
        return Data([2]) + withUnsafeBytes(of: &uuid) { Data($0) }
    }
}

struct DeviceOperationState: Equatable {
    let member: Bool
    let canOperate: Bool
    let locked: Bool
    let revision: UInt32
    let expiresAtUptime: TimeInterval
    init?(_ packet: Data, uptime: TimeInterval) {
        let p = Array(packet)
        guard p.count == 14, p[0] == 1, p[1] & ~7 == 0 else { return nil }
        func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(p[at+$1]) << (8*$1) } }
        guard u32(6) <= 86_400, u32(10) == 86_400,
              p[1] & 2 == 0 || p[1] & 1 != 0 else { return nil }
        member = p[1] & 1 != 0; canOperate = p[1] & 2 != 0; locked = p[1] & 4 != 0
        revision = u32(2); expiresAtUptime = uptime + TimeInterval(u32(6))
    }
    func remaining(at uptime: TimeInterval) -> TimeInterval { member ? max(0, expiresAtUptime-uptime) : 0 }
    func lockCommand(_ enabled: Bool) -> Data {
        Data([1, enabled ? 1 : 0] + (0..<4).map { UInt8(truncatingIfNeeded: revision >> (8*$0)) })
    }
}

enum DeviceOperationError: LocalizedError {
    case unavailable, expired, locked, changed
    var errorDescription: String? {
        switch self {
        case .unavailable: return "请靠近设备后重试"
        case .expired: return "请联网更新操作权限"
        case .locked: return "其他使用者已锁定操作，仍可观察"
        case .changed: return "设备状态已变化，请重试"
        }
    }
}

import Foundation

enum RegistrationError: LocalizedError {
    case invalid, unavailable, disconnected, changedAccount
    var errorDescription: String? {
        switch self {
        case .invalid: return "设备验证内容不匹配，请重新登记。"
        case .unavailable: return "请连接设备；旧版固件需升级后才能在手机登记。"
        case .disconnected: return "设备连接中断或验证超时，请重试。"
        case .changedAccount: return "登录账号已变化，请重新登记。"
        }
    }
}
struct DeviceRegistrationChallenge: Decodable {
    let challengeID: String
    let nonce: String
    let expiresAt: Double
    func command(now: Date = Date()) throws -> Data {
        guard challengeID == "reg_" + nonce, nonce.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              expiresAt > now.timeIntervalSince1970 else { throw RegistrationError.invalid }
        let bytes = stride(from: 0, to: nonce.count, by: 2).map { offset -> UInt8 in
            let start = nonce.index(nonce.startIndex, offsetBy: offset)
            return UInt8(nonce[start..<nonce.index(start, offsetBy: 2)], radix: 16)!
        }
        return Data([1] + bytes)
    }
}
struct DeviceRegistrationProof: Encodable {
    let deviceID: String
    let challengeID: String
    let number: Int
    let signature: String
    init(_ data: Data, challenge: DeviceRegistrationChallenge, identity: DeviceIdentity) throws {
        let expected = try challenge.command()
        let bytes = Array(data)
        guard bytes.count == 56, Data(bytes.prefix(17)) == expected, identity.valid,
              bytes[17] > 0, bytes[17] == identity.number,
              bytes[18..<24].map({String(format:"%02X", $0)}).joined() == identity.hardwareID else { throw RegistrationError.invalid }
        deviceID = "i53_" + identity.hardwareID.lowercased()
        challengeID = challenge.challengeID; number = Int(identity.number)
        signature = bytes[24..<56].map { String(format:"%02x", $0) }.joined()
    }
}
struct CloudDeviceRegistration: Decodable, Identifiable {
    let deviceID: String
    let number: String
    let active: Bool
    let registered: Bool
    let inStatistics: Bool
    let revision: Int
    let instanceID: String?
    let personalName: String?
    let joinedAt: Double?
    var id: String { deviceID }
}

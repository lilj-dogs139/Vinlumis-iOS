import Foundation

func status(valid: Bool, unix: UInt64, error: Int16 = 0) -> Data {
    var bytes = [UInt8](repeating: 0, count: 40)
    bytes[0] = 1; bytes[1] = valid ? 1 : 0
    for index in 0..<8 { bytes[4 + index] = UInt8(truncatingIfNeeded: unix >> UInt64(index * 8)) }
    let code = UInt16(bitPattern: error)
    bytes[38] = UInt8(truncatingIfNeeded: code); bytes[39] = UInt8(truncatingIfNeeded: code >> 8)
    return Data(bytes)
}

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message); checks += 1
}
let now = Date(timeIntervalSince1970: 1_800_000_000)
let current = DeviceTimeStatus(status(valid: true, unix: 1_800_000_000_000))!
check(!current.needsAuthenticatedPhoneSync(at: now), "current clock stays unchanged")
check(DeviceTimeStatus(status(valid: false, unix: 0))!.needsAuthenticatedPhoneSync(at: now), "missing anchor syncs")
check(DeviceTimeStatus(status(valid: true, unix: 1_799_999_960_000))!.needsAuthenticatedPhoneSync(at: now), "large drift syncs")
check(DeviceTimeStatus(status(valid: true, unix: 1_800_000_000_000, error: -5))!.needsAuthenticatedPhoneSync(at: now), "failed durable anchor retries")
check(DeviceTimeStatus(status(valid: false, unix: 1)) == nil, "invalid clock cannot claim a timestamp")
check(DeviceTimeStatus(Data(repeating: 0, count: 39)) == nil, "short status rejected")
let request = [UInt8](DeviceTimeStatus.request(at: now, timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)!)
check(request.count == 16 && request[0] == 1 && request[2] == 1, "versioned authenticated request")
check(request[12] == 0xe0 && request[13] == 0x01, "timezone minutes encoded")
print("Device time sync: \(checks) checks PASS")

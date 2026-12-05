import Foundation
import CryptoKit

/// Explicit arrival reminder. Independent of cloud state and aroma recognition.
struct TemperatureArrival: Codable {
    private var previous: Double?
    private var previousAt: Date?
    private var delivered = false
    private var acknowledgedThrough: Date?
    var hasDelivered: Bool { delivered }
    mutating func acknowledge() { delivered = true }
    mutating func acknowledge(at date: Date) {
        if acknowledgedThrough.map({ date > $0 }) ?? true { acknowledgedThrough = date }
        if previousAt.map({ date >= $0 }) ?? true { delivered = true }
    }
    mutating func breakContinuity() { previous = nil; previousAt = nil }
    static func validTarget(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (9...16).contains(value) else { return nil }
        return value
    }
    mutating func observe(_ value: Double, target: Double, at date: Date, continuous: Bool) -> Bool {
        guard Self.validTarget(target) != nil, value.isFinite else { return false }
        if let previousAt, date <= previousAt { return false }
        let joined = continuous && previousAt.map { date.timeIntervalSince($0) <= 90 } == true
        if !joined { previous = nil }
        let crossed = previous.map { $0 > target && value <= target } == true
        previous = value; previousAt = date
        if value > target { delivered = false }
        guard crossed, acknowledgedThrough.map({ date > $0 }) ?? true else { return false }
        delivered = true
        acknowledgedThrough = date
        return true
    }
}

/// Shared with Hermes: UUIDv5(configuration UUID, "arrival:<Unix milliseconds>").
/// The configuration scopes a device/recipient; each observed downward crossing
/// has an independent transport id, including after a process restart.
enum ArrivalEventIdentity {
    static let policy = "descending_repeat_v1"
    static func make(configurationID: String, at date: Date) -> String? {
        guard var namespace = UUID(uuidString: configurationID)?.uuid,
              date.timeIntervalSince1970.isFinite,
              (0...253402300799).contains(date.timeIntervalSince1970) else { return nil }
        var data = withUnsafeBytes(of: &namespace) { Data($0) }
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
        data.append(Data("arrival:\(milliseconds)".utf8))
        var bytes = Array(Insecure.SHA1.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let groups = [8, 4, 4, 4, 12]
        var offset = hex.startIndex
        return groups.map { count in
            let end = hex.index(offset, offsetBy: count)
            defer { offset = end }
            return String(hex[offset..<end])
        }.joined(separator: "-")
    }
}

import Foundation

struct DeviceTimeStatus: Equatable {
    let valid: Bool
    let currentUnixMilliseconds: UInt64
    let lastFlashError: Int16

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count == 40, bytes[0] == 1 else { return nil }
        valid = bytes[1] & 1 != 0
        currentUnixMilliseconds = Self.u64(bytes, 4)
        lastFlashError = Int16(bitPattern: UInt16(bytes[38]) | UInt16(bytes[39]) << 8)
        if valid {
            guard currentUnixMilliseconds >= 1_577_836_800_000 else { return nil }
        } else if currentUnixMilliseconds != 0 {
            return nil
        }
    }

    func needsAuthenticatedPhoneSync(at now: Date) -> Bool {
        let milliseconds = now.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite, milliseconds >= 1_577_836_800_000 else { return false }
        if !valid || lastFlashError != 0 { return true }
        return abs(Double(currentUnixMilliseconds) - milliseconds) >= 30_000
    }

    static func request(at now: Date, timeZone: TimeZone = .current) -> Data? {
        let milliseconds = now.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite, milliseconds >= 1_577_836_800_000,
              milliseconds <= Double(Int64.max) else { return nil }
        let unix = UInt64(milliseconds.rounded())
        let offset = timeZone.secondsFromGMT(for: now) / 60
        guard (-720...840).contains(offset) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = 1
        bytes[2] = 1 // authenticated app auto-sync
        for index in 0..<8 { bytes[4 + index] = UInt8(truncatingIfNeeded: unix >> UInt64(index * 8)) }
        let signedOffset = UInt16(bitPattern: Int16(offset))
        bytes[12] = UInt8(truncatingIfNeeded: signedOffset)
        bytes[13] = UInt8(truncatingIfNeeded: signedOffset >> 8)
        return Data(bytes)
    }

    private static func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        (0..<8).reduce(0) { $0 | UInt64(bytes[offset + $1]) << UInt64($1 * 8) }
    }
}

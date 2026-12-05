import Foundation

/// One self-identifying manufacturer-data frame. Frames from different samples
/// are never combined; repeated advertising of one sequence is not a new sample.
struct BroadcastFrame: Equatable {
    enum Kind: UInt8 { case probes = 1, ambientGas = 2, state = 3 }
    let kind: Kind
    let hardwareID: String
    let bootID: UInt32
    let sequence: UInt32
    let sampledMS: UInt32
    let valueA: Int16?
    let valueB: Int16?
    var activeConnections: Int? {
        guard kind == .state, let valueB, valueB >= 0, valueB & 3 <= 2 else { return nil }
        return Int(valueB & 3)
    }
    var operationLocked: Bool? {
        guard activeConnections != nil, let valueB else { return nil }
        return valueB & 4 != 0
    }

    init?(_ data: Data) {
        let bytes = Array(data)
        guard bytes.count == 26, bytes[0] == 0xff, bytes[1] == 0xff,
              bytes[2] == 5, let kind = Kind(rawValue: bytes[3]),
              bytes[4..<10].contains(where: { $0 != 0 }) else { return nil }
        self.kind = kind
        hardwareID = bytes[4..<10].map { String(format: "%02X", $0) }.joined()
        func u16(_ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | UInt16(bytes[offset+1]) << 8
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) | UInt32(bytes[offset+1]) << 8 |
            UInt32(bytes[offset+2]) << 16 | UInt32(bytes[offset+3]) << 24
        }
        bootID = u32(10)
        sequence = u32(14)
        sampledMS = u32(18)
        let rawA = Int16(bitPattern: u16(22)), rawB = Int16(bitPattern: u16(24))
        valueA = rawA == Int16.min ? nil : rawA
        valueB = rawB == Int16.min ? nil : rawB
    }
}

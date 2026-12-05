import Foundation

enum WireError: Error { case invalidPacket }
struct TemperaturePacket: Equatable {
    let generation: UInt32
    let event: UInt32
    let sampledMS: UInt32
    let valid: UInt8
    let values: [Double?]
    var average: Double? {
        guard let p1 = values[0], let p2 = values[1] else { return nil }
        return (p1 + p2) / 2
    }
    init(_ data: Data) throws {
        let b = Array(data)
        guard b.count == 20, b[0] == 1, b[1] & 0xf8 == 0 else { throw WireError.invalidPacket }
        generation = read32(b, 2); event = read32(b, 6); sampledMS = read32(b, 10); valid = b[1]
        guard generation != 0, event != 0 else { throw WireError.invalidPacket }
        var decoded: [Double?] = []
        for i in 0..<3 {
            let n = Int16(bitPattern: UInt16(b[14+i*2]) | UInt16(b[15+i*2]) << 8)
            if valid & (1 << i) != 0 {
                guard (-400...1250).contains(Int(n)) else { throw WireError.invalidPacket }
                decoded.append(Double(n) / 10)
            } else { decoded.append(nil) }
        }
        values = decoded
    }
    var acknowledgement: Data { Data(bytes32(generation) + bytes32(event)) }
}
struct HealthPacket {
    let generation: UInt32, event: UInt32, sampledMS: UInt32, sampleCount: UInt32
    let healthy: Bool, valid: UInt8, calibrationSessionActive: Bool
    init(_ data: Data) throws {
        let b = Array(data)
        guard b.count == 20, b[0] == 1, b[1] <= 1, b[18] & 0xf8 == 0,
              b[19] & ~0x01 == 0 else { throw WireError.invalidPacket }
        generation = read32(b, 2); event = read32(b, 6); sampledMS = read32(b, 10)
        sampleCount = read32(b, 14); healthy = b[1] == 1; valid = b[18]
        calibrationSessionActive = b[19] & 1 != 0
    }
}
func read32(_ b: [UInt8], _ offset: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(b[offset+$1]) << (8*$1) }
}
func bytes32(_ n: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8*$0)) } }

struct StreamReceiver {
    private(set) var latest: TemperaturePacket?
    private(set) var confirmedAt: Date?
    private(set) var lastSampleMS: UInt32?
    private var lastCount: UInt32?
    private(set) var continuity = false
    mutating func disconnect() { confirmedAt = nil; lastCount = nil; lastSampleMS = nil; continuity = false; latest = nil }
    mutating func transportDisconnected() { continuity = false }
    mutating func temperature(_ packet: TemperaturePacket) -> Bool {
        if let old = latest, old.generation == packet.generation {
            if packet.event == old.event { return false }
            guard Int32(bitPattern: packet.event &- old.event) > 0 else { return false }
            if packet.event &- old.event != 1 { confirmedAt = nil; continuity = false }
        } else { confirmedAt = nil; lastCount = nil; lastSampleMS = nil; continuity = false }
        latest = packet
        return true
    }
    mutating func health(_ h: HealthPacket, at date: Date) -> Bool {
        guard let p = latest, h.healthy, h.sampleCount > 0,
              h.generation == p.generation, h.event == p.event, h.valid == p.valid,
              Int32(bitPattern: h.sampledMS &- p.sampledMS) >= 0 else {
            confirmedAt = nil; continuity = false; return false
        }
        if let count = lastCount, Int32(bitPattern: h.sampleCount &- count) <= 0 { return false }
        continuity = confirmedAt.map { date.timeIntervalSince($0) <= 90 } ?? false
        confirmedAt = date; lastCount = h.sampleCount; lastSampleMS = h.sampledMS
        return true
    }
    func fresh(at date: Date) -> Bool { confirmedAt.map { date.timeIntervalSince($0) >= 0 && date.timeIntervalSince($0) <= 90 } ?? false }
}

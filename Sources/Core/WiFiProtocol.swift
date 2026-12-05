import Foundation

struct DeviceWiFiStatus {
    let flags: UInt8
    let error: Int16
    let ssid: String
    let ip: String
    var available: Bool { flags & 1 != 0 }
    var configured: Bool { flags & 2 != 0 }
    var connecting: Bool { flags & 8 != 0 }
    var associated: Bool { flags & 16 != 0 }
    var connected: Bool { flags & 0x30 == 0x30 && !ip.isEmpty }
    init(_ data: Data) throws {
        let b = Array(data)
        guard b.count == 145, b[0] == 1, b[12] <= 32, b[13] <= 15, b[14] <= 63,
              let ssid = String(bytes: b[32..<32+Int(b[12])], encoding: .utf8),
              let ip = String(bytes: b[65..<65+Int(b[13])], encoding: .utf8) else { throw WireError.invalidPacket }
        flags = b[1]; error = Int16(bitPattern: UInt16(b[2]) | UInt16(b[3]) << 8)
        self.ssid = ssid; self.ip = ip
    }
}
enum DeviceWiFiCommand {
    static func credentials(ssid: String, password: String, open: Bool) -> Data? {
        let s = Array(ssid.utf8), p = open ? [] : Array(password.utf8)
        guard (1...32).contains(s.count), !s.contains(0), !p.contains(0),
              open || (8...64).contains(p.count) else { return nil }
        return Data([1,1,open ? 1 : 0,UInt8(s.count),UInt8(p.count),0,0,0] + s + p)
    }
    static let connect = Data([1,2,0,0,0,0,0,0])
    static let scan = Data([1,7,0,0,0,0,0,0])
    static let disconnect = Data([1,3,0,0,0,0,0,0])
}
struct NearbyWiFi: Identifiable {
    let ssid: String, security: UInt8, rssi: Int8
    var id: String { ssid + "-" + String(security) }
    var open: Bool { security == 0 }
    var supported: Bool { security <= 5 || security == 9 }
}
struct WiFiScanSnapshot {
    let generation: UInt32, active: Bool, failed: Bool
    let networks: [NearbyWiFi]
    init(_ data: Data) throws {
        let b = Array(data)
        guard b.count == 440, b[0] == 1, b[1] & 0xfc == 0, b[2] <= 12 else { throw WireError.invalidPacket }
        generation = read32(b, 4); active = b[1] & 1 != 0; failed = b[1] & 2 != 0
        var rows: [NearbyWiFi] = []
        for i in 0..<Int(b[2]) {
            let n = 8+i*36, length = Int(b[n])
            guard (1...32).contains(length), let ssid = String(bytes: b[n+4..<n+4+length], encoding: .utf8) else { throw WireError.invalidPacket }
            rows.append(NearbyWiFi(ssid: ssid, security: b[n+2], rssi: Int8(bitPattern: b[n+1])))
        }
        networks = rows.sorted { $0.rssi > $1.rssi }
    }
}

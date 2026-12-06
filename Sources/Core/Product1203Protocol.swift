import Foundation

enum DeviceAlias {
    static let characteristicID = "8438AE03-296D-4DF2-A790-270014359CA7"

    // Only a product code is public on the radio. Other aliases are read
    // from the bonded GATT characteristic, within the selected account.
    static func publicCode(_ name: String?) -> String? {
        guard let name, name.hasPrefix("VIN") else { return nil }
        let digits = name.utf8.dropFirst(3)
        guard (2...8).contains(digits.count), digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return name
    }

    static func normalized(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: CharacterSet.whitespaces.subtracting(.controlCharacters))
            .precomposedStringWithCanonicalMapping
        return valid(value) ? value : nil
    }

    static func decode(_ data: Data) -> String? {
        guard let value = String(data: data, encoding: .utf8), valid(value) else { return nil }
        return value
    }

    private static func valid(_ value: String) -> Bool {
        value.utf8.count <= 64 && value.unicodeScalars.count <= 20 &&
            value.unicodeScalars.allSatisfy {
                switch $0.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: return false
                default: return true
                }
            }
    }
}

extension ProbeLamp {
    var legacyDrink: UInt8? {
        switch code {
        case 0...200: return 0
        case 201: return 1
        case 202: return 2
        default: return nil
        }
    }

    // A temperature notification or V2 frame can rule out a cached light before
    // the next lamp snapshot arrives. The colour itself still comes from VIN01.
    func conflicts(with sample: Broadcast) -> Bool {
        guard sample.usesZoneLamp else {
            return sample.drink <= 2 && legacyDrink.map { $0 != sample.drink } == true
        }
        guard let first = sample.temperatures[0], let second = sample.temperatures[1] else {
            return code != 203 && code != 209
        }
        if sample.drink == 1 { return code != 201 }
        if code == 201 || ((code == 100 || code == 207) && sample.drink != 0) || (code == 208 && sample.drink == 0) { return true }
        guard let target = sample.broadcastTarget else { return false }
        // VIN01 only publishes a target for a ±1°C range. Radio readings are
        // rounded to 0.1°C, so leave borderline comparisons to the lamp driver.
        let low = Int64(target) - 1000, high = Int64(target) + 1000
        let coolest = Int64(min(first, second)) * 100, warmest = Int64(max(first, second)) * 100
        switch code {
        case 100, 207: return coolest + 50 < low || warmest + 50 <= high
        case 208: return coolest - 50 >= low
        case 210: return coolest + 50 < low || warmest - 50 > high
        default: return false
        }
    }
}

struct Broadcast: Equatable {
    static let serviceID = "8438AE01-296D-4DF2-A790-270014359CA7"
    static let accessID = "8438AE04-296D-4DF2-A790-270014359CA7"
    static let rangeID = "8438AE02-296D-4DF2-A790-270014359CA7"
    static let temperatureID = "8438AE05-296D-4DF2-A790-270014359CA7"
    static let sampleTargetID = "8438AE06-296D-4DF2-A790-270014359CA7"
    static let sampleLampID = "8438AE07-296D-4DF2-A790-270014359CA7"

    let firmware: String
    let supportsBroadcastTarget: Bool
    let supportsLamp: Bool
    let lampPalette: ProbeLamp.Palette
    var usesZoneLamp: Bool { lampPalette != .gradient }
    let carriesLamp: Bool
    let lamp: ProbeLamp?
    let carriesTarget: Bool
    let broadcastTarget: Int32?
    let supportsTemperatureNotifications: Bool
    let flags: UInt8
    let percent: Int?
    let temperatures: [Int16?]
    let drink: UInt8
    let reset: UInt32
    let uptime: UInt32

    init?(_ data: Data) {
        let bytes = Array(data)
        guard bytes.count == 25, bytes.starts(with: [0xff, 0xff, 0x56, 0x4c]),
              bytes[4] == 1 || (bytes[4] == 2 && (bytes[5], bytes[6], bytes[7]) >= (0, 1, 38)) ||
              (bytes[4] == 3 && (bytes[5], bytes[6], bytes[7]) >= (0, 1, 39)) else { return nil }
        let field = readWord(bytes, 17)
        self.init(body: Array(bytes[4...16]), reset: bytes[4] == 1 ? field : 0,
                  uptime: readWord(bytes, 21), target: bytes[4] >= 2 ? Int32(bitPattern: field) : nil)
    }

    // Firmware 0.1.35 sends the advertisement's status bytes followed by
    // the uptime of the hardware sample. Reset cause is advertisement-only.
    init?(notification: Data, lastReset: UInt32) {
        let bytes = Array(notification)
        guard bytes.count == 17, bytes[0] == 1 else { return nil }
        let uptime = readWord(bytes, 13)
        self.init(body: Array(bytes.prefix(13)), reset: lastReset, uptime: uptime)
        guard supportsTemperatureNotifications else { return nil }
    }

    struct TargetSnapshot { let value: Int32? }
    static func targetSnapshot(in data: Data?, uptime: UInt32) -> TargetSnapshot? {
        guard let bytes = data.map(Array.init), bytes.count == 8, readWord(bytes, 0) == uptime else { return nil }
        let value = Int32(bitPattern: readWord(bytes, 4))
        return TargetSnapshot(value: value == .min ? nil : value)
    }

    static func lampSnapshot(_ data: Data?, palette: ProbeLamp.Palette) -> (uptime: UInt32, lamp: ProbeLamp?)? {
        guard let bytes = data.map(Array.init), bytes.count == 5 else { return nil }
        return (readWord(bytes, 0), ProbeLamp(bytes[4], palette: palette))
    }

    private init(body bytes: [UInt8], reset: UInt32, uptime: UInt32, target: Int32? = nil) {
        let version = (bytes[1], bytes[2], bytes[3])
        supportsLamp = version >= (0, 1, 39)
        if version >= (0, 1, 41) { lampPalette = .pulsingYellow }
        else if version >= (0, 1, 40) { lampPalette = .steadyYellow }
        else { lampPalette = .gradient }
        carriesLamp = bytes[0] == 3
        lamp = carriesLamp ? ProbeLamp(bytes[12], palette: lampPalette) : nil
        supportsBroadcastTarget = (bytes[1], bytes[2], bytes[3]) >= (0, 1, 38)
        carriesTarget = target != nil
        broadcastTarget = target == Int32.min ? nil : target
        firmware = "\(bytes[1]).\(bytes[2]).\(bytes[3])"
        supportsTemperatureNotifications = (bytes[1], bytes[2], bytes[3]) >= (0, 1, 35)
        flags = bytes[4]
        percent = bytes[5] <= 100 ? Int(bytes[5]) : nil
        temperatures = [6, 8, 10].map { offset in
            let t = Int16(bitPattern: UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8)
            return t == .min ? nil : t
        }
        if carriesLamp && lampPalette != .gradient {
            // The light changes immediately. The firmware confirms readiness separately.
            let confirmed = flags >> 6
            drink = confirmed <= 2 ? confirmed : 255
        } else {
            drink = carriesLamp ? (lamp?.legacyDrink ?? 255) : bytes[12]
        }
        self.reset = reset
        self.uptime = uptime
    }

    var hasBonds: Bool { flags & 4 != 0 }
    var pairingOpen: Bool { flags & 8 != 0 }

    var power: String {
        guard flags & 1 != 0 else { return "电池供电" }
        if flags & 32 != 0 { return "USB · 充电故障" }
        if flags & 2 != 0 { return "USB · 正在充电" }
        if flags & 16 != 0 { return "USB · 已充满" }
        return "USB 已插入"
    }

    var drinkText: String? {
        switch drink {
        case 1: return "酒温适饮"
        case 2: return "酒温过低"
        default: return nil
        }
    }

    var resetText: String {
        guard reset != 0 else { return "未报告" }
        let names = ["复位引脚", "软件", "欠压", "上电", "看门狗", "调试", "安全",
                     "低功耗唤醒", "CPU 锁死", "奇偶校验", "PLL", "时钟", "硬件",
                     "用户", "温度", "引导程序", "Flash"]
        let reasons = names.enumerated().compactMap { i, name in
            reset & (1 << i) == 0 ? nil : name
        }
        return (reasons + [String(format: "0x%X", reset)]).joined(separator: " · ")
    }

    var uptimeText: String {
        let clock = String(format: "%02u:%02u:%02u", uptime / 3600 % 24, uptime / 60 % 60, uptime % 60)
        return uptime >= 86400 ? "\(uptime / 86400)天 \(clock)" : clock
    }
}

private func readWord(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
        UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

struct TemperatureRange: Equatable {
    let lower: Int32
    let upper: Int32
    var isSet: Bool { lower < upper }

    private static let oneDegree: Int64 = 1_000
    static let defaultTargetText = "14"
    static let defaultRange = TemperatureRange(target: defaultTargetText)!

    var midpoint: Int32? {
        guard isSet else { return nil }
        return Int32((Int64(lower) + Int64(upper)) / 2)
    }

    var storedTarget: Int32? {
        Int64(upper) - Int64(lower) == 2 * Self.oneDegree ? midpoint : nil
    }

    var displayInterval: String {
        "\(Self.format(lower)) 至 \(Self.format(upper)) °C"
    }

    init?(target: String) {
        guard let targetMilli = Self.milli(target),
              let low = Int32(exactly: Int64(targetMilli) - Self.oneDegree),
              let high = Int32(exactly: Int64(targetMilli) + Self.oneDegree) else { return nil }
        lower = low
        upper = high
    }

    init?(lower: String, upper: String) {
        guard let l = Self.milli(lower), let u = Self.milli(upper), l < u else { return nil }
        self.lower = l
        self.upper = u
    }

    init?(data: Data) {
        let bytes = Array(data)
        guard bytes.count == 8 else { return nil }
        lower = Int32(bitPattern: readWord(bytes, 0))
        upper = Int32(bitPattern: readWord(bytes, 4))
        guard isSet || (lower == 0 && upper == 0) else { return nil }
    }

    var data: Data {
        var bytes = Data()
        for value in [lower, upper] {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }

    static func format(_ milli: Int32) -> String {
        let mag = Int64(milli).magnitude
        let whole = (milli < 0 ? "-" : "") + String(mag / 1000)
        guard mag % 1000 != 0 else { return whole }
        var fraction = String(format: "%03d", Int(mag % 1000))
        while fraction.last == "0" { fraction.removeLast() }
        return whole + "." + fraction
    }

    private static func milli(_ input: String) -> Int32? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let negative = text.first == "-"
        if negative || text.first == "+" { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let whole = Int64(parts[0]), whole <= 2_147_484 else { return nil }
        var milli = whole * 1000
        if parts.count == 2 {
            guard parts[1].count <= 3, let fraction = Int64(parts[1]) else { return nil }
            milli += fraction * [100, 10, 1][parts[1].count - 1]
        }
        return Int32(exactly: negative ? -milli : milli)
    }
}

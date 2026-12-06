import Foundation

struct ProbeLamp: Equatable {
    // The wire decoder validates the firmware palette before publishing a snapshot.
    init?(reportedCode: UInt8) {
        guard reportedCode <= 210 else { return nil }
        self.code = reportedCode
    }
    enum Palette { case gradient, steadyYellow, pulsingYellow }
    let code: UInt8
    init?(_ code: UInt8, palette: Palette = .gradient) {
        if palette != .gradient {
            let hotCode: UInt8 = palette == .pulsingYellow ? 100 : 207
            guard code == hotCode || code == 201 || code == 203 || (208...210).contains(code) else { return nil }
        } else if code > 206 { return nil }
        self.code = code
    }
    var rgb: (red: Double, green: Double, blue: Double) {
        switch code {
        case 0...100: return (Double(code) / 100, 1, 0)
        case 101...200: return (1, Double(200 - code) / 100, 0)
        case 201, 202, 206, 210: return (0, 0, 1)
        case 207, 209: return (1, 1, 0)
        case 208: return (1, 1, 1)
        case 204: return (1, 0, 0)
        case 205: return (0, 1, 0)
        default: return (0, 0, 0)
        }
    }
    var label: String {
        switch code {
        case 0...14: return "绿灯 · 脉冲"
        case 15...84: return "黄绿灯 · 脉冲"
        case 85...115: return "黄灯 · 脉冲"
        case 116...184: return "橙灯 · 脉冲"
        case 185...200: return "红灯 · 脉冲"
        case 201: return "蓝灯 · 常亮"
        case 202: return "蓝灯 · 呼吸"
        case 204: return "红灯 · 开机"
        case 205: return "绿灯 · 开机"
        case 206: return "蓝灯 · 开机"
        case 207: return "黄灯 · 常亮"
        case 208: return "白灯 · 闪烁"
        case 209: return "黄灯 · 开机"
        case 210: return "蓝灯 · 常亮"
        default: return "灯灭"
        }
    }
}

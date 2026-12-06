import Foundation

@main
struct BLEProtocolTests {
    static func main() {
        // Firmware V1: USB charging, pairing open, -5.2°C, missing, 23.4°C.
        let packet = Data([255, 255, 86, 76, 1, 0, 1, 23, 11, 83,
                           204, 255, 0, 128, 234, 0, 1, 18, 0, 0, 0, 129, 81, 1, 0])
        let status = Broadcast(packet)!
        precondition(status.temperatures == [-52, nil, 234])
        precondition(status.percent == 83 && status.firmware == "0.1.23")
        precondition(status.pairingOpen && !status.hasBonds && status.power == "USB · 正在充电")
        precondition(status.drinkText == "酒温适饮" && status.reset == 18 && status.uptime == 86401)
        var waiting = packet
        waiting[16] = 0
        precondition(Broadcast(waiting)!.drinkText == nil)
        precondition(status.uptimeText == "1天 00:00:01")
        var targetFrame = packet
        targetFrame[4] = 2
        precondition(Broadcast(targetFrame) == nil)
        targetFrame[7] = 38
        targetFrame.replaceSubrange(17..<21, with: [0xb0, 0x36, 0, 0])
        let broadcast = Broadcast(targetFrame)!
        var lampFrame = targetFrame
        lampFrame[4] = 3
        precondition(Broadcast(lampFrame) == nil)
        lampFrame[7] = 39
        for (code, label) in [(0, "绿灯 · 脉冲"), (50, "黄绿灯 · 脉冲"), (100, "黄灯 · 脉冲"),
                              (150, "橙灯 · 脉冲"), (200, "红灯 · 脉冲"), (201, "蓝灯 · 常亮"),
                              (202, "蓝灯 · 呼吸"), (203, "灯灭"), (204, "红灯 · 开机"),
                              (205, "绿灯 · 开机"), (206, "蓝灯 · 开机")] {
            lampFrame[16] = UInt8(code)
            let decoded = Broadcast(lampFrame)!
            precondition(decoded.lamp?.label == label && decoded.carriesLamp && decoded.broadcastTarget == 14000)
        }
        precondition(ProbeLamp(150)?.rgb.green == 0.5 && ProbeLamp(50)?.rgb.red == 0.5)
        lampFrame[16] = 255
        precondition(Broadcast(lampFrame)?.lamp == nil && Broadcast(lampFrame)?.drink == 255)
        lampFrame[7] = 40
        for (code, label, state) in [(207, "黄灯 · 常亮", 0), (210, "蓝灯 · 常亮", 0),
                                     (201, "蓝灯 · 常亮", 1), (208, "白灯 · 闪烁", 3),
                                     (208, "白灯 · 闪烁", 2), (209, "黄灯 · 开机", 3),
                                     (203, "灯灭", 3)] {
            lampFrame[8] = 5 | UInt8(state << 6)
            lampFrame[16] = UInt8(code)
            let sample = Broadcast(lampFrame)!
            let gatt = Broadcast.lampSnapshot(Data([5, 0, 0, 0, UInt8(code)]), palette: .steadyYellow)!
            precondition(gatt.uptime == 5 && gatt.lamp == sample.lamp && sample.lamp?.label == label)
            precondition(sample.drink == (state == 3 ? 255 : UInt8(state)) && sample.hasBonds)
        }
        precondition(ProbeLamp(208, palette: .steadyYellow)!.rgb == (1, 1, 1))
        precondition(ProbeLamp(207, palette: .steadyYellow)!.rgb == (1, 1, 0))
        precondition(ProbeLamp(210, palette: .steadyYellow)!.rgb == (0, 0, 1))
        precondition(ProbeLamp(200, palette: .steadyYellow) == nil && ProbeLamp(208) == nil)
        lampFrame[7] = 41
        lampFrame[8] = 5
        lampFrame.replaceSubrange(10..<14, with: [164, 0, 162, 0])
        for code: UInt8 in [100, 201, 203, 208, 209, 210] {
            lampFrame[16] = code
            let report = Broadcast(lampFrame)!
            let gatt = Broadcast.lampSnapshot(Data([5, 0, 0, 0, code]), palette: report.lampPalette)!
            precondition(report.lamp?.code == code && report.lamp == gatt.lamp)
            if code == 100 {
                precondition(report.lamp?.label == "黄灯 · 脉冲" && report.lamp!.rgb == (1, 1, 0))
                precondition(report.drink == 0 && !report.lamp!.conflicts(with: report))
            }
        }
        precondition(ProbeLamp(207, palette: .pulsingYellow) == nil && ProbeLamp(100, palette: .steadyYellow) == nil)
        let unavailable = Data([60,0,0,0,0,0,0,128])
        precondition(Broadcast.targetSnapshot(in: unavailable, uptime: 60) != nil &&
                     Broadcast.targetSnapshot(in: unavailable, uptime: 60)?.value == nil)
        precondition(Broadcast.targetSnapshot(in: unavailable, uptime: 65) == nil &&
                     Broadcast.targetSnapshot(in: Data(), uptime: 60) == nil)
        precondition(broadcast.carriesTarget && broadcast.broadcastTarget == 14000 && broadcast.reset == 0 && broadcast.uptime == status.uptime)
        targetFrame.replaceSubrange(17..<21, with: [0xff,0xff,0xff,0xff])
        precondition(Broadcast(targetFrame)?.broadcastTarget == -1)
        targetFrame.replaceSubrange(17..<21, with: [0,0,0,0x80])
        precondition(Broadcast(targetFrame)?.broadcastTarget == nil)
        targetFrame[4] = 1
        precondition(Broadcast(targetFrame)?.carriesTarget == false && Broadcast(targetFrame)?.reset == 0x80000000)
        precondition(Broadcast(packet.dropLast()) == nil)
        for offset in [0, 2, 4] {
            var other = packet
            other[offset] = 0
            precondition(Broadcast(other) == nil)
        }

        let longAlias = String(repeating: "🍷", count: 16)
        precondition(DeviceAlias.normalized(" 客厅酒柜 ") == "客厅酒柜")
        precondition(DeviceAlias.decode(Data(longAlias.utf8)) == longAlias)
        precondition(DeviceAlias.decode(Data()) == "")
        precondition(DeviceAlias.normalized(longAlias + "x") == nil)
        precondition(DeviceAlias.normalized(String(repeating: "名", count: 21)) == nil)
        precondition(DeviceAlias.normalized("　\u{00A0}") == "")
        precondition(DeviceAlias.normalized("\t") == nil)
        precondition(DeviceAlias.normalized(String(repeating: "名", count: 20)) != nil)
        precondition(DeviceAlias.normalized("A\nB") == nil)
        precondition(DeviceAlias.decode(Data([0xc0, 0xaf])) == nil)

        let r = TemperatureRange(lower: "-0.001", upper: "18,125")!
        let legacy = TemperatureRange(lower: "18", upper: "22")!
        precondition(legacy.storedTarget == nil && legacy.midpoint == 20_000)
        let migrated = TemperatureRange(target: "20")!
        precondition(migrated.lower == 19_000 && migrated.upper == 21_000)
        precondition(TemperatureRange(data: migrated.data)?.storedTarget == 20_000)
        let fractional = TemperatureRange(target: "-0,125")!
        precondition(fractional.lower == -1125 && fractional.upper == 875 && fractional.storedTarget == -125)
        precondition(TemperatureRange(data: Data(repeating: 0, count: 8))?.midpoint == nil)
        for invalid in ["", "14.0001", "-2147482.649", "2147482.648"] {
            precondition(TemperatureRange(target: invalid) == nil)
        }
        precondition(TemperatureRange(target: "-2147482.648")?.lower == .min)
        precondition(TemperatureRange(target: "2147482.647")?.upper == .max)
        precondition(r.data == Data([255,255,255,255,205,70,0,0]))
        precondition(TemperatureRange(data: r.data) == r)
        precondition(TemperatureRange(data: Data(repeating: 0, count: 8))?.isSet == false)
        precondition(TemperatureRange(data: Data([1,0,0,0,0,0,0,0])) == nil)
        for invalid in ["1e2", ".", "1.0001", "", "-2147483.649", "１４"] {
            precondition(TemperatureRange(lower: invalid, upper: "2147483.647") == nil)
        }
        precondition(TemperatureRange(lower: "18", upper: "14") == nil)
        precondition(TemperatureRange(lower: "18", upper: "18") == nil)
        precondition(TemperatureRange(lower: "0", upper: "2147483.648") == nil)
        let extremes = TemperatureRange(lower: "-2147483.648", upper: "+2147483.647")!
        precondition(extremes.lower == .min && extremes.upper == .max)
        precondition(TemperatureRange.format(.min) == "-2147483.648")
        print("BLE advertising and temperature range protocol checks passed.")
    }
}

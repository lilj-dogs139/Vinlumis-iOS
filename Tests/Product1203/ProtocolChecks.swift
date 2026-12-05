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

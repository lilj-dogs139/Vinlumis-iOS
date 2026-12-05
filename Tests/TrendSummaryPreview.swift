// Synthetic data rendered by the production views; not live phone evidence.
import SwiftUI
import AppKit

@main struct TrendSummaryPreview {
    @MainActor static func main() throws {
        let now = Date()
        func gas(_ values: [Double], old: Bool = false, isolated: Bool = false) -> GasTrend {
            GasTrend(points: values.enumerated().map { index, value in
                .init(at: now.addingTimeInterval(Double(index - values.count) * 300 - (old ? 7200 : 0)),
                      value: value, breakBefore: isolated && index == values.count - 1 ? true : nil)
            }, status: "fragment", validUntil: now.addingTimeInterval(old ? -6600 : 660))
        }
        func row(_ code: String, _ trend: GasTrend?, observing: Bool = true) -> FleetActivityDevice {
            FleetActivityDevice(id: code, name: "驭酒仪", code: code, temperature: 27.5, arrow: "→",
                confirmedAt: now.addingTimeInterval(-300), fresh: true, monitoring: false, target: 13,
                decantEnd: observing ? now.addingTimeInterval(3023) : nil, finished: false,
                validUntil: now.addingTimeInterval(660), gas: trend,
                activity: SensorActivity(cooling: "none", decant: observing ? "confirmed" : "identifying",
                    decantAt: observing ? now.addingTimeInterval(-7200) : nil,
                    decantUntil: now.addingTimeInterval(660), decantSource: observing ? "user" : nil))
        }
        let steady = row("01", gas([0, 1, 1, 2, 1, 1]))
        let identifying = row("02", nil, observing: false)
        let rising = row("02", gas([0, 3, 5, 8, 10, 12]))
        let stale = row("03", gas([0, 1, 1], old: true))
        let fragment = row("04", gas([0, 1, 1, 2, 1, 20], isolated: true))
        let states: [(String, GasTrend)] = [
            ("缓慢上升", gas([0, 3, 5, 8, 10, 12])), ("基本平稳", gas([0, 1, 1, 2, 1, 1])),
            ("逐步回落", gas([12, 10, 8, 5, 3, 0])), ("上下波动", gas([0, 8, 1, 9, 2, 7])),
            ("断点后的孤立点", fragment.gas!), ("旧数据保留时间", stale.gas!)]
        let content = HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 18) {
                Text("首页").font(.title2.bold())
                VStack(spacing: 16) {
                    SensorStatusView(row: steady, now: now)
                    Divider()
                    SensorStatusView(row: identifying, now: now)
                }.padding(20).background(.white, in: RoundedRectangle(cornerRadius: 24))
                Text("随曲线显示一句话").font(.headline)
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(states.indices, id: \.self) { index in
                        HStack {
                            Text(states[index].0).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            GasTrendView(trend: states[index].1, now: now, observing: true)
                        }
                    }
                }.padding(20).background(.white, in: RoundedRectangle(cornerRadius: 24))
            }.frame(width: 354)
            VStack(alignment: .leading, spacing: 18) {
                Text("锁屏").font(.title2.bold())
                FleetLockScreenView(devices: [steady], now: now)
                    .background(.black, in: RoundedRectangle(cornerRadius: 20)).environment(\.colorScheme, .dark)
                Text("两台设备").font(.headline)
                FleetLockScreenView(devices: [steady, rising], now: now)
                    .background(.black, in: RoundedRectangle(cornerRadius: 20)).environment(\.colorScheme, .dark)
                Text("四台设备 · 含旧数据与断点").font(.headline)
                FleetLockScreenView(devices: [steady, rising, stale, fragment], now: now)
                    .background(.black, in: RoundedRectangle(cornerRadius: 20)).environment(\.colorScheme, .dark)
                Text("示例数据 · 首页与锁屏共用组件预览")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(width: 354)
        }.padding(24).background(Color(white: 0.95)).foregroundStyle(.black).environment(\.locale, Locale(identifier: "zh_CN"))
        let renderer = ImageRenderer(content: content); renderer.scale = 2
        guard let image = renderer.cgImage else { fatalError("Unable to render trend summary") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}

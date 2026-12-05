// Renders the production SwiftUI content with synthetic sensor states on macOS.
// This is layout evidence, not an iPhone Live Activity delivery test.
import SwiftUI
import AppKit

@main struct SensorStatusPreview {
    @MainActor static func main() throws {
        let now = Date()
        let trend = GasTrend(points: [.init(at: now.addingTimeInterval(-900), value: 0),
            .init(at: now.addingTimeInterval(-600), value: 1), .init(at: now.addingTimeInterval(-300), value: 1)],
            status: "steady", validUntil: now.addingTimeInterval(660))
        func row(_ title: String, cooling: String = "none", decant: String = "none", fresh: Bool = true, timer: Bool = false) -> FleetActivityDevice {
            FleetActivityDevice(id: title, name: "驭酒仪", code: "02", temperature: 16.8, arrow: "↓",
                confirmedAt: now.addingTimeInterval(fresh ? -300 : -1800), fresh: fresh, monitoring: true,
                target: 12, decantTarget: 16, decantEnd: timer ? now.addingTimeInterval(720) : nil, finished: false,
                validUntil: now.addingTimeInterval(fresh ? 660 : -1), gas: fresh ? trend : GasTrend(points: trend.points.map { .init(at: $0.at.addingTimeInterval(-7200),value: $0.value) },status: "steady",validUntil: now.addingTimeInterval(-6000)),
                activity: SensorActivity(cooling: cooling, coolingAt: now.addingTimeInterval(-600),
                    coolingUntil: now.addingTimeInterval(660), decant: decant,
                    decantAt: now.addingTimeInterval(-1380), decantUntil: now.addingTimeInterval(fresh ? 660 : -1),decantSource: decant == "confirmed" ? "user" : nil))
        }
        let rows = [row("日常监测"), row("识别中", decant: "identifying"),
                    row("降温", cooling: "confirmed"), row("醒酒", decant: "confirmed"),
                    row("同时进行", cooling: "confirmed", decant: "confirmed", timer: true),
                    row("数据过期", decant: "confirmed", fresh: false)]
        let content = VStack(alignment: .leading, spacing: 14) {
            Text("Vinlumis · 自动状态显示").font(.title2.bold())
            Text("合成数据 · 实际共用组件布局").font(.caption).foregroundStyle(.secondary)
            ForEach(rows) { item in
                FleetLockScreenView(devices: [item], now: now)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 18))
            }
            Text("四设备同屏").font(.headline)
            FleetLockScreenView(devices: Array(rows.prefix(4)), now: now)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 18))
        }.padding(20).frame(width: 410).background(Color(white: 0.12)).foregroundStyle(.white).preferredColorScheme(.dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else { fatalError("Unable to render status view") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}

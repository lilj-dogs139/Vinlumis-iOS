// Render the actual summary and chart components with explicitly synthetic data.
import SwiftUI
import Charts
import AppKit

@main struct ObservationDetailPreview {
    @MainActor static func main() throws {
        let now = Date(timeIntervalSince1970: 1789255800)
        let start = now.addingTimeInterval(-7800)
        let indices = Array(0..<24).filter { !(9...12).contains($0) }
        let samples: [ObservationHistory.Point] = indices.map { i in
            let offset = Double(i) * 300.0
            let value = 12.0 + sin(Double(i)/5.0)*14.0 + Double(i)/2.0
            return ObservationHistory.Point(start: start.addingTimeInterval(offset), at: start.addingTimeInterval(offset+290),
                  value: value, segment: i<9 ? "sample-a" : "sample-b", isolated: false)
        }
        let history = ObservationHistory(userID: "synthetic", deviceID: "01", observationID: "preview", revision: 1,
            onset: start, queriedAt: now, metric: ObservationHistory.supportedMetric, referenceID: "synthetic",
            status: "available", points: samples, gaps: [.init(start: samples[8].at, end: samples[9].start)],
            lastSampleAt: samples.last?.at, coverageStart: start, coverageEnd: samples.last?.at,
            sourceWindowHours: 72, truncated: false)
        let width = Double(CommandLine.arguments.dropFirst(2).first ?? "390") ?? 390
        let content = VStack(alignment: .leading, spacing: 20) {
            HStack { Image(systemName: "chevron.left"); Spacer(); Text("设备 01").bold(); Spacer(); Image(systemName: "gearshape") }
            Text("界面验证 · 合成数据").font(.caption2).foregroundStyle(.secondary)
            HStack {
                Image(systemName: "wineglass").foregroundStyle(.teal)
                Text("Thomas Bouley · Auxey-Duresses \"Les Boutonniers\" · 2023").font(.subheadline.weight(.medium))
            }
            DecantSummaryView(onset: start, reminderEnd: now.addingTimeInterval(3445), now: now, observing: true)
                .padding(16).background(.teal.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
            HStack { ForEach(["+30 分钟", "+1 小时", "更多"], id: \.self) { label in
                Text(label).font(.subheadline).foregroundStyle(.teal).frame(maxWidth: .infinity, minHeight: 44)
                    .background(.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            } }
            ObservationChartView(history: history, onset: start, endedAt: now)
            HStack { Label("酒温 26.3°C", systemImage: "thermometer.medium"); Spacer(); Text("提醒已关闭 ›").foregroundStyle(.secondary) }.font(.caption)
        }.padding(20).frame(width: width).background(.white).foregroundStyle(.black).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content); renderer.scale = 2
        guard let image = renderer.cgImage else { fatalError("Render failed") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}

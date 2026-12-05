import SwiftUI

struct GasTrendView: View {
    var trend: GasTrend?
    var now = Date()
    var compact = false
    var observing = false
    var silentWhenMissing = false
    private var points: [GasTrend.Point] { observing ? trend?.historicalPoints(at: now) ?? [] : trend?.visiblePoints(at: now) ?? [] }
    private var displayLabel: String? {
        guard let trend else { return silentWhenMissing ? nil : (observing ? "趋势待形成" : "待更新") }
        let label = trend.presentationLabel(at: now, observing: observing)
        if silentWhenMissing && (!trend.isFresh(at: now) ||
            !["缓慢上升", "逐步回落", "上下波动", "基本平稳"].contains(label)) { return nil }
        return label
    }
    var body: some View {
        if let displayLabel {
            HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(displayLabel)
                    .font(.system(size: compact ? 11 : 13, weight: .medium))
                if observing, let at = trend?.sampleDate, at <= now, trend?.isFresh(at: now) != true {
                    Text("◷ \(at.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: compact ? 8 : 10)).foregroundStyle(.secondary)
                }
            }
            if !points.isEmpty {
                GeometryReader { geometry in
                    let values = points.map(\.value)
                    let lower = values.min() ?? 0
                    let upper = values.max() ?? 0
                    let span = max(6, upper-lower)
                    let center = (upper+lower)/2
                    Path { path in
                        for (index, point) in points.enumerated() {
                            let duration = max(1, points.last!.at.timeIntervalSince(points.first!.at))
                            let x = geometry.size.width * point.at.timeIntervalSince(points.first!.at) / duration
                            let y = geometry.size.height * (0.5 - (point.value-center)/span * 0.8)
                            if index == 0 || point.breakBefore == true { path.move(to: CGPoint(x: x, y: y)) }
                            else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                    }.stroke(Color.mint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        Circle().fill(Color.mint).frame(width: 3, height: 3)
                            .position(x: geometry.size.width * point.at.timeIntervalSince(points.first!.at) / max(1, points.last!.at.timeIntervalSince(points.first!.at)),
                                      y: geometry.size.height * (0.5 - (point.value-center)/span * 0.8))
                    }
                }.frame(width: compact ? 42 : 62, height: compact ? 19 : 24)
                    .accessibilityHidden(true)
            }
            }.lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

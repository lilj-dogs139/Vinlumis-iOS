import Foundation

/// Sensor response, never perceived aroma intensity or a wine quality score.
struct GasTrend: Codable, Hashable {
    static let maximumGap: TimeInterval = 360
    struct Point: Codable, Hashable { var at: Date; var value: Double; var breakBefore: Bool? = nil }
    var points: [Point]
    var status: String
    var validUntil: Date?
    var lastSampleAt: Date? = nil
    var observationID: String? = nil
    var sampleDate: Date? { lastSampleAt ?? points.map(\.at).max() }
    func presentationLabel(at now: Date, observing: Bool) -> String {
        if !observing { return label(at: now) }
        guard !historicalPoints(at: now).isEmpty else { return "趋势待形成" }
        let text = curveDescription(at: now)
        return isFresh(at: now) ? text : "上次：" + text
    }
    func historicalPoints(at now: Date) -> [Point] {
        var result: [Point] = []
        var interrupted = false
        for var point in orderedPoints(at: now) {
            guard point.value.isFinite else { interrupted = true; continue }
            if interrupted || result.last.map({ Self.startsNewFragment(point, after: $0) }) == true {
                point.breakBefore = true
            }
            result.append(point)
            interrupted = false
        }
        return result
    }
    private func orderedPoints(at now: Date) -> [Point] {
        points.filter { $0.at.timeIntervalSince1970.isFinite && $0.at <= now }.sorted { $0.at < $1.at }
    }
    private static func startsNewFragment(_ point: Point, after previous: Point) -> Bool {
        point.breakBefore == true || point.at <= previous.at || point.at.timeIntervalSince(previous.at) > maximumGap
    }
    func curveDescription(at now: Date) -> String {
        // Describe only the last continuous fragment actually drawn. Never use
        // an older fragment to classify a new isolated point after a gap/reset.
        var run: [Point] = []
        for point in orderedPoints(at: now) {
            guard point.value.isFinite else { run.removeAll(); continue }
            if let previous = run.last, Self.startsNewFragment(point, after: previous) { run.removeAll() }
            run.append(point)
        }
        guard let latest = run.last else { return "趋势待形成" }
        run = Array(run.filter { latest.at.timeIntervalSince($0.at) <= 1800 }.suffix(6))
        guard run.count >= 3, let first = run.first else { return "趋势待形成" }
        let values = run.map(\.value)
        let span = values.max()! - values.min()!
        let delta = latest.value - first.value
        let travel = zip(values.dropFirst(), values).reduce(0.0) { $0 + abs($1.0 - $1.1) }
        guard span.isFinite, delta.isFinite, travel.isFinite else { return "趋势待形成" }
        // Three plot units match the existing quiet-change threshold. Net
        // movement must cover most of the path to call a noisy line directional.
        // These are visual summaries, not aroma or wine-quality classifications.
        if span <= 3 { return "基本平稳" }
        if abs(delta) > 3, abs(delta) >= travel * 0.6 {
            return delta > 0 ? "缓慢上升" : "逐步回落"
        }
        return "上下波动"
    }
    func isFresh(at now: Date) -> Bool {
        guard let validUntil, validUntil > now, validUntil.timeIntervalSince(now) <= 960, status != "stale" else { return false }
        return points.allSatisfy { $0.at <= now && $0.value.isFinite }
    }

    func label(at now: Date) -> String {
        if !isFresh(at: now) { return "待更新" }
        switch status {
        case "air": return "空气监测"
        case "rising", "falling", "steady", "fragment": return curveDescription(at: now)
        case "environment": return "温湿度影响较大"
        case "stale": return "待更新"
        default: return "趋势待形成"
        }
    }
    func visiblePoints(at now: Date) -> [Point] {
        guard let validUntil, validUntil > now, ["rising", "falling", "steady"].contains(status),
              points.count >= 3, points.allSatisfy({ $0.value.isFinite && $0.at <= now }) else { return [] }
        return historicalPoints(at: now)
    }
}

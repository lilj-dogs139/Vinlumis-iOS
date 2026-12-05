import Foundation

/// Canonical bottle-scoped gas history. Values are log response units, never °C or percentages.
struct ObservationHistory: Codable, Equatable {
    static let supportedMetric = "100*median(log10(reference_ohm/resistance_ohm))"
    struct Point: Codable, Equatable, Identifiable {
        var start: Date
        var at: Date
        var value: Double
        var segment: String
        var isolated: Bool
        var id: String { "\(at.timeIntervalSince1970):\(segment)" }
    }
    struct Gap: Codable, Equatable { var start: Date; var end: Date }
    var userID: String
    var deviceID: String
    var observationID: String
    var revision: Int
    var onset: Date
    var endedAt: Date?
    var queriedAt: Date
    var metric: String
    var referenceID: String
    var status: String
    var points: [Point]
    var gaps: [Gap]
    var lastSampleAt: Date?
    var coverageStart: Date?
    var coverageEnd: Date?
    var sourceWindowHours: Int
    var truncated: Bool

    func matches(_ record: ClientWineRecord, userID: String?) -> Bool {
        userID == self.userID && record.owner == userID && record.deviceID == deviceID &&
        record.recordID == observationID && abs(record.onset.timeIntervalSince(onset)) < 0.001 && metric == Self.supportedMetric
    }
    var validPoints: [Point] {
        guard metric == Self.supportedMetric else { return [] }
        var seen = Set<String>()
        return points.sorted { $0.at < $1.at }.filter {
            $0.value.isFinite && $0.start >= onset && $0.at >= $0.start &&
            $0.at <= min(endedAt ?? queriedAt, queriedAt) && seen.insert($0.id).inserted
        }
    }
    /// Keep older downloaded fragments beyond the server window, but do not retain stale
    /// points inside a recalculated coverage range. Different references never join.
    func merging(_ newer: Self) -> Self {
        guard userID == newer.userID, deviceID == newer.deviceID, observationID == newer.observationID,
              onset == newer.onset, metric == newer.metric, revision <= newer.revision,
              queriedAt <= newer.queriedAt else { return self }
        var result = newer
        let newPoints = newer.validPoints
        let retained = validPoints.filter { old in
            guard let first = newPoints.first else { return true }
            return old.at < first.start && (newer.endedAt == nil || old.at <= newer.endedAt!)
        }
        result.points = Array((retained + newPoints).suffix(10000))
        result.gaps = gaps.filter { $0.end <= (newPoints.first?.start ?? .distantFuture) } + newer.gaps
        result.lastSampleAt = result.points.last?.at
        result.coverageStart = result.points.first?.start
        result.coverageEnd = result.points.last?.at
        result.status = result.points.isEmpty ? "pending" : "available"
        result.truncated = truncated || newer.truncated || retained.count + newPoints.count > 10000
        return result
    }
    func point(at date: Date) -> Point? {
        guard !gaps.contains(where: { $0.start < date && date < $0.end }) else { return nil }
        let values = validPoints
        if let contained = values.first(where: { $0.start <= date && date <= $0.at }) { return contained }
        // Only interpolate selection across a known comparable short interval.
        guard let left = values.last(where: { $0.at <= date }),
              let right = values.first(where: { $0.start >= date }),
              left.segment == right.segment, !left.isolated, !right.isolated,
              right.start.timeIntervalSince(left.at) <= 60 else { return nil }
        return date.timeIntervalSince(left.at) < right.at.timeIntervalSince(date) ? left : right
    }
    var smoothed: [Point] {
        let values = validPoints
        return values.indices.map { index in
            var point = values[index]
            let window = values[max(0, index-2)...index].filter { $0.segment == point.segment }
            point.value = window.map(\.value).reduce(0,+) / Double(window.count)
            return point
        }
    }
    func trendLabel(at now: Date) -> String {
        let values = smoothed
        guard values.count >= 2, let last = values.last,
              values[values.count-2].segment == last.segment else { return values.isEmpty ? "记录中" : "已有响应片段" }
        let delta = last.value - values[values.count-2].value
        let label = delta > 3 ? "响应上升" : delta < -3 ? "响应回落" : "变化平缓"
        return now.timeIntervalSince(last.at) > 960 ? "上次" + label : label
    }
}

struct ObservationEvent: Codable, Identifiable {
    var id = UUID()
    var observationID: String
    var at = Date()
    var title: String
}

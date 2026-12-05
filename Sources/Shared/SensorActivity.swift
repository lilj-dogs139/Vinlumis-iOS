import Foundation

/// Independent evidence leases. Timers and reminder preferences never establish activity.
struct SensorActivity: Codable, Hashable {
    enum CodingKeys: String, CodingKey { case cooling, coolingAt, coolingUntil, decant, decantAt, decantUntil, temperatureTrend, decantSource }
    var cooling = "unknown"
    var coolingAt: Date?
    var coolingUntil: Date?
    var decant = "unknown"
    var decantAt: Date?
    var decantUntil: Date?
    var temperatureTrend = "none"
    var decantSource: String? = nil

    func hasConfirmedObservation(at now: Date) -> Bool {
        decantSource == "user" && decant == "confirmed" && decantAt.map { $0 <= now } == true
    }

    func isCooling(at now: Date) -> Bool {
        isDecanting(at: now) && cooling == "confirmed" && coolingAt.map { $0 <= now } == true && coolingUntil.map { $0 > now } == true
    }
    func isDecanting(at now: Date) -> Bool {
        hasConfirmedObservation(at: now) || (decant == "confirmed" && decantAt.map { $0 <= now } == true && decantUntil.map { $0 > now } == true)
    }
    func label(at now: Date, temperatureFresh: Bool, gasFresh: Bool) -> String {
        if hasConfirmedObservation(at: now) { return "醒酒中" }
        guard temperatureFresh || gasFresh else { return "数据待更新" }
        if isDecanting(at: now) { return isCooling(at: now) ? "醒酒观察中 · 正在降温" : "醒酒观察中" }
        if isCooling(at: now) { return "降温中" }
        if decant == "uncertain" || decant == "confirmed" { return "状态待确认" }
        if decant == "identifying" || decant == "unknown" { return "正在识别状态" }
        let falling = temperatureFresh && coolingUntil.map { $0 > now } == true && (temperatureTrend == "falling" || cooling == "confirmed")
        return falling ? "日常监测 · 温度下降" : "日常监测"
    }

    struct Point { var at: Date; var values: [Double?]; var segment: String }
    static func coolingEvidence(_ points: [Point], at now: Date, lifetime: TimeInterval) -> Self {
        var result = Self()
        // Downsample by capture minute; repeats and late delivery add no evidence.
        var buckets: [Int: Point] = [:]
        for point in points.sorted(by: { $0.at < $1.at }) where point.at <= now && now.timeIntervalSince(point.at) <= 1800 {
            buckets[Int(point.at.timeIntervalSince1970 / 60)] = point
        }
        var run: [Point] = []
        for point in buckets.sorted(by: { $0.key < $1.key }).map(\.value) {
            guard point.values.count == 3, point.values.allSatisfy({ $0?.isFinite == true }),
                  abs(point.values[0]! - point.values[1]!) <= 3 else { run = []; continue }
            if let last = run.last, last.segment != point.segment || point.at.timeIntervalSince(last.at) > 90 { run = [] }
            run.append(point)
        }
        guard let last = run.last, now < last.at.addingTimeInterval(lifetime) else { return result }
        result.cooling = "none"; result.coolingUntil = last.at.addingTimeInterval(lifetime)
        let window = run.filter { last.at.timeIntervalSince($0.at) <= 900 }
        guard let first = window.first else { return result }
        func average(_ p: Point) -> Double { (p.values[0]! + p.values[1]!) / 2 }
        let delta = average(first) - average(last)
        let room = last.values[2]!, baseRoom = first.values[2]!
        let context = room - average(last) >= 1.5 && abs(room - baseRoom) <= 0.6 &&
            (room - average(last)) - (baseRoom - average(first)) >= 0.4
        // A sustained plateau or rewarming ends the descending trajectory only.
        let tail = window.filter { last.at.timeIntervalSince($0.at) <= 360 }
        if let base = tail.first, last.at.timeIntervalSince(base.at) >= 300,
           average(base) - average(last) < 0.1 { return result }
        if delta >= 0.3 && context { result.cooling = "identifying" }
        if window.count >= 4 && last.at.timeIntervalSince(first.at) >= 180 && delta >= 0.6 && context &&
            first.values[0]! - last.values[0]! >= 0.4 && first.values[1]! - last.values[1]! >= 0.4 {
            result.cooling = "confirmed"; result.coolingAt = first.at
        }
        return result
    }
}

extension SensorActivity {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cooling = try values.decodeIfPresent(String.self, forKey: .cooling) ?? "unknown"
        coolingAt = try values.decodeIfPresent(Date.self, forKey: .coolingAt)
        coolingUntil = try values.decodeIfPresent(Date.self, forKey: .coolingUntil)
        decant = try values.decodeIfPresent(String.self, forKey: .decant) ?? "unknown"
        decantAt = try values.decodeIfPresent(Date.self, forKey: .decantAt)
        decantUntil = try values.decodeIfPresent(Date.self, forKey: .decantUntil)
        temperatureTrend = try values.decodeIfPresent(String.self, forKey: .temperatureTrend) ?? "none"
        decantSource = try values.decodeIfPresent(String.self, forKey: .decantSource)
    }
}

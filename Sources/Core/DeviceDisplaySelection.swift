import Foundation

/// Display preferences never mutate the paired roster, subscriptions or permissions.
struct DeviceDisplaySelection: Codable, Equatable {
    var version = 1
    var hidden: Set<String> = []
    var focused: String? = nil

    static func restored(_ data: Data?) -> Self {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data), value.version == 1 else { return .init() }
        return value
    }
    func visible(_ ids: [String]) -> [String] { ids.filter { !hidden.contains($0) } }
    func selected(_ ids: [String]) -> [String] {
        let visible = visible(ids)
        return focused.map { visible.contains($0) ? [$0] : visible } ?? visible
    }
    mutating func setVisible(_ id: String, _ value: Bool) {
        if value { hidden.remove(id) } else { hidden.insert(id) }
        if !value && focused == id { focused = nil }
    }
    static func pairedKey(id: UUID, hardwareID: String?) -> String {
        hardwareID.map { "device:" + $0 } ?? "paired:" + id.uuidString
    }
    mutating func resolveIdentity(id: UUID, hardwareID: String) {
        let old = Self.pairedKey(id: id, hardwareID: nil), new = Self.pairedKey(id: id, hardwareID: hardwareID)
        if hidden.remove(old) != nil { hidden.insert(new) }
        if focused == old { focused = new }
    }
}

/// Read only the authenticated statistics response. Never infer ownership from visibility.
struct StatisticsDeviceCatalog {
    var viewerID: String
    var devices: [StatisticsDevice]
    var receivedAt: Date

    static func decode(_ data: Data, viewerID: String, receivedAt: Date = Date()) throws -> Self {
        guard !viewerID.isEmpty,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["source"] as? String == "Hermes PostgreSQL",
              let at = object["generated_at_ms"] as? Double, at.isFinite,
              let rows = object["devices"] as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
        var devices: [StatisticsDevice] = [], ids = Set<String>()
        for row in rows {
            guard let id = row["device_id"] as? String,
                  id.range(of: "^i53_[0-9a-f]{12}$", options: .regularExpression) != nil,
                  let number = row["number"] as? String,
                  number.range(of: "^(0[1-9]|[1-9][0-9])$", options: .regularExpression) != nil,
                  ids.insert(id).inserted else { continue }
            let timeline = row["activity_timeline"] as? [String: Any]
            let points = timeline?["points"] as? [[String: Any]] ?? []
            let pair = row["latest_pair"] as? [String: Any]
            let latest = points.filter { ($0["time_ms"] as? Double)?.isFinite == true }
                .max { ($0["time_ms"] as! Double) < ($1["time_ms"] as! Double) }
            let current = row["current_activity"] as? [String: Any]
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
            let activity = (current?["activity"] as? [String: Any]).flatMap {
                try? decoder.decode(SensorActivity.self, from: JSONSerialization.data(withJSONObject: $0))
            }
            func stamp(_ value: Any?) -> Date? {
                guard let value = value as? Double, value.isFinite, value > 0 else { return nil }
                return Date(timeIntervalSince1970: value / 1000)
            }
            let live = row["current_temperature"] as? [String: Any]
            let values = live?["values"] as? [Any]
            var temperature = (pair?["average"] as? Double).flatMap { $0.isFinite ? $0 : nil }
            if live != nil {
                temperature = nil
                if let values, values.count >= 2, let p1 = values[0] as? Double, let p2 = values[1] as? Double,
                   p1.isFinite, p2.isFinite { temperature = (p1+p2)/2 }
            }
            devices.append(try StatisticsDevice(id: id, number: number, temperature: temperature,
                personalName: (row["personal_name"] as? String).flatMap { DeviceShortName.valid($0) ? $0 : nil },
                temperatureAt: stamp(live == nil ? pair?["captured_ms"] : live?["sampled_at_ms"]), lastSampleAt: stamp(row["latest_capture_ms"]),
                activity: activity, lastState: latest?["state"] as? String,
                stateAt: stamp(latest?["time_ms"]), trend: WebTrendSnapshot(owner: viewerID, deviceID: id,
                    number: number, generatedAt: at, points: JSONSerialization.data(withJSONObject: points, options: [.sortedKeys])),
                comparisonRole: row["comparison_role"] as? String))
        }
        devices.sort { ($0.number, $0.id) < ($1.number, $1.id) }
        var copies: [String: Int] = [:]
        for index in devices.indices {
            let name = devices[index].baseName
            let ordinal = (copies[name] ?? 0) + 1
            copies[name] = ordinal
            devices[index].copyOrdinal = ordinal
        }
        return .init(viewerID: viewerID, devices: devices, receivedAt: receivedAt)
    }
}

struct StatisticsDevice: Identifiable {
    var id: String
    var number: String
    var temperature: Double?
    var personalName: String?
    var temperatureAt: Date?
    var lastSampleAt: Date?
    var activity: SensorActivity?
    var lastState: String?
    var stateAt: Date?
    var trend: WebTrendSnapshot
    var copyOrdinal: Int = 1
    var comparisonRole: String? = nil
    var selectionID: String { "device:" + id }
    var suffix: String { id.suffix(4).uppercased() }
    var baseName: String { "驭酒仪 " + (personalName ?? number) }
    var name: String { baseName + (copyOrdinal > 1 ? " · 副本\(copyOrdinal)" : "") }
    func status(at now: Date) -> String {
        if comparisonRole == "ambient_reference" { return "环境对照" }
        if activity?.hasConfirmedObservation(at: now) == true { return "醒酒中" }
        let temperatureFresh = temperatureAt.map { $0 <= now && now.timeIntervalSince($0) < 960 } == true
        let stateFresh = stateAt.map { $0 <= now && now.timeIntervalSince($0) < 960 } == true
        if let activity, temperatureFresh || stateFresh {
            return activity.label(at: now, temperatureFresh: temperatureFresh, gasFresh: stateFresh)
        }
        let label: String
        switch lastState {
        case "decant": label = "醒酒观察中"
        case "cooling": label = "控温观察中"
        case "air": label = "日常监测"
        case "identifying": label = "正在识别状态"
        default: return lastSampleAt == nil ? "暂无采样" : "已有采样"
        }
        return stateFresh ? label : "上次 · " + label
    }
}

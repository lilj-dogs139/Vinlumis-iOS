import Foundation

/// Exactly the activity-timeline input used by the statistics slow-trend chart.
/// Retain just the selected device, never the rest of the authenticated snapshot.
struct WebTrendSnapshot: Codable, Equatable {
    var owner: String
    var deviceID: String
    var number: String
    var generatedAt: Double
    var points: Data
    static let hours = [2,4,6,8,10,12,24]

    static func project(_ data: Data, owner: String, deviceID: String) throws -> Self {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["source"] as? String == "Hermes PostgreSQL",
              let at = json["generated_at_ms"] as? Double, at.isFinite,
              let devices = json["devices"] as? [[String: Any]],
              let device = devices.first(where: { $0["device_id"] as? String == deviceID }),
              let number = device["number"] as? String,
              let timeline = device["activity_timeline"] as? [String: Any],
              let points = timeline["points"] as? [[String: Any]] else {
            throw CocoaError(.coderReadCorrupt)
        }
        return try .init(owner: owner, deviceID: deviceID, number: number, generatedAt: at,
                         points: JSONSerialization.data(withJSONObject: points, options: [.sortedKeys]))
    }
    func matches(owner: String?, deviceID: String?) -> Bool { self.owner == owner && self.deviceID == deviceID }
}

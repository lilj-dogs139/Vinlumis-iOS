import Foundation

struct ObservationPermissions: Codable, Equatable {
    var readOnly: Bool
    var allowDownload: Bool
    var allowControl: Bool
    var observationOnly: Bool { readOnly && !allowDownload && !allowControl }
}

struct SharedObservation: Codable, Identifiable, Equatable {
    var id: String
    var revision: Int
    var ownerName: String
    var title: String
    var deviceName: String
    var onset: Date
    var endedAt: Date?
    var status: String
    var permissions: ObservationPermissions
    var ownershipNotice: String
    var statusLabel: String { endedAt == nil ? "醒酒中" : "已结束" }
}

struct ObservationSharingState: Decodable {
    var viewerID: String
    var observationID: String
    var enabled: Bool
    var revision: Int
    var shareID: String?
}

struct SharedObservationCatalog: Decodable {
    var viewerID: String
    var observations: [SharedObservation]
}

/// Shared curves exist in memory only. A lease is a UI expiry, never server authority.
struct SharedObservationDetail {
    var observation: SharedObservation
    var viewerID: String
    var trend: WebTrendSnapshot
    var lastSampleAt: Date?
    var visibleUntil: Date
    func isVisible(viewerID: String?, at now: Date) -> Bool {
        viewerID == self.viewerID && now < visibleUntil && observation.permissions.observationOnly
    }
    static func decode(_ data: Data, viewerID: String, shareID: String, receivedAt: Date = Date()) throws -> Self {
        struct Envelope: Decodable {
            var viewerID: String
            var observation: SharedObservation
            var generatedAt: Double
            var leaseSeconds: Double
            var lastSampleAt: Date?
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let envelope = try decoder.decode(Envelope.self, from: data)
        guard envelope.viewerID == viewerID, envelope.observation.id == shareID,
              envelope.observation.permissions.observationOnly, envelope.generatedAt.isFinite,
              (1...20).contains(envelope.leaseSeconds),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let points = object["points"] as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
        return try Self(observation: envelope.observation, viewerID: viewerID,
            trend: WebTrendSnapshot(owner: viewerID, deviceID: shareID, number: envelope.observation.deviceName,
                generatedAt: envelope.generatedAt, points: JSONSerialization.data(withJSONObject: points)),
            lastSampleAt: envelope.lastSampleAt, visibleUntil: receivedAt.addingTimeInterval(envelope.leaseSeconds))
    }
}

struct ObservationSharingError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

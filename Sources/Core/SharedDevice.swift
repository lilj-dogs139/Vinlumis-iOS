import Foundation

struct DeviceSharingState: Decodable {
    var viewerID: String
    var deviceID: String
    var shareID: String
    var enabled: Bool
    var revision: Int
    var scope: String
}

struct SharedDevice: Codable, Identifiable, Equatable {
    var id: String
    var revision: Int
    var available: Bool
    var selected: Bool
    var isOwner: Bool
    var isMember: Bool? = nil
    var memberDeviceID: String? = nil
    var deviceName: String
    var ownerName: String
    var stateLabel: String
    var temperature: Double? = nil
    var confirmedAt: Date? = nil
    var observationStarted: Date? = nil
    var permissions: ObservationPermissions
    var ownershipNotice: String

    func hidden(label: String = "连接后更新") -> Self {
        .init(id: id, revision: revision, available: false, selected: selected, isOwner: false,
              deviceName: "共享设备", ownerName: "", stateLabel: label, permissions: permissions,
              ownershipNotice: "仅供观察 · 不可下载")
    }
}

struct SharedDeviceCatalog {
    var viewerID: String
    var devices: [SharedDevice]
    var visibleUntil: Date
    static func decode(_ data: Data, viewerID: String, receivedAt: Date = Date()) throws -> Self {
        struct Envelope: Decodable { var viewerID: String; var devices: [SharedDevice]; var leaseSeconds: Double }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let value = try decoder.decode(Envelope.self, from: data)
        guard value.viewerID == viewerID, (1...20).contains(value.leaseSeconds),
              value.devices.allSatisfy({ $0.permissions.observationOnly }),
              Set(value.devices.map(\.id)).count == value.devices.count else { throw CocoaError(.coderReadCorrupt) }
        return .init(viewerID: viewerID, devices: value.devices, visibleUntil: receivedAt.addingTimeInterval(value.leaseSeconds))
    }
}

struct SharedDevicePeriod: Codable, Identifiable {
    var id: String
    var start: Date
    var end: Date?
    var label: String
    var title: String?
}

struct SharedDeviceDetail {
    var device: SharedDevice
    var viewerID: String
    var trend: WebTrendSnapshot
    var periods: [SharedDevicePeriod]
    var lastSampleAt: Date?
    var visibleUntil: Date
    func isVisible(viewerID: String?, at now: Date) -> Bool {
        viewerID == self.viewerID && now < visibleUntil && device.available && device.permissions.observationOnly
    }
    static func decode(_ data: Data, viewerID: String, shareID: String, receivedAt: Date = Date()) throws -> Self {
        struct Envelope: Decodable {
            var viewerID: String; var device: SharedDevice; var generatedAt: Double
            var leaseSeconds: Double; var lastSampleAt: Date?; var periods: [SharedDevicePeriod]
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let value = try decoder.decode(Envelope.self, from: data)
        guard value.viewerID == viewerID, value.device.id == shareID, value.device.available,
              value.device.permissions.observationOnly, value.generatedAt.isFinite,
              (1...20).contains(value.leaseSeconds),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let points = object["points"] as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
        return try .init(device: value.device, viewerID: viewerID,
            trend: WebTrendSnapshot(owner: viewerID, deviceID: shareID, number: value.device.deviceName,
                generatedAt: value.generatedAt, points: JSONSerialization.data(withJSONObject: points)),
            periods: value.periods, lastSampleAt: value.lastSampleAt,
            visibleUntil: receivedAt.addingTimeInterval(value.leaseSeconds))
    }
}

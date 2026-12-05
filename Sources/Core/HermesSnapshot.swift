import Foundation

struct HermesSnapshot: Codable {
    var queriedAt: Date
    var devices: [Device]
    var remotePushConfigured: Bool
    var userID: String? = nil
    struct Device: Codable {
        struct ArrivalReceipt: Codable {
            var configurationID: String
            var eventID: String
            var evidenceAt: Date
        }
        struct TemperaturePoint: Codable { var at: Date; var values: [Double?]; var segment: String }
        struct DecantCandidate: Codable, Equatable {
            var segmentID: String
            var onset: Date
            var confirmedAt: Date
            var end: Date?
            var confidence: String
            var status: String
            var likelyNewBottle: Bool
            var methodVersion: String
        }
        var deviceID: String
        var code: String
        var values: [Double?]
        var confirmedAt: Date?
        var validUntil: Date?
        var arrow: String
        var gas: GasTrend?
        var recent: [TemperaturePoint]? = nil
        var decant: DecantCandidate? = nil
        var activity: SensorActivity? = nil
        var wineRecords: [ClientWineRecord]? = nil
        var comparisonRole: String? = nil
        var deliveredReminderID: String? = nil
        var arrivalReceipt: ArrivalReceipt? = nil
        var calibrationMaintenanceUntil: Date? = nil
        var calibrationSuppressThrough: Date? = nil
        func fresh(at now: Date) -> Bool {
            guard values.count == 3, values.prefix(2).allSatisfy({ $0?.isFinite == true }),
                  let confirmedAt, confirmedAt <= now, let validUntil,
                  validUntil.timeIntervalSince(confirmedAt) <= 960,
                  validUntil > now else { return false }
            return true
        }
        var average: Double? {
            guard values.count == 3, let first = values[0], let second = values[1] else { return nil }
            return (first+second)/2
        }
    }
}

enum CalibrationAlertPolicy {
    static func maintenanceActive(bleActive: Bool, maintenanceUntil: Date?, at now: Date) -> Bool {
        bleActive || maintenanceUntil.map { $0 > now } == true
    }
    static func suppress(bleActive: Bool, maintenanceUntil: Date?, suppressThrough: Date?,
                         sampledAt: Date?, at now: Date) -> Bool {
        if maintenanceActive(bleActive: bleActive, maintenanceUntil: maintenanceUntil, at: now) {
            return true
        }
        guard let suppressThrough, let sampledAt else { return false }
        return sampledAt <= suppressThrough
    }
}

enum TemperatureSource: String { case hermes, bluetooth, unavailable }

struct DataSourcePolicy {
    static func select(cloud: HermesSnapshot.Device?, reachable: Bool, bleFresh: Bool, bleSampledAt: Date?, at now: Date,
                       bluetoothConnected: Bool = false, bluetoothAvailable: Bool = true) -> TemperatureSource {
        let local = bluetoothAvailable && bleFresh && bleSampledAt.map { $0 <= now && now.timeIntervalSince($0) < 90 } == true
        if local { return .bluetooth }
        // A broken probe on a connected device must not be hidden by cloud data.
        // Once disconnected, the cloud's original lease owns display validity;
        // its upload cadence need not outrun the final Bluetooth measurement.
        guard !(bluetoothAvailable && bluetoothConnected), cloud?.fresh(at: now) == true else { return .unavailable }
        return .hermes
    }
    static func remoteCanAlert(sampledAt: Date, lastBluetoothAt: Date?, at now: Date) -> Bool {
        sampledAt <= now && now.timeIntervalSince(sampledAt) < 90 &&
            (lastBluetoothAt.map { sampledAt > $0 } ?? true)
    }
    static func retainNewestTemperature(_ incoming: HermesSnapshot.Device,
                                        previous: HermesSnapshot.Device?, at now: Date = Date()) -> HermesSnapshot.Device {
        guard let previous, incoming.deviceID == previous.deviceID,
              let oldAt = previous.confirmedAt, oldAt <= now, let newAt = incoming.confirmedAt,
              newAt <= oldAt else { return incoming }
        var result = incoming // Current authorization, wine, and delivery receipts still apply.
        if newAt < oldAt {
            result.values = previous.values; result.confirmedAt = oldAt
            result.validUntil = previous.validUntil; result.arrow = previous.arrow
            result.recent = previous.recent
        } else if let oldUntil = previous.validUntil, let newUntil = incoming.validUntil {
            // A duplicate sample can shorten, but never renew, its lease.
            result.validUntil = min(oldUntil, newUntil)
        }
        return result
    }
    static func prefersReceiver(receiverAt: Date?, receiverFresh: Bool, broadcastAt: Date?, broadcastFresh: Bool) -> Bool {
        guard receiverFresh, let receiverAt else { return false }
        guard broadcastFresh, let broadcastAt else { return true }
        return receiverAt >= broadcastAt
    }
    static func maintainsRemoteActivity(hasPushToken: Bool, deviceCount: Int) -> Bool {
        hasPushToken && deviceCount > 0
    }
}

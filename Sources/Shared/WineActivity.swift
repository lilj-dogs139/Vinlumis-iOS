import ActivityKit
import Foundation

struct WineActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var temperature: Double?
        var target: Double
        var arrow: String
        var status: String
        var confirmedAt: Date?
        var decantEnd: Date?
        var fresh: Bool
        var deviceName: String? = nil
        var deviceCode: String? = nil
        var decantDevices: [DecantActivityDevice]? = nil
        var fleetDevices: [FleetActivityDevice]? = nil
        // Optional for activities created before diagnostic build 28.
        var diagnosticRevision: String? = nil
        var diagnosticSubmittedAt: Date? = nil
    }
    var sessionID: String
    var deviceName: String?
}

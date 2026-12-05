import Foundation

/// Existing per-account/device storage contract. New optional presentation
/// fields do not alter wine, timer, or measurement history on old installs.
struct SavedDeviceSession: Codable {
    let device: String?
    let session: WineSession
    var draft: Double?
    var prefersDecantPresentation: Bool? = nil
    var wineRecords: [ClientWineRecord]? = nil
    var wineUserID: String? = nil
    var wineIdentityRevoked: Bool? = nil
    var savedGas: GasTrend? = nil
    var observationHistories: [ObservationHistory]? = nil
    var observationEvents: [ObservationEvent]? = nil
    var manualUseMode: DeviceUseMode? = nil
}

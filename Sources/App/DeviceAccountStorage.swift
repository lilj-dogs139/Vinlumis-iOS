import CryptoKit
import Foundation

/// Device/session files are scoped to the currently selected account. The
/// previous unscoped files are read only for the one-time first-account import.
struct DeviceAccountStorage {
    let directory: URL
    let account: String?

    private var scope: String {
        guard let account else { return "local" }
        return SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var rosterURL: URL { directory.appendingPathComponent("devices-v2-\(scope).json") }
    func sessionURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("wine-v2-\(scope)-\(id.uuidString).json")
    }
    var legacyRosterURL: URL { directory.appendingPathComponent("devices-v1.json") }
    func legacySessionURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("wine-\(id.uuidString).json")
    }
    var legacyClaimKey: String { "vinlumis.devices-v1.claimed" }

    /// Import existing phone records into only the first account. Never copy
    /// another account's roster or wine state during later account switches.
    func importLegacyIfNeeded(defaults: UserDefaults = .standard) throws {
        guard account != nil, defaults.bool(forKey: legacyClaimKey) == false else { return }
        if FileManager.default.fileExists(atPath: rosterURL.path) {
            defaults.set(true, forKey: legacyClaimKey)
            return
        }
        let local = DeviceAccountStorage(directory: directory, account: nil)
        let sourceRoster = FileManager.default.fileExists(atPath: local.rosterURL.path)
            ? local.rosterURL : legacyRosterURL
        guard FileManager.default.fileExists(atPath: sourceRoster.path) else { return }
        let data = try Data(contentsOf: sourceRoster)
        let old = try DeviceRoster.validated(data)
        for device in old.devices {
            let localSession = local.sessionURL(device.id)
            let source = FileManager.default.fileExists(atPath: localSession.path)
                ? localSession : legacySessionURL(device.id)
            let destination = sessionURL(device.id)
            if FileManager.default.fileExists(atPath: source.path),
               !FileManager.default.fileExists(atPath: destination.path) {
                try Data(contentsOf: source).write(to: destination,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        try data.write(to: rosterURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        defaults.set(true, forKey: legacyClaimKey)
    }
}

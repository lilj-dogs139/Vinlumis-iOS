import Foundation

struct PendingDeviceRemoval: Codable, Equatable {
    let accountID: String
    let hardwareID: String
    let instanceID: String?
    let deletedAt: Double?

    init(accountID: String, hardwareID: String, instanceID: String?,
         deletedAt: Double = Date().timeIntervalSince1970) {
        self.accountID = accountID
        self.hardwareID = hardwareID
        self.instanceID = instanceID
        self.deletedAt = deletedAt
    }

    func eligibleInstance(currentID: String?, joinedAt: Double?) -> String? {
        if let instanceID { return instanceID }
        guard let currentID, let joinedAt, let deletedAt,
              joinedAt <= deletedAt else { return nil }
        return currentID
    }
}

/// An instance ID fences delayed offline requests from a later re-add.
final class PendingDeviceRemovals {
    private let url: URL
    private(set) var entries: [PendingDeviceRemoval] = []

    init(directory: URL) {
        url = directory.appendingPathComponent("pending-device-removals-v1.json")
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([PendingDeviceRemoval].self, from: data) {
            entries = saved
        }
    }

    func add(_ entry: PendingDeviceRemoval) throws {
        guard !entries.contains(entry) else { return }
        let next = entries + [entry]
        try persist(next)
        entries = next
    }

    func remove(_ entry: PendingDeviceRemoval) throws {
        let next = entries.filter { $0 != entry }
        try persist(next)
        entries = next
    }

    func contains(accountID: String, hardwareID: String) -> Bool {
        entries.contains { $0.accountID == accountID && $0.hardwareID == hardwareID }
    }

    private func persist(_ next: [PendingDeviceRemoval]) throws {
        try JSONEncoder().encode(next).write(to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

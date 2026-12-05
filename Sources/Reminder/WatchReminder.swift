import Foundation

struct WatchReminder: Codable {
    let id: String
    let deviceID: String
    let title: String
    let body: String
    let createdAt: Date
    let expiresAt: Date
    func valid(at now: Date) -> Bool {
        UUID(uuidString: id) != nil && !deviceID.isEmpty && title.count <= 120 && body.count <= 500 &&
        createdAt <= now.addingTimeInterval(1) && expiresAt > now &&
        expiresAt.timeIntervalSince(createdAt) > 0 && expiresAt.timeIntervalSince(createdAt) <= 5
    }
    var message: [String: Any] { ["arrival": (try? JSONEncoder().encode(self)) ?? Data()] }
    static func decode(_ message: [String: Any]) -> Self? {
        guard let data = message["arrival"] as? Data, data.count < 4096 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

/// Identity fence for asynchronous notification authorization/add callbacks.
/// A cancelled fallback stays cancelled even if calibration maintenance ends
/// before an older system callback returns or the same event ID is reused.
struct ReminderFallbackRegistry {
    private struct Entry: Equatable { let deviceID: String; let generation: UUID }
    private var entries: [String: Entry] = [:]
    mutating func register(id: String, deviceID: String) -> UUID {
        let generation = UUID()
        entries[id] = Entry(deviceID: deviceID, generation: generation)
        return generation
    }
    func isCurrent(id: String, deviceID: String, generation: UUID) -> Bool {
        entries[id] == Entry(deviceID: deviceID, generation: generation)
    }
    mutating func finish(id: String, deviceID: String, generation: UUID) -> Bool {
        guard isCurrent(id: id, deviceID: deviceID, generation: generation) else { return false }
        entries.removeValue(forKey: id)
        return true
    }
    mutating func cancel(deviceID: String) -> [String] {
        let ids = entries.compactMap { $0.value.deviceID == deviceID ? $0.key : nil }
        for id in ids { entries.removeValue(forKey: id) }
        return ids
    }
}

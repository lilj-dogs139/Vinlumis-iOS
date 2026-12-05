import Foundation

/// Automatic refresh may retain a subscription, but cannot undo an explicit
/// disconnect (including an identity mismatch). A user operation can resume it.
struct BluetoothMonitoringIntent {
    private(set) var requested = false
    private var suspended = false
    var allowsAutomaticConnection: Bool { !suspended }

    mutating func update(_ enabled: Bool) -> Bool {
        guard !(enabled && suspended), requested != enabled else { return false }
        requested = enabled
        return true
    }
    mutating func disconnect() { requested = false; suspended = true }
    mutating func requestConnection(userInitiated: Bool) -> Bool {
        if userInitiated { suspended = false }
        return !suspended
    }
}

enum LinkRecovery {
    enum Action: Equatable { case none, snapshot, reconnect }
    private static let snapshotDelay: TimeInterval = 60
    private static let reconnectDelay: TimeInterval = 120

    private static func baseline(readyAt: Date, confirmedAt: Date?) -> Date {
        // The receiver retains its last reading across transport disconnects.
        // A new subscription's watchdog starts when that subscription is ready.
        max(readyAt, confirmedAt ?? readyAt)
    }
    static func action(now: Date, readyAt: Date?, confirmedAt: Date?) -> Action {
        guard let readyAt else { return .none }
        let age = now.timeIntervalSince(baseline(readyAt: readyAt, confirmedAt: confirmedAt))
        if age >= reconnectDelay { return .reconnect }
        if age >= snapshotDelay { return .snapshot }
        return .none
    }
    static func nextCheck(now: Date, readyAt: Date, confirmedAt: Date?, lastProbe: Date) -> Date {
        let start = baseline(readyAt: readyAt, confirmedAt: confirmedAt)
        let snapshotAt = start.addingTimeInterval(snapshotDelay)
        let reconnectAt = start.addingTimeInterval(reconnectDelay)
        if now < snapshotAt { return snapshotAt }
        if now >= reconnectAt { return now }
        return min(reconnectAt, max(now, lastProbe.addingTimeInterval(20)))
    }
    static func delay(attempt: Int) -> Double { min(30, 2 * pow(2, Double(min(4, max(0, attempt))))) }
}

struct DiagnosticEvents: Codable {
    struct Entry: Codable { let at: Date; let event: String }
    private(set) var entries: [Entry] = []
    mutating func append(_ event: String, at: Date = Date()) {
        entries.append(Entry(at: at, event: String(event.prefix(256))))
        if entries.count > 240 { entries.removeFirst(entries.count - 240) }
    }
}

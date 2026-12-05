import Foundation

/// Schedules optional discovery and cloud refresh only. Sample freshness,
/// operation-access expiry and reminder deadlines remain independent.
enum MonitoringPowerPolicy {
    enum Scene: Equatable {
        case foreground
        case background
    }

    enum DiscoveryPurpose: Equatable {
        case none
        case addDevice
        case nearbyDevices
        case recoverKnownDevice
    }

    struct Input {
        var knownDevice: Bool
        var subscriptionHealthy: Bool
        var discoveryPurpose: DiscoveryPurpose
        /// Set once when a user/system event opens a window, never on each tick.
        var discoveryStartedAt: Date?
        var scene: Scene
        var remoteViewing: Bool
        var lastNonCriticalCloudQuery: Date?
        var explicitRefresh: Bool = false
        /// An existing system delivery may request one refresh in background.
        /// This flag does not authorize creating a recurring background timer.
        var systemRefreshEvent: Bool = false
        var now: Date
    }

    struct Decision: Equatable {
        var shouldScan: Bool
        var scanDeadline: Date?
        var shouldQuery: Bool
        /// Nil in background: the caller must not schedule a periodic poll.
        var nextCloudQuery: Date?
    }

    static let discoveryWindow: TimeInterval = 25
    static let localCloudInterval: TimeInterval = 180
    static let remoteCloudInterval: TimeInterval = 30

    static func evaluate(_ input: Input) -> Decision {
        var scanDeadline: Date?
        let recoveryNeeded = input.knownDevice && !input.subscriptionHealthy
        let discoveryAllowed: Bool
        switch input.discoveryPurpose {
        case .none:
            discoveryAllowed = false
        case .addDevice, .nearbyDevices:
            // Explicit foreground discovery may look for a second device while
            // the first device already has a healthy subscription.
            discoveryAllowed = input.scene == .foreground
        case .recoverKnownDevice:
            discoveryAllowed = recoveryNeeded
        }
        if discoveryAllowed, let start = input.discoveryStartedAt,
           start.timeIntervalSinceReferenceDate.isFinite,
           input.now.timeIntervalSinceReferenceDate.isFinite,
           start <= input.now {
            let deadline = start.addingTimeInterval(discoveryWindow)
            if input.now < deadline { scanDeadline = deadline }
        }

        if input.scene == .background {
            return Decision(shouldScan: scanDeadline != nil,
                            scanDeadline: scanDeadline,
                            shouldQuery: input.explicitRefresh || input.systemRefreshEvent,
                            nextCloudQuery: nil)
        }
        let interval = input.remoteViewing && !input.subscriptionHealthy
            ? remoteCloudInterval : localCloudInterval
        let lastQuery = input.lastNonCriticalCloudQuery
        let next: Date
        if let lastQuery, lastQuery.timeIntervalSinceReferenceDate.isFinite,
           lastQuery <= input.now {
            next = lastQuery.addingTimeInterval(interval)
        } else {
            // First use or a wall-clock reversal must not defer a useful read
            // indefinitely using a timestamp that is now in the future.
            next = input.now
        }
        return Decision(shouldScan: scanDeadline != nil,
                        scanDeadline: scanDeadline,
                        shouldQuery: input.explicitRefresh || input.systemRefreshEvent || input.now >= next,
                        nextCloudQuery: next)
    }
}

/// Chooses the next real per-device deadline. The caller runs once at this
/// date and re-evaluates from current state; it never creates a fixed tick.
enum DeviceMaintenancePolicy {
    struct Decision: Equatable {
        var due: Bool
        var handledThrough: Date?
        var nextDeadline: Date?
    }

    static func evaluate(now: Date, deadlines: [Date?],
                         previouslyHandledThrough: Date? = nil) -> Decision {
        let valid = deadlines.compactMap { $0 }.filter {
            $0.timeIntervalSinceReferenceDate.isFinite
        }
        let due = valid.filter { deadline in
            guard deadline <= now else { return false }
            guard let handled = previouslyHandledThrough else { return true }
            return deadline > handled
        }.max()
        return Decision(due: due != nil, handledThrough: due,
                        nextDeadline: valid.filter { $0 > now }.min())
    }

    static func nextDeadline(now: Date, freshness: [Date?], decant: Date?,
                             link: Date?, backup: Date?) -> Date? {
        evaluate(now: now, deadlines: freshness + [decant, link, backup])
            .nextDeadline
    }
}

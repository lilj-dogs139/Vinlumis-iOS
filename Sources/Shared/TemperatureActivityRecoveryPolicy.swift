import Foundation

enum TemperatureActivityRecoveryPolicy {
    struct StartTokens {
        private(set) var selected: Data?
        private(set) var stream: Data?
        private var lastCurrent: Data?
        private var previousSelection: Data?
        private var streamIsCurrent = false

        mutating func observe(current: Data?, event: Data? = nil) {
            let before = selected
            if let event {
                stream = event
                // A changed property supersedes a delayed stream emission.
                // An advancing stream can also precede the property update.
                if let current, current != event,
                   current != lastCurrent || event == previousSelection {
                    selected = current
                    streamIsCurrent = false
                } else {
                    selected = event
                    streamIsCurrent = true
                }
            } else if let current, current != lastCurrent || selected == nil {
                selected = current
                streamIsCurrent = stream == current
            } else if current == nil {
                selected = streamIsCurrent ? stream : nil
            }
            if before != selected { previousSelection = before }
            lastCurrent = current
        }
    }

    struct Sample {
        let fleet, activity, lease: String
        let at: Date

        func matches(fleet: String, activity: String?, lease: String?, deadline: Date, now: Date) -> Bool {
            self.fleet == fleet && self.activity == activity && self.lease == lease &&
                deadline != .distantPast && at > deadline && (0...30).contains(now.timeIntervalSince(at))
        }
    }

    static func mayAttempt(token: Data, previous: Data?, now: Date, attemptedAt: Date, retryAfter: Date) -> Bool {
        token != previous || (now >= retryAfter && now.timeIntervalSince(attemptedAt) >= 5)
    }

    static func survivor(liveIDs: [String], preferred: [String?]) -> String? {
        preferred.compactMap { $0 }.first(where: liveIDs.contains) ?? liveIDs.min()
    }

    static func rows<Row>(for generation: String, isCurrent: (String) -> Bool, read: () -> [Row]) -> [Row] {
        guard isCurrent(generation) else { return [] }
        let rows = read()
        return isCurrent(generation) ? rows : []
    }

    enum Disposition: String {
        case disarm
        case verifyServerExpiry
        case localExpiry
    }

    static func dismissal(localExpiry: Bool, deadline: Date, now: Date) -> Disposition {
        if localExpiry { return .localExpiry }
        guard deadline != .distantPast, now >= deadline else { return .disarm }
        // ActivityKit can report dismissed with the previous revision or staleDate
        // when the final APNs end races the phone's deadline callback.
        return .verifyServerExpiry
    }

    static func endingEmptyFleet(localExpiry: Bool, deadline: Date, now: Date, isLive: Bool) -> Disposition {
        let disposition = dismissal(localExpiry: localExpiry, deadline: deadline, now: now)
        if disposition == .verifyServerExpiry && isLive { return .localExpiry }
        return disposition
    }
}

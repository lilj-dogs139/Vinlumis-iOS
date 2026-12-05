import Foundation

@main struct RecoveryChecks {
    static func main() {
        typealias Policy = TemperatureActivityRecoveryPolicy
        let a = Data([1]), b = Data([2]), c = Data([3])
        var tokens = Policy.StartTokens()
        tokens.observe(current: a)
        tokens.observe(current: a, event: a)
        tokens.observe(current: b)  // Property changed before the queued stream emission.
        tokens.observe(current: b, event: a)
        precondition(tokens.selected == b)
        var unavailable = tokens
        unavailable.observe(current: nil)
        precondition(unavailable.selected == nil)  // Never resurrect stream A after the property superseded it.
        tokens.observe(current: b, event: b)
        tokens.observe(current: b, event: c)  // Stream changed first.
        tokens.observe(current: b)
        precondition(tokens.selected == c)
        tokens.observe(current: c)
        precondition(tokens.selected == c)
        var missing = Policy.StartTokens()
        missing.observe(current: nil)
        precondition(missing.selected == nil)
        missing.observe(current: nil, event: c)
        precondition(missing.selected == c)
        let now = Date()
        precondition(!Policy.mayAttempt(token: a, previous: a, now: now, attemptedAt: now, retryAfter: now.addingTimeInterval(60)))
        precondition(Policy.mayAttempt(token: b, previous: a, now: now, attemptedAt: now, retryAfter: now.addingTimeInterval(60)))
        let local = Policy.Sample(fleet: "owner", activity: "predecessor", lease: "lease", at: now)
        let scope = (activity: "predecessor", lease: "lease", deadline: now.addingTimeInterval(-10))
        precondition(local.matches(fleet: "owner", activity: scope.activity, lease: scope.lease, deadline: scope.deadline, now: now))
        precondition(!local.matches(fleet: "owner", activity: scope.activity, lease: scope.lease, deadline: scope.deadline, now: now.addingTimeInterval(31)))
        precondition(!local.matches(fleet: "other", activity: scope.activity, lease: scope.lease, deadline: scope.deadline, now: now))
        precondition(!local.matches(fleet: "owner", activity: nil, lease: nil, deadline: scope.deadline, now: now))
        precondition(Policy.survivor(liveIDs: ["B", "A"], preferred: ["B", "A", "A"]) == "B")
        precondition(Policy.survivor(liveIDs: ["A"], preferred: ["expired", "retired", nil]) == "A")
        precondition(Policy.survivor(liveIDs: ["B", "A"], preferred: [nil, nil, nil]) == "A")
        precondition(Policy.survivor(liveIDs: [], preferred: ["retired"]) == nil)
        var owner = "current"
        let first: [Int] = Policy.rows(for: "foreign", isCurrent: { $0 == owner }) { fatalError("foreign cache read") }
        precondition(first.isEmpty)
        precondition(Policy.rows(for: owner, isCurrent: { $0 == owner }, read: { ["VIN01", "03"] }) == ["VIN01", "03"])
        let switched = Policy.rows(for: owner, isCurrent: { $0 == owner }) { owner = "next"; return ["VIN01"] }
        precondition(switched.isEmpty)
        // Mini: deadline 21:56:03.501, stale at :04.414, the local deadline
        // operation at :04.417 found no live activity, dismissed at :04.423.
        // The next real VIN01 frame arrived at :33.534 without opening the app.
        let lastMinute = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = lastMinute.addingTimeInterval(3.501)
        let stale = lastMinute.addingTimeInterval(4.414)
        let localTick = lastMinute.addingTimeInterval(4.417)
        let dismissed = lastMinute.addingTimeInterval(4.423)
        let nextSample = lastMinute.addingTimeInterval(33.534)
        precondition(deadline < stale && stale < localTick && localTick < dismissed && dismissed < nextSample)
        let noLocalEnd = Policy.endingEmptyFleet(localExpiry: false, deadline: deadline, now: localTick, isLive: false)
        precondition(noLocalEnd == .verifyServerExpiry)
        let decision = Policy.dismissal(localExpiry: noLocalEnd == .localExpiry, deadline: deadline, now: dismissed)
        precondition(decision == .verifyServerExpiry)
        // A plain dismissal after the cutoff cannot certify a local automatic end.
        precondition(Policy.dismissal(localExpiry: false, deadline: deadline, now: nextSample) == .verifyServerExpiry)
        let before = deadline.addingTimeInterval(-0.001)
        precondition(Policy.dismissal(localExpiry: false, deadline: deadline, now: before) == .disarm)
        precondition(Policy.dismissal(localExpiry: false, deadline: .distantPast, now: dismissed) == .disarm)
        precondition(Policy.endingEmptyFleet(localExpiry: false, deadline: deadline, now: before, isLive: true) == .disarm)
        precondition(Policy.endingEmptyFleet(localExpiry: false, deadline: deadline, now: localTick, isLive: true) == .localExpiry)
        precondition(Policy.dismissal(localExpiry: true, deadline: deadline, now: dismissed) == .localExpiry)
        print("Mini deadline/dismissed/VIN01 replay, pre-deadline swipe, server-only expiry, local end and account isolation checks passed.")
    }
}

import Foundation

enum AutomaticRegistrationPolicy {
    static func canAttempt(connected: Bool, supportsProof: Bool, authenticated: Bool,
                           registered: Bool, inFlight: Bool, retryAfter: Date?, now: Date) -> Bool {
        connected && supportsProof && authenticated && !registered && !inFlight &&
            (retryAfter.map { $0 <= now } ?? true)
    }
}

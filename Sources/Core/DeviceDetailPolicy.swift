import Foundation

/// Hardware-dependent actions follow device readback, independently of page navigation.
enum DeviceDetailPolicy {
    enum TastingReminder: Equatable {
        case pending(Date), due(Date)
    }
    /// Existing timers remain manageable even without an active wine record.
    static func tastingReminder(end: Date?, at now: Date) -> TastingReminder? {
        guard let end else { return nil }
        return end > now ? .pending(end) : .due(end)
    }

    static func settledMode(_ state: DeviceModeState?, busy: Bool) -> DeviceUseMode? {
        guard !busy, let state, !state.isTransitionPending else { return nil }
        return state.applied
    }

    static func canStartObservation(state: DeviceModeState?, busy: Bool,
                                    calibrationActive: Bool, alreadyObserving: Bool) -> Bool {
        settledMode(state, busy: busy) == .decant && !calibrationActive && !alreadyObserving
    }

    static func requiresObservationEnd(target: DeviceUseMode, observing: Bool) -> Bool {
        observing && target != .decant
    }

    struct ObservationIdentity: Equatable {
        let recordID: String
        let revision: Int
        let owner: String?
    }

    static func canEndObservation(approved: ObservationIdentity?, current: ObservationIdentity?,
                                  observing: Bool) -> Bool {
        observing && approved != nil && approved == current
    }
}

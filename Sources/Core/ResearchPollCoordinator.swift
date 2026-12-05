import Foundation

struct ResearchPollCoordinator {
    enum Decision: Equatable {
        case run(UInt64)
        case wait(Date)
    }

    private(set) var due: Date?
    private var generation: UInt64 = 0

    mutating func saved() {
        generation &+= 1
        due = nil
    }

    mutating func begin(at now: Date) -> Decision {
        if let due, now < due { return .wait(due) }
        due = nil
        return .run(generation)
    }

    mutating func completed(token: UInt64, next: Date?, at now: Date) -> Date? {
        guard token == generation else {
            due = nil
            return now
        }
        due = next
        return next
    }
}

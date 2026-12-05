import Foundation

struct ResearchRetry {
    private struct State { var due: Date; var failures: Int; var fallback: Bool }
    private var states: [String: State] = [:]
    func allowed(_ device: String, at now: Date) -> Bool { now >= (states[device]?.due ?? .distantPast) }
    func nextDue(for devices: Set<String>, at now: Date) -> Date? {
        devices.map { states[$0]?.due ?? now }.min()
    }
    func host(_ device: String) -> String { states[device]?.fallback == true ? "aivo2.19.md" : "aivo.19.md" }
    mutating func failed(_ device: String, at now: Date) {
        let count = min((states[device]?.failures ?? 0) + 1, 4)
        states[device] = State(due: now.addingTimeInterval([60.0,120,300,600][count-1]), failures: count,
                              fallback: !(states[device]?.fallback ?? false))
    }
    mutating func succeeded(_ device: String, at now: Date) {
        states[device] = State(due: now.addingTimeInterval(300), failures: 0, fallback: false)
    }
}

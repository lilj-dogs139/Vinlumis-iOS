import Foundation

struct ClientWineRecord: Codable, Equatable {
    var recordID: String = UUID().uuidString.lowercased()
    var revision = 1
    var deviceID: String
    var wine: WineIdentity
    var source: String
    var onset: Date
    var confirmedAt: Date?
    var endedAt: Date?
    var owner: String?
    var syncedRevision: Int?

    var pending: Bool { syncedRevision != revision }
    mutating func updateWine(_ value: WineIdentity) {
        guard endedAt == nil, !value.cleaned().isEmpty else { return }
        var cleaned = value.cleaned()
        cleaned.observedStart = wine.observedStart ?? onset
        wine = cleaned; source = cleaned.source; revision += 1
    }
    static func applying(_ records: [Self], to evidence: SensorActivity, deviceID: String?, userID: String?, at now: Date) -> SensorActivity {
        guard let deviceID, let userID,
              let record = records.filter({ $0.deviceID == deviceID && $0.owner == userID && $0.confirmedAt != nil && $0.onset <= now })
                .max(by: { $0.onset < $1.onset }) else { return evidence }
        var state = evidence
        state.decantSource = "user"
        state.decantUntil = nil
        state.decantAt = record.onset
        state.decant = record.endedAt.map { $0 <= now } == true ? "none" : "confirmed"
        return state
    }
    mutating func confirm(at date: Date) {
        guard confirmedAt == nil, endedAt == nil else { return }
        onset = date; confirmedAt = date; revision += 1
    }
    mutating func end(at date: Date) {
        guard confirmedAt != nil, endedAt == nil else { return }
        endedAt = date; revision += 1
    }
    mutating func acknowledge(revision sent: Int, userID: String) {
        guard owner == userID, revision == sent else { return }
        syncedRevision = sent
    }
}

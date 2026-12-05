import Foundation

/// Assembles only frames with the same stable hardware ID, sample sequence,
/// and device sampling time. Replayed frames do not renew sampling freshness.
struct BroadcastReceiver {
    /// Published probe pair is independent of the next fragmented sample being
    /// assembled. Ambient/state pages cannot erase or renew this pair.
    struct ProbeSample {
        let sequence: UInt32
        let values: [Double?]
        var confirmedAt: Date
        var validUntil: Date
        var average: Double? {
            guard let first = values[0], let second = values[1] else { return nil }
            return (first + second) / 2
        }
        func fresh(at now: Date) -> Bool {
            average != nil && confirmedAt <= now && now < validUntil
        }
    }
    private(set) var probes: ProbeSample?
    private var sampleDeadline: Date?
    private(set) var hardwareID: String?
    private(set) var bootID: UInt32?
    private var retiredBootIDs: Set<UInt32> = []
    private(set) var sequence: UInt32?
    private(set) var sampledMS: UInt32?
    private(set) var values: [Double?] = [nil, nil, nil]
    private(set) var gasResponse: Double?
    private(set) var confirmedAt: Date?
    private(set) var validUntil: Date?
    private(set) var activeConnections: Int?
    private(set) var operationLocked: Bool?

    var average: Double? {
        guard let first = values[0], let second = values[1] else { return nil }
        return (first + second) / 2
    }

    func fresh(at now: Date) -> Bool {
        guard values.contains(where: { $0 != nil }), let validUntil else { return false }
        return now < validUntil
    }

    @discardableResult mutating func accept(_ frame: BroadcastFrame, at now: Date) -> Bool {
        if let hardwareID, hardwareID != frame.hardwareID { return false }
        let changedSample: Bool
        if let bootID, bootID != frame.bootID {
            guard !retiredBootIDs.contains(frame.bootID) else { return false }
            retiredBootIDs.insert(bootID)
            changedSample = true
        } else if let sequence {
            let distance = frame.sequence &- sequence
            if distance == 0 {
                guard frame.sampledMS == sampledMS else { return false }
                changedSample = false
            } else {
                guard distance < 0x80000000 else { return false }
                changedSample = true
            }
        } else { changedSample = true }
        if changedSample {
            if bootID != frame.bootID {
                activeConnections = nil; operationLocked = nil; probes = nil
            }
            hardwareID = frame.hardwareID
            bootID = frame.bootID
            sequence = frame.sequence
            sampledMS = frame.sampledMS
            values = [nil, nil, nil]
            gasResponse = nil
            confirmedAt = nil
            validUntil = nil
            sampleDeadline = now.addingTimeInterval(90)
        }
        switch frame.kind {
        case .probes:
            let next = [frame.valueA.map { Double($0) / 100 }, frame.valueB.map { Double($0) / 100 }]
            guard changedSample || probes?.sequence != frame.sequence || values[0] != next[0] || values[1] != next[1] else { return false }
            values[0] = next[0]; values[1] = next[1]
            if confirmedAt == nil && next.contains(where: { $0 != nil }) {
                confirmedAt = now; validUntil = now.addingTimeInterval(90)
            }
            // An explicit invalid probe replaces the old pair immediately;
            // merely waiting for this page does not.
            let firstReceipt = min(probes?.sequence == frame.sequence ? probes!.confirmedAt : now,
                                   (sampleDeadline ?? now.addingTimeInterval(90)).addingTimeInterval(-90))
            probes = ProbeSample(sequence: frame.sequence, values: next,
                confirmedAt: firstReceipt,
                validUntil: min(firstReceipt.addingTimeInterval(90), sampleDeadline ?? now))
        case .ambientGas:
            let nextAmbient = frame.valueA.map { Double($0) / 100 }
            let nextGas = frame.valueB.map { Double($0) / 1000 }
            guard changedSample || values[2] != nextAmbient || gasResponse != nextGas else { return false }
            values[2] = nextAmbient; gasResponse = nextGas
            if confirmedAt == nil && (nextAmbient != nil || nextGas != nil) {
                confirmedAt = now; validUntil = now.addingTimeInterval(90)
            }
        case .state:
            let statusChanged = activeConnections != frame.activeConnections || operationLocked != frame.operationLocked
            activeConnections = frame.activeConnections; operationLocked = frame.operationLocked
            // A state beacon carries the age of the latest sample in seconds.
            // It can shorten, but never extend, that sample's original lease.
            guard let age = frame.valueA, age >= 0 else { return changedSample || statusChanged }
            let byAge = now.addingTimeInterval(90 - Double(age))
            let oldDeadline = sampleDeadline
            sampleDeadline = min(sampleDeadline ?? byAge, byAge)
            if let validUntil { self.validUntil = min(validUntil, byAge) }
            if probes?.sequence == frame.sequence {
                probes!.validUntil = min(probes!.validUntil, byAge)
                probes!.confirmedAt = min(probes!.confirmedAt, byAge.addingTimeInterval(-90))
            }
            return changedSample || oldDeadline != sampleDeadline || statusChanged
        }
        return true
    }
}

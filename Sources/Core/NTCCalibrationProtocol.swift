import Foundation

enum NTCCalibrationChannel: Int, CaseIterable, Identifiable {
    case probe1 = 0, probe2 = 1, ambient = 2
    var id: Int { rawValue }
    var bit: UInt8 { 1 << UInt8(rawValue) }
    var label: String {
        switch self { case .probe1: return "P1"; case .probe2: return "P2"; case .ambient: return "环境" }
    }
}

struct NTCCalibrationPoint: Equatable {
    let referenceMilliC: Int32
    let rawMilliC: Int32
}

struct NTCCalibrationComparison: Equatable {
    enum Phase: UInt8 { case idle, measuring, frozen, timeout, cancelled, bound }
    let phase: Phase
    let point: Int
    let count: Int
    let id: UInt32
    let generation: UInt32
    let bootID: UInt32
    let rawMeansMilliC: [Int32]
    let effectiveMeansMilliC: [Int32]
    let remainingMilliseconds: UInt32
}

enum NTCCalibrationComparisonTiming {
    static let maximumSeconds: TimeInterval = 30
    static func remainingBudget(deadline: TimeInterval, now: TimeInterval) -> UInt32? {
        let milliseconds = (deadline - now) * 1000
        guard milliseconds.isFinite, milliseconds >= 1 else { return nil }
        return UInt32(min(milliseconds, maximumSeconds * 1000))
    }
}

struct NTCCalibrationAttempt: Equatable {
    let generation: UInt64
    let deadline: TimeInterval
}

// One user tap owns preparation AND START. Revocation is independent of a BLE
// request ID, which may not exist yet while mode/access preparation is pending.
struct NTCCalibrationAttemptGate {
    private(set) var generation: UInt64 = 0
    private(set) var active: NTCCalibrationAttempt?
    private(set) var dispatchedRoundID: UInt32?

    mutating func begin(deadline: TimeInterval, now: TimeInterval) -> NTCCalibrationAttempt? {
        guard NTCCalibrationComparisonTiming.remainingBudget(deadline: deadline, now: now) != nil else { return nil }
        generation &+= 1
        let attempt = NTCCalibrationAttempt(generation: generation, deadline: deadline)
        active = attempt; dispatchedRoundID = nil
        return attempt
    }
    func remainingBudget(for attempt: NTCCalibrationAttempt, now: TimeInterval) -> UInt32? {
        guard active == attempt else { return nil }
        return NTCCalibrationComparisonTiming.remainingBudget(deadline: attempt.deadline, now: now)
    }
    @discardableResult mutating func revoke(_ attempt: NTCCalibrationAttempt) -> Bool {
        guard active == attempt else { return false }
        active = nil
        return true
    }
    // Called at the actual transport boundary, not when queuing or granting access.
    mutating func admitTransport(_ command: NTCCalibrationCommand, attempt: NTCCalibrationAttempt,
                                now: TimeInterval) -> Bool {
        guard remainingBudget(for: attempt, now: now) != nil else { return false }
        if command.opcode == .roundStart { dispatchedRoundID = command.requestID }
        return true
    }
}

struct NTCCalibrationStatus: Equatable {
    static let version: UInt8 = 2
    static let byteCount = 170
    static let channelCount = 3
    static let windowCount = 5

    let generation: UInt32
    let draftSessionID: UInt32
    let lastRequestID: UInt32
    let lastError: Int16
    let lastOpcode: UInt8
    let activePointMasks: [UInt8]
    let draftPointMasks: [UInt8]
    let historyCounts: [UInt8]
    let stabilitySpansMilliC: [UInt16]
    let slopesPermille: [Int16]
    let rawTemperaturesMilliC: [Int32]
    let effectiveTemperaturesMilliC: [Int32]
    let activePoints: [[NTCCalibrationPoint]]
    let draftPoints: [[NTCCalibrationPoint]]
    let sessionToken: UInt32
    let sessionRemainingSeconds: UInt16
    let sessionActive: Bool
    let sessionOwned: Bool
    let hasActiveCalibration: Bool
    let hasDraft: Bool
    let readyToCommit: Bool
    let commandPending: Bool
    let comparison: NTCCalibrationComparison?
    let validChannelMask: UInt8
    let sampleAgeMilliseconds: UInt32?

    init?(_ data: Data) {
        let b = [UInt8](data)
        guard (b.count == Self.byteCount && b[0] == Self.version) ||
                (b.count == 216 && b[0] == 3) else { return nil }
        guard
              b[1] & ~0x0f == 0, b[2] == Self.channelCount,
              b[3] == Self.windowCount, b[19] == 0, b[29] == 0,
              b[169] == 0, b[168] & ~0x03 == 0 else { return nil }
        let activeMasks = Array(b[20..<23])
        let draftMasks = Array(b[23..<26])
        let histories = Array(b[26..<29])
        guard activeMasks.allSatisfy({ $0 & ~0x03 == 0 }),
              draftMasks.allSatisfy({ $0 & ~0x03 == 0 }),
              histories.allSatisfy({ $0 <= Self.windowCount }) else { return nil }

        generation = Self.u32(b, 4)
        draftSessionID = Self.u32(b, 8)
        lastRequestID = Self.u32(b, 12)
        lastError = Int16(bitPattern: Self.u16(b, 16))
        lastOpcode = b[18]
        activePointMasks = activeMasks
        draftPointMasks = draftMasks
        historyCounts = histories
        stabilitySpansMilliC = stride(from: 30, to: 36, by: 2).map { Self.u16(b, $0) }
        slopesPermille = stride(from: 36, to: 42, by: 2).map { Int16(bitPattern: Self.u16(b, $0)) }
        rawTemperaturesMilliC = stride(from: 42, to: 54, by: 4).map { Int32(bitPattern: Self.u32(b, $0)) }
        effectiveTemperaturesMilliC = stride(from: 54, to: 66, by: 4).map { Int32(bitPattern: Self.u32(b, $0)) }
        activePoints = Self.points(b, offset: 66)
        draftPoints = Self.points(b, offset: 114)
        sessionToken = Self.u32(b, 162)
        sessionRemainingSeconds = Self.u16(b, 166)
        sessionActive = b[168] & 1 != 0
        sessionOwned = b[168] & 2 != 0
        hasActiveCalibration = b[1] & 1 != 0
        hasDraft = b[1] & 2 != 0
        readyToCommit = b[1] & 4 != 0
        commandPending = b[1] & 8 != 0
        if b[0] == 3 {
            guard b[170] & ~7 == 0, b[171] == 0, b[183] == 0,
                  let phase = NTCCalibrationComparison.Phase(rawValue: b[180]),
                  b[181] < 2, b[182] <= 5 else { return nil }
            let raw = [Int32(bitPattern: Self.u32(b, 196)), Int32(bitPattern: Self.u32(b, 200))]
            let effective = [Int32(bitPattern: Self.u32(b, 204)), Int32(bitPattern: Self.u32(b, 208))]
            let roundID = Self.u32(b, 184), remaining = Self.u32(b, 212)
            guard Self.validTemperatures(raw), Self.validTemperatures(effective), remaining <= 30_000,
                  phase == .idle || roundID != 0,
                  (phase != .frozen && phase != .bound) || b[182] == 5 else { return nil }
            comparison = .init(phase: phase, point: Int(b[181]), count: Int(b[182]), id: roundID,
                generation: Self.u32(b, 188), bootID: Self.u32(b, 192),
                rawMeansMilliC: raw, effectiveMeansMilliC: effective, remainingMilliseconds: remaining)
            validChannelMask = b[170]
            sampleAgeMilliseconds = Self.u32(b, 172)
        } else {
            comparison = nil; validChannelMask = 0; sampleAgeMilliseconds = nil
        }
        guard (!sessionOwned || sessionActive),
              sessionOwned ? sessionToken != 0 && sessionRemainingSeconds > 0 : sessionToken == 0,
              (!hasDraft || draftSessionID != 0),
              Self.validTemperatures(rawTemperaturesMilliC),
              Self.validTemperatures(effectiveTemperaturesMilliC) else { return nil }
    }

    func isStable(_ channel: NTCCalibrationChannel) -> Bool {
        historyCounts[channel.rawValue] == Self.windowCount &&
            stabilitySpansMilliC[channel.rawValue] <= 300
    }

    func recordedEffectiveTemperature(channel: NTCCalibrationChannel, point index: Int) -> Double {
        if let round = comparison, round.point == index, round.phase == .bound {
            return Double(round.effectiveMeansMilliC[channel.rawValue]) / 1000
        }
        guard let recorded = point(channel, index: index, draft: true) else { return .nan }
        guard let first = point(channel, index: 0, draft: false),
              let second = point(channel, index: 1, draft: false), first.rawMilliC != second.rawMilliC else {
            return Double(recorded.rawMilliC) / 1000
        }
        let corrected = Double(first.referenceMilliC) + Double(Int64(recorded.rawMilliC) - Int64(first.rawMilliC)) *
            Double(Int64(second.referenceMilliC) - Int64(first.referenceMilliC)) /
            Double(Int64(second.rawMilliC) - Int64(first.rawMilliC))
        return corrected.rounded() / 1000
    }

    func point(_ channel: NTCCalibrationChannel, index: Int, draft: Bool) -> NTCCalibrationPoint? {
        guard (0..<2).contains(index) else { return nil }
        let masks = draft ? draftPointMasks : activePointMasks
        guard masks[channel.rawValue] & UInt8(1 << index) != 0 else { return nil }
        return (draft ? draftPoints : activePoints)[channel.rawValue][index]
    }

    private static func validTemperatures(_ values: [Int32]) -> Bool {
        values.allSatisfy { (-40_000...125_000).contains($0) }
    }
    private static func points(_ b: [UInt8], offset: Int) -> [[NTCCalibrationPoint]] {
        (0..<channelCount).map { channel in
            (0..<2).map { point in
                let at = offset + (channel * 2 + point) * 8
                return NTCCalibrationPoint(referenceMilliC: Int32(bitPattern: u32(b, at)),
                                           rawMilliC: Int32(bitPattern: u32(b, at + 4)))
            }
        }
    }
    private static func u16(_ b: [UInt8], _ at: Int) -> UInt16 {
        UInt16(b[at]) | UInt16(b[at + 1]) << 8
    }
    private static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 |
            UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }
}

struct NTCCalibrationCommand: Equatable {
    var requiresMeasurementAttempt: Bool { opcode == .begin || opcode == .beginNew || opcode == .roundStart }
    enum Opcode: UInt8 { case begin = 1, beginNew = 2, capture = 3, commit = 4, abort = 5,
        roundStart = 7, roundBind = 8, roundCancel = 9 }
    static let confirmation: UInt32 = 0x4e544343
    let opcode: Opcode
    let channelMask: UInt8
    let pointIndex: UInt8
    let referenceMilliC: Int32
    let requestID: UInt32
    let expectedGeneration: UInt32
    let sessionToken: UInt32
    var protocolVersion: UInt8 = 2
    var comparisonID: UInt32 = 0

    var data: Data {
        var bytes = [UInt8](repeating: 0, count: 24)
        bytes[0] = protocolVersion; bytes[1] = opcode.rawValue
        bytes[2] = channelMask; bytes[3] = pointIndex
        Self.put(UInt32(bitPattern: referenceMilliC), into: &bytes, at: 4)
        Self.put(requestID, into: &bytes, at: 8)
        if opcode == .beginNew || opcode == .commit {
            Self.put(Self.confirmation, into: &bytes, at: 12)
        }
        if opcode == .roundBind || opcode == .roundCancel { Self.put(comparisonID, into: &bytes, at: 12) }
        Self.put(expectedGeneration, into: &bytes, at: 16)
        Self.put(sessionToken, into: &bytes, at: 20)
        return Data(bytes)
    }

    static func begin(status: NTCCalibrationStatus, replace: Bool,
                      requestID: UInt32, sessionToken: UInt32) -> Self? {
        guard requestID != 0, sessionToken != 0 else { return nil }
        return .init(opcode: replace ? .beginNew : .begin, channelMask: 0,
                     pointIndex: 0, referenceMilliC: 0, requestID: requestID,
                     expectedGeneration: status.generation, sessionToken: sessionToken,
                     protocolVersion: status.comparison == nil ? 2 : 3)
    }
    static func capture(status: NTCCalibrationStatus, point: Int,
                        referenceCelsius: Double, requestID: UInt32) -> Self? {
        let scaled = referenceCelsius * 1000
        guard status.sessionOwned, status.sessionToken != 0, requestID != 0,
              (0..<2).contains(point), scaled.isFinite,
              scaled.rounded() >= -40_000, scaled.rounded() <= 125_000 else { return nil }
        return .init(opcode: .capture,
                     channelMask: NTCCalibrationChannel.probe1.bit | NTCCalibrationChannel.probe2.bit,
                     pointIndex: UInt8(point), referenceMilliC: Int32(scaled.rounded()),
                     requestID: requestID, expectedGeneration: status.generation,
                     sessionToken: status.sessionToken)
    }
    static func finish(status: NTCCalibrationStatus, commit: Bool,
                       requestID: UInt32) -> Self? {
        guard status.sessionOwned, status.sessionToken != 0, requestID != 0 else { return nil }
        let probes = NTCCalibrationChannel.probe1.bit | NTCCalibrationChannel.probe2.bit
        return .init(opcode: commit ? .commit : .abort, channelMask: commit ? probes : 0,
                     pointIndex: 0, referenceMilliC: 0, requestID: requestID,
                     expectedGeneration: status.generation, sessionToken: status.sessionToken,
                     protocolVersion: status.comparison == nil ? 2 : 3)
    }
    static func startComparison(status: NTCCalibrationStatus, point: Int,
                                budgetMilliseconds: UInt32, requestID: UInt32) -> Self? {
        guard status.comparison != nil, status.sessionOwned, status.hasDraft,
              (0..<2).contains(point), (1...30_000).contains(budgetMilliseconds), requestID != 0 else { return nil }
        return .init(opcode: .roundStart, channelMask: 3, pointIndex: UInt8(point),
            referenceMilliC: Int32(budgetMilliseconds), requestID: requestID,
            expectedGeneration: status.generation, sessionToken: status.sessionToken, protocolVersion: 3)
    }
    static func bindComparison(status: NTCCalibrationStatus, referenceCelsius: Double,
                               requestID: UInt32) -> Self? {
        guard let round = status.comparison, round.phase == .frozen,
              round.generation == status.generation, status.sessionOwned,
              requestID != 0, referenceCelsius.isFinite,
              (-40...125).contains(referenceCelsius) else { return nil }
        if round.point == 1 {
            guard let first = status.point(.probe1, index: 0, draft: true),
                  Double(first.referenceMilliC) / 1000 - referenceCelsius >= 10 - 0.000_000_1 else { return nil }
        }
        return .init(opcode: .roundBind, channelMask: 3, pointIndex: UInt8(round.point),
            referenceMilliC: Int32((referenceCelsius * 1000).rounded()), requestID: requestID,
            expectedGeneration: status.generation, sessionToken: status.sessionToken,
            protocolVersion: 3, comparisonID: round.id)
    }
    static func cancelComparison(status: NTCCalibrationStatus, comparisonID: UInt32,
                                 requestID: UInt32) -> Self? {
        guard status.comparison != nil, status.sessionOwned, comparisonID != 0, requestID != 0 else { return nil }
        return .init(opcode: .roundCancel, channelMask: 0, pointIndex: 0, referenceMilliC: 0,
            requestID: requestID, expectedGeneration: status.generation,
            sessionToken: status.sessionToken, protocolVersion: 3, comparisonID: comparisonID)
    }
    private static func put(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
        for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
    }
}

enum NTCCalibrationConfirmation {
    enum Result: Equatable { case poll, complete, conflict, rejected(Int16), fail }
    static func evaluate(_ status: NTCCalibrationStatus, command: NTCCalibrationCommand,
                         deadlineExpired: Bool) -> Result {
        if status.lastRequestID != command.requestID || status.lastOpcode != command.opcode.rawValue {
            if status.generation != command.expectedGeneration { return .conflict }
            return deadlineExpired ? .fail : .poll
        }
        if status.commandPending { return deadlineExpired ? .fail : .poll }
        if status.lastError != 0 { return .rejected(status.lastError) }
        switch command.opcode {
        case .begin:
            guard status.sessionOwned, status.sessionToken == command.sessionToken,
                  status.generation == command.expectedGeneration ||
                    status.generation == command.expectedGeneration &+ 1 else { return .conflict }
        case .beginNew:
            guard status.sessionOwned, status.sessionToken == command.sessionToken,
                  status.generation == command.expectedGeneration &+ 1 else { return .conflict }
        case .capture, .roundBind:
            guard status.sessionOwned, status.sessionToken == command.sessionToken,
                  status.generation == command.expectedGeneration &+ 1 else { return .conflict }
            if command.opcode == .roundBind {
                guard let round = status.comparison, round.phase == .bound,
                      round.id == command.comparisonID, round.point == Int(command.pointIndex),
                      round.generation == command.expectedGeneration else { return .conflict }
                for channel in [NTCCalibrationChannel.probe1, .probe2] {
                    guard let point = status.point(channel, index: Int(command.pointIndex), draft: true),
                          point.referenceMilliC == command.referenceMilliC,
                          point.rawMilliC == round.rawMeansMilliC[channel.rawValue] else { return .conflict }
                }
            }
        case .commit, .abort:
            guard !status.sessionOwned, status.generation == command.expectedGeneration &+ 1 else { return .conflict }
        case .roundStart, .roundCancel:
            guard status.sessionOwned, status.sessionToken == command.sessionToken,
                  status.generation == command.expectedGeneration,
                  let round = status.comparison,
                  round.id == (command.opcode == .roundStart ? command.requestID : command.comparisonID) else { return .conflict }
            if command.opcode == .roundCancel && round.phase != .cancelled { return .conflict }
        }
        return .complete
    }
}

enum NTCCalibrationLeasePolicy {
    static let expiryGrace: TimeInterval = 0.5
    static func deadline(now: TimeInterval, remainingSeconds: UInt16) -> TimeInterval? {
        guard remainingSeconds > 0 else { return nil }
        return now + TimeInterval(remainingSeconds) + expiryGrace
    }
    static func active(deadline: TimeInterval?, now: TimeInterval) -> Bool {
        deadline.map { now < $0 } == true
    }
    static func shouldReportOwnership(previousOwned: Bool, owned: Bool) -> Bool {
        owned || previousOwned != owned
    }
}

// Capture the user's local device intent before operation authorization can
// suspend the send. Revalidate it again at the BLE transport boundary. Cloud
// reminder maintenance is deliberately not an input to hardware write safety.
struct NTCCalibrationWriteIntent {
    let command: NTCCalibrationCommand
    private let initialStatus: NTCCalibrationStatus

    init(command: NTCCalibrationCommand, status: NTCCalibrationStatus) {
        self.command = command
        initialStatus = status
    }

    func matchesCompletedReadback(_ status: NTCCalibrationStatus) -> Bool {
        switch command.opcode {
        case .commit:
            return status.hasActiveCalibration && !status.hasDraft &&
                [NTCCalibrationChannel.probe1, .probe2].allSatisfy { channel in
                    status.activePointMasks[channel.rawValue] == 3 && (0..<2).allSatisfy { point in
                        status.point(channel, index: point, draft: false) == initialStatus.point(channel, index: point, draft: true)
                    }
                }
        case .roundBind:
            guard let initial = initialStatus.comparison, let current = status.comparison else { return false }
            return current.phase == .bound && current.id == initial.id &&
                current.generation == initial.generation && current.bootID == initial.bootID &&
                current.point == initial.point && current.rawMeansMilliC == initial.rawMeansMilliC &&
                current.effectiveMeansMilliC == initial.effectiveMeansMilliC
        default: return true
        }
    }

    func canSend(status: NTCCalibrationStatus?, modeReady: Bool,
                 ownedSessionValid: Bool) -> Bool {
        guard let status, !status.commandPending,
              status.generation == command.expectedGeneration,
              status.draftSessionID == initialStatus.draftSessionID,
              status.hasDraft == initialStatus.hasDraft,
              status.draftPointMasks == initialStatus.draftPointMasks,
              status.draftPoints == initialStatus.draftPoints,
              status.sessionActive == initialStatus.sessionActive,
              status.sessionOwned == initialStatus.sessionOwned,
              status.sessionToken == initialStatus.sessionToken else { return false }
        if status.sessionOwned {
            guard ownedSessionValid, status.sessionToken == command.sessionToken else { return false }
        } else {
            guard !status.sessionActive,
                  command.opcode == .begin || command.opcode == .beginNew else { return false }
        }
        switch command.opcode {
        case .abort:
            return true
        case .roundCancel:
            return status.comparison?.id == command.comparisonID
        case .capture:
            return modeReady && status.isStable(.probe1) && status.isStable(.probe2)
        case .commit:
            return modeReady && status.readyToCommit && NTCCalibrationPreview(status: status) != nil
        case .begin, .beginNew:
            return modeReady
        case .roundStart:
            return modeReady && status.comparison != nil
        case .roundBind:
            guard let round = status.comparison, let initial = initialStatus.comparison else { return false }
            return modeReady && round.phase == .frozen && round.id == command.comparisonID &&
                round == initial && round.generation == status.generation
        }
    }
}

enum HermesCalibrationLeaseAction: Equatable { case wait, hold, start, renew }

enum HermesCalibrationLeasePolicy {
    static let renewalLead: TimeInterval = 20
    static func deadline(now: TimeInterval, validForSeconds: TimeInterval) -> TimeInterval? {
        guard validForSeconds.isFinite, validForSeconds > 0 else { return nil }
        return now + validForSeconds
    }
    static func action(owned: Bool, syncing: Bool, deadline: TimeInterval,
                       now: TimeInterval) -> HermesCalibrationLeaseAction {
        guard owned else { return .wait }
        guard !syncing else { return .wait }
        if deadline <= now { return .start }
        return deadline <= now + renewalLead ? .renew : .hold
    }
    static func isConfirmed(owned: Bool, serverConfirmed: Bool,
                            deadline: TimeInterval?, now: TimeInterval) -> Bool {
        owned && serverConfirmed && deadline.map { $0 > now } == true
    }
}

struct NTCCalibrationPreview: Equatable {
    struct Channel: Equatable {
        let channel: NTCCalibrationChannel
        let slopePermille: Int
        let offsetAtZeroCelsius: Double
        fileprivate let first: NTCCalibrationPoint
        fileprivate let rawDelta: Int64
        fileprivate let referenceDelta: Int64
        func corrected(rawCelsius: Double) -> Double {
            guard rawCelsius.isFinite else { return .nan }
            let rawMilliC = Int64((rawCelsius * 1000).rounded())
            let numerator = (rawMilliC - Int64(first.rawMilliC)) * referenceDelta
            let correction = NTCCalibrationPreview.divideRoundNearest(numerator, rawDelta)
            return Double(Int64(first.referenceMilliC) + correction) / 1000
        }
    }
    let channels: [Channel]

    init?(status: NTCCalibrationStatus) {
        var values: [Channel] = []
        for channel in [NTCCalibrationChannel.probe1, .probe2] {
            guard let first = status.point(channel, index: 0, draft: true),
                  let second = status.point(channel, index: 1, draft: true) else { return nil }
            let rawDelta = Int64(second.rawMilliC) - Int64(first.rawMilliC)
            let referenceDelta = Int64(second.referenceMilliC) - Int64(first.referenceMilliC)
            guard abs(referenceDelta) >= 10_000, rawDelta != 0,
                  (rawDelta > 0) == (referenceDelta > 0) else { return nil }
            let rawMagnitude = abs(rawDelta), referenceMagnitude = abs(referenceDelta)
            guard referenceMagnitude * 1000 >= rawMagnitude * 800,
                  referenceMagnitude * 1000 <= rawMagnitude * 1200 else { return nil }
            let slope = Int(Self.divideRoundNearest(referenceMagnitude * 1000, rawMagnitude))
            let offset = Double(first.referenceMilliC) / 1000 -
                Double(first.rawMilliC) / 1000 * Double(referenceDelta) / Double(rawDelta)
            values.append(.init(channel: channel, slopePermille: slope,
                                offsetAtZeroCelsius: offset, first: first,
                                rawDelta: rawDelta, referenceDelta: referenceDelta))
        }
        channels = values
    }

    private static func divideRoundNearest(_ numerator: Int64, _ denominatorValue: Int64) -> Int64 {
        var numerator = numerator
        var denominator = denominatorValue
        if denominator < 0 { numerator = -numerator; denominator = -denominator }
        var quotient = numerator / denominator
        let remainder = numerator % denominator
        if abs(remainder) >= (denominator + 1) / 2 { quotient += numerator >= 0 ? 1 : -1 }
        return quotient
    }
}

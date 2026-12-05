import Foundation

enum SimpleCalibrationUserMessage {
    static let localWriteRejected = "设备校准状态或会话已变化，未发送写入；请刷新后重试"

    static func visibleDiagnostic(_ value: String) -> String {
        // Background reminder coordination is not a calibration prerequisite.
        guard !value.contains("远程提醒"), !value.contains("提醒暂停"),
              !value.contains("校准维护中") else { return "" }
        let actionable = ["失败", "拒绝", "过期", "到期", "冲突", "不兼容", "未确认", "未发送", "无效", "未开始"]
        guard actionable.contains(where: { value.contains($0) }) else { return "" }
        return value.replacingOccurrences(of: "草稿", with: "未完成记录")
    }
}

enum SimpleCalibrationDraft: Equatable {
    case empty
    case firstPoint(referenceCelsius: Double)
    case roomThenCold(roomCelsius: Double, coldCelsius: Double)
    case legacyColdThenWarm(coldCelsius: Double, warmCelsius: Double)
    case inconsistent
}

enum SimpleCalibrationStep: Equatable {
    case connect
    case updateFirmware
    case readOnly
    case loading
    case prepare
    case preparingMode
    case anotherPhone
    case resume(SimpleCalibrationDraft)
    case startComparison(point: Int)
    case measuring(point: Int, count: Int)
    case retryComparison(point: Int)
    case recordRoom
    case recordCold(referenceCelsius: Double)
    case preview(roomCelsius: Double, coldCelsius: Double)
    case legacyPreview(coldCelsius: Double, warmCelsius: Double)
    case inconsistentDraft
    case working
}

enum SimpleCalibrationPreparationKind: Equatable {
    case begin
    case resume
    case restart
}

struct SimpleCalibrationPreparationIntent: Equatable {
    let kind: SimpleCalibrationPreparationKind
    let generation: UInt32
    let draftSessionID: UInt32
    let hasDraft: Bool
    let sessionActive: Bool
    let sessionOwned: Bool
    let sessionToken: UInt32

    init(kind: SimpleCalibrationPreparationKind, status: NTCCalibrationStatus) {
        self.kind = kind
        generation = status.generation
        draftSessionID = status.draftSessionID
        hasDraft = status.hasDraft
        sessionActive = status.sessionActive
        sessionOwned = status.sessionOwned
        sessionToken = status.sessionToken
    }

    func stillMatches(_ status: NTCCalibrationStatus) -> Bool {
        generation == status.generation &&
            draftSessionID == status.draftSessionID &&
            hasDraft == status.hasDraft &&
            sessionActive == status.sessionActive &&
            sessionOwned == status.sessionOwned &&
            sessionToken == status.sessionToken
    }
}

struct SimpleCalibrationWizardState: Equatable {
    static let minimumReferenceSpanCelsius = 10.0

    let step: SimpleCalibrationStep
    let draft: SimpleCalibrationDraft

    init(connected: Bool, supported: Bool, canOperate: Bool,
         modeReady: Bool, preparationRequested: Bool,
         busy: Bool,
         status: NTCCalibrationStatus?) {
        draft = Self.classify(status)
        guard connected else { step = .connect; return }
        guard supported else { step = .updateFirmware; return }
        guard canOperate else { step = .readOnly; return }
        guard let status else { step = preparationRequested && !modeReady ? .preparingMode : .loading; return }
        guard !busy, !status.commandPending else { step = .working; return }
        guard !status.sessionActive || status.sessionOwned else { step = .anotherPhone; return }

        // A recovered record must be identified before mode preparation. This
        // prevents a legacy low-to-high record from being silently relabeled
        // as the new room-to-cold workflow after the user taps Prepare.
        if !status.sessionOwned, status.hasDraft, !preparationRequested {
            step = .resume(draft)
            return
        }

        if !modeReady {
            step = preparationRequested ? .preparingMode : .prepare
            return
        }
        if !status.sessionOwned { step = status.hasDraft ? .resume(draft) : .prepare; return }
        switch draft {
        case .empty:
            step = Self.comparisonStep(status, point: 0, roomReference: nil)
        case let .firstPoint(reference):
            step = Self.comparisonStep(status, point: 1, roomReference: reference)
        case let .roomThenCold(room, cold):
            step = .preview(roomCelsius: room, coldCelsius: cold)
        case let .legacyColdThenWarm(cold, warm):
            step = .legacyPreview(coldCelsius: cold, warmCelsius: warm)
        case .inconsistent:
            step = .inconsistentDraft
        }
    }

    static func classify(_ status: NTCCalibrationStatus?) -> SimpleCalibrationDraft {
        guard let status, status.hasDraft else { return .empty }
        let p1First = status.point(.probe1, index: 0, draft: true)
        let p2First = status.point(.probe2, index: 0, draft: true)
        let p1Second = status.point(.probe1, index: 1, draft: true)
        let p2Second = status.point(.probe2, index: 1, draft: true)
        guard (p1First == nil) == (p2First == nil),
              (p1Second == nil) == (p2Second == nil),
              p1First?.referenceMilliC == p2First?.referenceMilliC,
              p1Second?.referenceMilliC == p2Second?.referenceMilliC else {
            return .inconsistent
        }
        let first = p1First.map { Double($0.referenceMilliC) / 1000 }
        let second = p1Second.map { Double($0.referenceMilliC) / 1000 }
        switch (first, second) {
        case (nil, nil): return .empty
        case let (first?, nil): return .firstPoint(referenceCelsius: first)
        case (nil, _?): return .inconsistent
        case let (first?, second?):
            if hasMinimumSpan(roomCelsius: first, coldCelsius: second) {
                return .roomThenCold(roomCelsius: first, coldCelsius: second)
            }
            if second - first >= minimumReferenceSpanCelsius {
                return .legacyColdThenWarm(coldCelsius: first, warmCelsius: second)
            }
            return .inconsistent
        }
    }

    static func hasMinimumSpan(roomCelsius: Double, coldCelsius: Double) -> Bool {
        roomCelsius.isFinite && coldCelsius.isFinite &&
            roomCelsius - coldCelsius >= minimumReferenceSpanCelsius - 0.000_000_1
    }

    private static func comparisonStep(_ status: NTCCalibrationStatus, point: Int,
                                       roomReference: Double?) -> SimpleCalibrationStep {
        guard let round = status.comparison else { return .updateFirmware }
        guard round.point == point, round.generation == status.generation else { return .startComparison(point: point) }
        switch round.phase {
        case .measuring: return .measuring(point: point, count: round.count)
        case .frozen:
            if point == 0 { return .recordRoom }
            guard let roomReference else { return .inconsistentDraft }
            return .recordCold(referenceCelsius: roomReference)
        case .timeout, .cancelled: return .retryComparison(point: point)
        case .idle, .bound: return .startComparison(point: point)
        }
    }
}

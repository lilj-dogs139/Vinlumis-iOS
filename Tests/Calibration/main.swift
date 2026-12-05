import Foundation

private var checks = 0
private func check(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message); checks += 1
}
private func put16(_ value: UInt16, _ b: inout [UInt8], _ at: Int) {
    b[at] = UInt8(truncatingIfNeeded: value); b[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
}
private func put32(_ value: UInt32, _ b: inout [UInt8], _ at: Int) {
    for index in 0..<4 { b[at + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
}
private func status(generation: UInt32 = 7, flags: UInt8 = 0x06,
                    draftSessionID: UInt32 = 19, requestID: UInt32 = 0,
                    error: Int16 = 0, opcode: UInt8 = 0,
                    sessionToken: UInt32 = 0x1234abcd,
                    sessionFlags: UInt8 = 3,
                    raw1: (Int32, Int32) = (6_000, 26_000),
                    raw2: (Int32, Int32) = (4_000, 24_000),
                    refs: (Int32, Int32) = (0, 20_000)) -> Data {
    var b = [UInt8](repeating: 0, count: NTCCalibrationStatus.byteCount)
    b[0] = 2; b[1] = flags; b[2] = 3; b[3] = 5
    put32(generation, &b, 4); put32(draftSessionID, &b, 8); put32(requestID, &b, 12)
    put16(UInt16(bitPattern: error), &b, 16); b[18] = opcode
    b[20] = 3; b[21] = 3
    b[23] = 3; b[24] = 3
    b[26] = 5; b[27] = 5; b[28] = 5
    put16(250, &b, 30); put16(300, &b, 32); put16(301, &b, 34)
    put16(1000, &b, 36); put16(1000, &b, 38); put16(1000, &b, 40)
    for (index, value) in [raw1.1, raw2.1, Int32(20_000)].enumerated() {
        put32(UInt32(bitPattern: value), &b, 42 + index * 4)
        put32(UInt32(bitPattern: value), &b, 54 + index * 4)
    }
    func point(_ offset: Int, _ channel: Int, _ point: Int, _ reference: Int32, _ raw: Int32) {
        let at = offset + (channel * 2 + point) * 8
        put32(UInt32(bitPattern: reference), &b, at)
        put32(UInt32(bitPattern: raw), &b, at + 4)
    }
    for offset in [66, 114] {
        point(offset, 0, 0, refs.0, raw1.0); point(offset, 0, 1, refs.1, raw1.1)
        point(offset, 1, 0, refs.0, raw2.0); point(offset, 1, 1, refs.1, raw2.1)
    }
    put32(sessionFlags & 2 != 0 ? sessionToken : 0, &b, 162)
    put16(sessionFlags == 0 ? 0 : 120, &b, 166); b[168] = sessionFlags
    return Data(b)
}

let parsed = NTCCalibrationStatus(status())!
check(parsed.generation == 7 && parsed.sessionOwned && parsed.sessionActive, "v2 status parses")
check(parsed.isStable(.probe1) && parsed.isStable(.probe2), "P1 and P2 stable windows")
check(!parsed.isStable(.ambient), "ambient stability remains independent")
check(parsed.point(.probe1, index: 0, draft: true)?.rawMilliC == 6_000, "draft P1 point")
check(parsed.point(.probe2, index: 1, draft: true)?.rawMilliC == 24_000, "draft P2 point")
check(NTCCalibrationStatus(Data([UInt8](status()).dropLast())) == nil, "short status rejected")
var legacy = [UInt8](status().prefix(162)); legacy[0] = 1
check(NTCCalibrationStatus(Data(legacy)) == nil, "legacy status cannot enable mutations")
var future = [UInt8](status()); future[0] = 3
check(NTCCalibrationStatus(Data(future)) == nil, "future status rejected")
var reserved = [UInt8](status()); reserved[169] = 1
check(NTCCalibrationStatus(Data(reserved)) == nil, "reserved byte rejected")
var badMask = [UInt8](status()); badMask[23] = 4
check(NTCCalibrationStatus(Data(badMask)) == nil, "unknown channel point mask rejected")
var leakedToken = [UInt8](status(sessionFlags: 1)); put32(99, &leakedToken, 162)
check(NTCCalibrationStatus(Data(leakedToken)) == nil, "non-owner session token must stay hidden")

let begin = NTCCalibrationCommand.begin(status: parsed, replace: false,
                                        requestID: 0x10203040, sessionToken: parsed.sessionToken)!
let beginBytes = [UInt8](begin.data)
check(beginBytes.count == 24 && beginBytes[0] == 2 && beginBytes[1] == 1, "v2 begin wire size")
check(Array(beginBytes[16..<20]) == [7, 0, 0, 0], "command carries expected generation")
check(Array(beginBytes[20..<24]) == [0xcd, 0xab, 0x34, 0x12], "command carries owner token")
let capture = NTCCalibrationCommand.capture(status: parsed, point: 1,
                                            referenceCelsius: 13,
                                            requestID: 0x55667788)!
let captureBytes = [UInt8](capture.data)
check(captureBytes[1] == 3 && captureBytes[2] == 3 && captureBytes[3] == 1,
      "capture targets P1 and P2 at one explicit point")
check(NTCCalibrationCommand.capture(status: parsed, point: 2,
                                    referenceCelsius: 13, requestID: 1) == nil,
      "default flow cannot target an ambient or third point")
check(NTCCalibrationCommand.capture(status: parsed, point: 0,
                                    referenceCelsius: .nan, requestID: 1) == nil,
      "invalid reference rejected")

let beginAck = NTCCalibrationStatus(status(requestID: begin.requestID, opcode: begin.opcode.rawValue))!
check(NTCCalibrationConfirmation.evaluate(beginAck, command: begin,
                                          deadlineExpired: false) == .complete,
      "resumed draft may keep generation")
let newBegin = NTCCalibrationCommand.begin(status: parsed, replace: true,
                                           requestID: 22, sessionToken: parsed.sessionToken)!
let newBeginAck = NTCCalibrationStatus(status(generation: 8, requestID: 22,
                                              opcode: newBegin.opcode.rawValue))!
check(NTCCalibrationConfirmation.evaluate(newBeginAck, command: newBegin,
                                          deadlineExpired: false) == .complete,
      "replacement draft confirms one generation advance")
let staleNewAck = NTCCalibrationStatus(status(generation: 7, requestID: 22,
                                              opcode: newBegin.opcode.rawValue))!
check(NTCCalibrationConfirmation.evaluate(staleNewAck, command: newBegin,
                                          deadlineExpired: false) == .conflict,
      "old readback cannot confirm replacement")
let captureAck = NTCCalibrationStatus(status(generation: 8, requestID: capture.requestID,
                                             opcode: capture.opcode.rawValue))!
check(NTCCalibrationConfirmation.evaluate(captureAck, command: capture,
                                          deadlineExpired: false) == .complete,
      "capture needs request, token and generation")
let collidingRequest = NTCCalibrationStatus(status(generation: 8, requestID: capture.requestID,
                                                    opcode: capture.opcode.rawValue,
                                                    sessionToken: 0x77777777))!
check(NTCCalibrationConfirmation.evaluate(collidingRequest, command: capture,
                                          deadlineExpired: false) == .conflict,
      "request collision from another session cannot confirm")
let unrelatedAdvance = NTCCalibrationStatus(status(generation: 9, requestID: 999,
                                                    opcode: capture.opcode.rawValue))!
check(NTCCalibrationConfirmation.evaluate(unrelatedAdvance, command: capture,
                                          deadlineExpired: false) == .conflict,
      "another controller generation wins without rewrite")
let oldReply = NTCCalibrationStatus(status(requestID: 999, opcode: 3))!
check(NTCCalibrationConfirmation.evaluate(oldReply, command: capture,
                                          deadlineExpired: false) == .poll,
      "old reply only polls before deadline")
check(NTCCalibrationConfirmation.evaluate(oldReply, command: capture,
                                          deadlineExpired: true) == .fail,
      "timeout requires readback and never retries blindly")
let rejected = NTCCalibrationStatus(status(requestID: capture.requestID, error: -116,
                                           opcode: capture.opcode.rawValue))!
check(NTCCalibrationConfirmation.evaluate(rejected, command: capture,
                                          deadlineExpired: false) == .rejected(-116),
      "device CAS rejection is preserved")
let commit = NTCCalibrationCommand.finish(status: parsed, commit: true, requestID: 44)!
let commitAck = NTCCalibrationStatus(status(generation: 8, flags: 1, draftSessionID: 0,
                                            requestID: 44, opcode: commit.opcode.rawValue,
                                            sessionToken: 0, sessionFlags: 0))!
check(NTCCalibrationConfirmation.evaluate(commitAck, command: commit,
                                          deadlineExpired: false) == .complete,
      "commit completes only after owner release and durable generation advance")

let preview = NTCCalibrationPreview(status: parsed)!
check(preview.channels.count == 2, "preview covers both probes independently")
check(abs(preview.channels[0].corrected(rawCelsius: 19) - 13) < 0.001,
      "P1 six-degree-high readings correct at independent 13C verification")
check(abs(preview.channels[1].corrected(rawCelsius: 17) - 13) < 0.001,
      "P2 four-degree-high readings correct independently")
check(abs(preview.channels[0].offsetAtZeroCelsius + 6) < 0.001 &&
      abs(preview.channels[1].offsetAtZeroCelsius + 4) < 0.001,
      "different probe offsets are not hidden by their average")
let bothSix = NTCCalibrationStatus(status(raw2: (6_000, 26_000)))!
let bothPreview = NTCCalibrationPreview(status: bothSix)!
check(bothPreview.channels.allSatisfy { abs($0.corrected(rawCelsius: 19) - 13) < 0.001 },
      "each probe six degrees high is corrected per channel")
let tooClose = NTCCalibrationStatus(status(raw1: (6_000, 12_000), raw2: (4_000, 10_000),
                                           refs: (0, 6_000)))!
check(NTCCalibrationPreview(status: tooClose) == nil, "reference points must span at least 10C")
let reversed = NTCCalibrationStatus(status(raw1: (26_000, 6_000)))!
check(NTCCalibrationPreview(status: reversed) == nil, "raw and reference direction must match")
let excessive = NTCCalibrationStatus(status(raw1: (0, 10_000), raw2: (0, 10_000)))!
check(NTCCalibrationPreview(status: excessive) == nil, "unsafe slope rejected")
let fractional = NTCCalibrationStatus(status(raw1: (0, 11_000), raw2: (2_000, 13_000),
                                             refs: (0, 10_000)))!
let fractionalPreview = NTCCalibrationPreview(status: fractional)!
check(fractionalPreview.channels[0].slopePermille == 909 &&
      abs(fractionalPreview.channels[0].corrected(rawCelsius: 5.501) - 5.001) < 0.0001,
      "preview applies the original point ratio and firmware-equivalent millidegree rounding")
let justOver1200 = NTCCalibrationStatus(status(raw1: (0, 8_333), raw2: (0, 8_333),
                                               refs: (0, 10_000)))!
check(NTCCalibrationPreview(status: justOver1200) == nil,
      "exact ratio above 1200 permille is rejected even if display slope rounds to 1200")
let justUnder800 = NTCCalibrationStatus(status(raw1: (0, 12_501), raw2: (0, 12_501),
                                              refs: (0, 10_000)))!
check(NTCCalibrationPreview(status: justUnder800) == nil,
      "exact ratio below 800 permille is rejected even if display slope rounds to 800")

// The simple workflow deliberately captures point 0 at room temperature and
// point 1 after cooling the same cup. Firmware math accepts the two negative
// deltas, while the UI model preserves old low-to-high drafts explicitly.
let roomToCold = NTCCalibrationStatus(status(raw1: (24_000, 14_000),
                                             raw2: (25_000, 15_000),
                                             refs: (24_000, 14_000)))!
check(SimpleCalibrationWizardState.classify(roomToCold) ==
      .roomThenCold(roomCelsius: 24, coldCelsius: 14),
      "room-to-cold draft is recognized without reordering points")
let descendingPreview = NTCCalibrationPreview(status: roomToCold)!
check(descendingPreview.channels.count == 2 &&
      abs(descendingPreview.channels[0].corrected(rawCelsius: 19) - 19) < 0.001 &&
      abs(descendingPreview.channels[1].corrected(rawCelsius: 20) - 19) < 0.001,
      "negative deltas preview P1 and P2 independently")
check(SimpleCalibrationWizardState.hasMinimumSpan(roomCelsius: 24, coldCelsius: 14),
      "exact ten-degree room-to-cold boundary is accepted")
check(!SimpleCalibrationWizardState.hasMinimumSpan(roomCelsius: 24, coldCelsius: 14.001),
      "less than ten degrees is rejected")

let oldLowToHigh = NTCCalibrationStatus(status(sessionFlags: 0,
                                               raw1: (8_000, 22_000),
                                               raw2: (9_000, 23_000),
                                               refs: (8_000, 22_000)))!
check(SimpleCalibrationWizardState.classify(oldLowToHigh) ==
      .legacyColdThenWarm(coldCelsius: 8, warmCelsius: 22),
      "old low-to-high draft is labeled as legacy instead of room-to-cold")

var firstOnlyBytes = [UInt8](status(sessionFlags: 0,
                                    raw1: (24_000, 0), raw2: (25_000, 0),
                                    refs: (24_000, 0)))
firstOnlyBytes[23] = 1; firstOnlyBytes[24] = 1
let firstOnly = NTCCalibrationStatus(Data(firstOnlyBytes))!
check(SimpleCalibrationWizardState.classify(firstOnly) == .firstPoint(referenceCelsius: 24),
      "single recovered point remains explicitly ambiguous until the user confirms it")

var inconsistentBytes = firstOnlyBytes
put32(UInt32(23_000), &inconsistentBytes, 130)
let inconsistent = NTCCalibrationStatus(Data(inconsistentBytes))!
check(SimpleCalibrationWizardState.classify(inconsistent) == .inconsistent,
      "different P1 and P2 references cannot be relabeled or resumed")

func wizard(_ status: NTCCalibrationStatus? = roomToCold, connected: Bool = true,
            supported: Bool = true, canOperate: Bool = true, modeReady: Bool = true,
            requested: Bool = false,
            busy: Bool = false) -> SimpleCalibrationWizardState {
    SimpleCalibrationWizardState(connected: connected, supported: supported,
        canOperate: canOperate, modeReady: modeReady,
        preparationRequested: requested,
        busy: busy, status: status)
}
check(wizard(oldLowToHigh, modeReady: false).step ==
      .resume(.legacyColdThenWarm(coldCelsius: 8, warmCelsius: 22)),
      "legacy draft is disclosed before an explicit mode-switch request")
check(wizard(connected: false).step == .connect, "disconnected workflow cannot mutate")
check(wizard(canOperate: false).step == .readOnly, "read-only account cannot start")
check(wizard(modeReady: false).step == .prepare,
      "opening the page does not switch device mode")
check(wizard(modeReady: false, requested: true).step == .preparingMode,
      "explicit start enters mode preparation")
let roomToColdUnowned = NTCCalibrationStatus(status(sessionFlags: 0,
    raw1: (24_000, 14_000), raw2: (25_000, 15_000), refs: (24_000, 14_000)))!
check(wizard(roomToColdUnowned).step ==
      .resume(.roomThenCold(roomCelsius: 24, coldCelsius: 14)),
      "a non-owner recovered draft requires explicit resume")

let ownedRoomToCold = roomToCold
check(wizard(ownedRoomToCold).step == .preview(roomCelsius: 24, coldCelsius: 14),
      "locally owned descending draft advances to preview without a cloud condition")

var unstableBytes = [UInt8](status(flags: 0x02, raw1: (0, 0), raw2: (0, 0),
                                    refs: (0, 0)))
unstableBytes[23] = 0; unstableBytes[24] = 0
unstableBytes[26] = 4; unstableBytes[27] = 5
let unstable = NTCCalibrationStatus(Data(unstableBytes))!
check(wizard(unstable).step == .updateFirmware,
      "old status cannot pretend to support a bounded comparison round")

var stableEmptyBytes = unstableBytes
stableEmptyBytes[26] = 5
let stableEmpty = NTCCalibrationStatus(Data(stableEmptyBytes))!
check(wizard(stableEmpty).step == .updateFirmware,
      "preexisting stable history cannot enable new reference input")
check(wizard(firstOnly).step == .resume(.firstPoint(referenceCelsius: 24)),
      "disconnected ownership of a partial draft must be explicitly resumed")

let emptyStatus = NTCCalibrationStatus(status(flags: 0, draftSessionID: 0,
                                              sessionToken: 0, sessionFlags: 0))!
let beginIntent = SimpleCalibrationPreparationIntent(kind: .begin, status: emptyStatus)
check(beginIntent.stillMatches(emptyStatus),
      "pure mode progress may retain an otherwise unchanged begin intent")
check(!beginIntent.stillMatches(firstOnly),
      "begin intent is cancelled when another controller creates a first point")

let resumeIntent = SimpleCalibrationPreparationIntent(kind: .resume,
                                                       status: roomToColdUnowned)
let advancedDraft = NTCCalibrationStatus(status(generation: 8, sessionFlags: 0,
    raw1: (24_000, 14_000), raw2: (25_000, 15_000), refs: (24_000, 14_000)))!
check(!resumeIntent.stillMatches(advancedDraft),
      "resume intent is cancelled when the draft generation advances during mode switching")
let replacedDraft = NTCCalibrationStatus(status(draftSessionID: 20, sessionFlags: 0,
    raw1: (24_000, 14_000), raw2: (25_000, 15_000), refs: (24_000, 14_000)))!
check(!resumeIntent.stillMatches(replacedDraft),
      "resume intent is cancelled when the draft identity changes")

let restartIntent = SimpleCalibrationPreparationIntent(kind: .restart,
                                                        status: oldLowToHigh)
check(!restartIntent.stillMatches(roomToCold),
      "restart confirmation cannot replace a newly owned calibration session")
let ownedIntent = SimpleCalibrationPreparationIntent(kind: .resume, status: roomToCold)
let changedToken = NTCCalibrationStatus(status(sessionToken: 0x87654321,
    raw1: (24_000, 14_000), raw2: (25_000, 15_000), refs: (24_000, 14_000)))!
check(!ownedIntent.stillMatches(changedToken),
      "owner token change is a new intent even when generation is unchanged")

let leaseDeadline = NTCCalibrationLeasePolicy.deadline(now: 1_000, remainingSeconds: 120)
check(NTCCalibrationLeasePolicy.active(deadline: leaseDeadline, now: 1_120.4),
      "owner lease stays bounded through its advertised grace")
check(!NTCCalibrationLeasePolicy.active(deadline: leaseDeadline, now: 1_120.5),
      "owner lease expires without another calibration read")
check(NTCCalibrationLeasePolicy.deadline(now: 1_000, remainingSeconds: 0) == nil,
      "zero remaining seconds cannot keep local suppression active")
check(NTCCalibrationLeasePolicy.shouldReportOwnership(previousOwned: false, owned: true),
      "new owner status starts remote maintenance")
check(NTCCalibrationLeasePolicy.shouldReportOwnership(previousOwned: true, owned: true),
      "every authoritative owner status remains a renewal heartbeat")
check(NTCCalibrationLeasePolicy.shouldReportOwnership(previousOwned: true, owned: false),
      "ownership loss ends remote maintenance")
check(!NTCCalibrationLeasePolicy.shouldReportOwnership(previousOwned: false, owned: false),
      "repeated non-owner status does not generate maintenance traffic")

var hermesDeadline: TimeInterval = -1
var hermesRenewals: [Int] = []
for second in stride(from: 0, through: 135, by: 15) {
    switch HermesCalibrationLeasePolicy.action(owned: true, syncing: false,
                                                 deadline: hermesDeadline,
                                                 now: TimeInterval(second)) {
    case .start, .renew:
        hermesRenewals.append(second)
        hermesDeadline = HermesCalibrationLeasePolicy.deadline(
            now: TimeInterval(second), validForSeconds: 45)!
    case .hold:
        break
    case .wait:
        check(false, "owner heartbeat must not wait without an in-flight renewal")
    }
}
check(hermesRenewals == [0, 30, 60, 90, 120],
      "15-second owner reads keep the 45-second cloud lease renewed beyond firmware's 120-second lease")
check(HermesCalibrationLeasePolicy.action(owned: true, syncing: true,
      deadline: hermesDeadline, now: 135) == .wait,
      "overlapping status reads cannot submit concurrent cloud renewals")
check(HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: true,
      deadline: 181, now: 180),
      "current confirmed cloud reminder lease is reported accurately")
check(!HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: false,
      deadline: 181, now: 180),
      "failed renewal does not claim remote reminder suppression")
check(!HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: true,
      deadline: 180, now: 180),
      "expired cloud lease is unconfirmed at its exact boundary")
let independentDeadline = HermesCalibrationLeasePolicy.deadline(now: 2_000, validForSeconds: 45)!
check(HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: true,
      deadline: independentDeadline, now: 2_044.9),
      "cloud reminder maintenance remains confirmed before its monotonic deadline")
check(!HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: true,
      deadline: independentDeadline, now: 2_045),
      "without another heartbeat remote reminder confirmation expires at 45 seconds")
let delayedResponseDeadline = HermesCalibrationLeasePolicy.deadline(now: 3_000, validForSeconds: 45)!
check(HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: true,
      deadline: delayedResponseDeadline, now: 3_010) && delayedResponseDeadline - 3_010 == 35,
      "a response delayed ten seconds leaves only thirty-five seconds of the server lease")
check(!HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: true,
      deadline: delayedResponseDeadline, now: 3_046),
      "a response arriving after the server TTL fails closed immediately")
check(HermesCalibrationLeasePolicy.action(owned: true, syncing: false,
      deadline: independentDeadline, now: 2_030) == .renew,
      "renewal uses monotonic elapsed time and is unaffected by wall-clock rollback")

let captureIntent = NTCCalibrationWriteIntent(command: capture, status: parsed)
let commitIntent = NTCCalibrationWriteIntent(command: commit, status: parsed)
for cloudConfirmed in [false, true] {
    for cloudDeadline: TimeInterval? in [nil, 0, 181] {
        _ = HermesCalibrationLeasePolicy.isConfirmed(owned: true, serverConfirmed: cloudConfirmed,
            deadline: cloudDeadline, now: 180)
        check(captureIntent.canSend(status: parsed, modeReady: true, ownedSessionValid: true),
              "cloud unavailability, rejection or expiry never gates local capture")
        check(commitIntent.canSend(status: parsed, modeReady: true, ownedSessionValid: true),
              "cloud unavailability, rejection or expiry never gates explicit local save")
    }
}
check(!captureIntent.canSend(status: parsed, modeReady: true, ownedSessionValid: false),
      "queued capture is refused when the local firmware lease expires")
check(!commitIntent.canSend(status: parsed, modeReady: true, ownedSessionValid: false),
      "queued save is refused when the local firmware lease expires")
check(!captureIntent.canSend(status: parsed, modeReady: false, ownedSessionValid: true),
      "queued capture is refused after mode or gas state changes")
check(!commitIntent.canSend(status: parsed, modeReady: false, ownedSessionValid: true),
      "queued save is refused after mode or gas state changes")
check(!captureIntent.canSend(status: nil, modeReady: true, ownedSessionValid: true),
      "unreadable current state cannot authorize an old queued capture")
check(!captureIntent.canSend(status: unrelatedAdvance, modeReady: true, ownedSessionValid: true),
      "queued capture is refused after another controller advances the generation")
let sameGenerationNewToken = NTCCalibrationStatus(status(sessionToken: 0x87654321))!
check(!commitIntent.canSend(status: sameGenerationNewToken, modeReady: true, ownedSessionValid: true),
      "queued save is refused for a different session token")
let sameGenerationNewDraft = NTCCalibrationStatus(status(draftSessionID: 20))!
check(!captureIntent.canSend(status: sameGenerationNewDraft, modeReady: true, ownedSessionValid: true),
      "queued capture is refused for a changed draft even at the same generation")
let lostOwner = NTCCalibrationStatus(status(sessionFlags: 1))!
check(!captureIntent.canSend(status: lostOwner, modeReady: true, ownedSessionValid: true),
      "firmware ownership loss rejects capture even if the old timer has not fired")
var newlyUnstable = [UInt8](status()); newlyUnstable[26] = 4
check(!captureIntent.canSend(status: NTCCalibrationStatus(Data(newlyUnstable)),
                            modeReady: true, ownedSessionValid: true),
      "latest P1 stability is rechecked at send time")
let unreadyCommit = NTCCalibrationStatus(status(flags: 2))!
check(!commitIntent.canSend(status: unreadyCommit, modeReady: true, ownedSessionValid: true),
      "save cannot proceed when firmware withdraws its ready-to-commit flag")
let localBegin = NTCCalibrationCommand.begin(status: emptyStatus, replace: false,
    requestID: 55, sessionToken: 0xabc)!
let localBeginIntent = NTCCalibrationWriteIntent(command: localBegin, status: emptyStatus)
check(localBeginIntent.canSend(status: emptyStatus, modeReady: true, ownedSessionValid: false),
      "an explicit start creates its first local lease without cloud maintenance")
check(!localBeginIntent.canSend(status: firstOnly, modeReady: true, ownedSessionValid: false),
      "start cannot silently replace a draft discovered while authorization was pending")
let abort = NTCCalibrationCommand.finish(status: parsed, commit: false, requestID: 56)!
let abortIntent = NTCCalibrationWriteIntent(command: abort, status: parsed)
check(abortIntent.canSend(status: parsed, modeReady: false, ownedSessionValid: true),
      "the valid local owner may cancel without a mode or cloud dependency")
check(!abortIntent.canSend(status: parsed, modeReady: false, ownedSessionValid: false),
      "cancel still refuses an expired local ownership lease")
check(!NTCCalibrationLeasePolicy.active(deadline: 1_120, now: 1_120),
      "write ownership expires at the reported boundary without reminder grace")

check(SimpleCalibrationUserMessage.visibleDiagnostic(SimpleCalibrationUserMessage.localWriteRejected) ==
      "设备校准状态或会话已变化，未发送写入；请刷新后重试",
      "the actual queued-write refusal is visible with its retry instruction")
check(SimpleCalibrationUserMessage.visibleDiagnostic("设备校准会话已到期，请重新读取后继续") ==
      "设备校准会话已到期，请重新读取后继续",
      "local expiry is actionable rather than silently disappearing")
check(SimpleCalibrationUserMessage.visibleDiagnostic("设备拒绝草稿保存") == "设备拒绝未完成记录保存",
      "device rejection stays visible with simple user wording")
check(SimpleCalibrationUserMessage.visibleDiagnostic("正在把第1点保存为设备草稿").isEmpty,
      "ordinary progress does not become an error message")
check(SimpleCalibrationUserMessage.visibleDiagnostic("未确认 Hermes 远程提醒暂停；联网刷新后才能写入校准").isEmpty,
      "cloud reminder failures cannot reappear as local calibration blockers")
check(SimpleCalibrationUserMessage.visibleDiagnostic("远程提醒暂停已到期；联网刷新后才能写入校准").isEmpty,
      "cloud expiry remains hidden while local expiry is shown")

func comparisonBytes(_ base: [UInt8], phase: UInt8 = 0, point: UInt8 = 0,
                     id: UInt32 = 77, roundGeneration: UInt32 = 7,
                     count: UInt8 = 0, boot: UInt32 = 88,
                     raw: (Int32, Int32) = (24_120, 24_880),
                     shown: (Int32, Int32) = (22_620, 23_380)) -> [UInt8] {
    var b = base + [UInt8](repeating: 0, count: 46)
    b[0] = 3; b[170] = 3; put32(100, &b, 172); put32(105, &b, 176)
    b[180] = phase; b[181] = point; b[182] = count
    put32(id, &b, 184); put32(roundGeneration, &b, 188); put32(boot, &b, 192)
    put32(UInt32(bitPattern: raw.0), &b, 196); put32(UInt32(bitPattern: raw.1), &b, 200)
    put32(UInt32(bitPattern: shown.0), &b, 204); put32(UInt32(bitPattern: shown.1), &b, 208)
    if phase == 1 { put32(20_000, &b, 212) }
    return b
}
let idleRound = NTCCalibrationStatus(Data(comparisonBytes(stableEmptyBytes)))!
check(wizard(idleRound).step == .startComparison(point: 0), "old history requires a new explicit comparison")
let measuringRound = NTCCalibrationStatus(Data(comparisonBytes(stableEmptyBytes, phase: 1, count: 4)))!
check(wizard(measuringRound).step == .measuring(point: 0, count: 4), "four physical samples never unlock reference entry")
let frozenBytes = comparisonBytes(stableEmptyBytes, phase: 2, count: 5)
let frozenRound = NTCCalibrationStatus(Data(frozenBytes))!
check(wizard(frozenRound).step == .recordRoom, "five firmware-confirmed frozen samples unlock room reference input")
check(NTCCalibrationCommand.bindComparison(status: measuringRound, referenceCelsius: 24, requestID: 99) == nil,
      "reference cannot bind while measurement is still running")
let bind = NTCCalibrationCommand.bindComparison(status: frozenRound, referenceCelsius: 24, requestID: 99)!
let bindIntent = NTCCalibrationWriteIntent(command: bind, status: frozenRound)
check(bind.data[0] == 3 && bind.data[1] == 8 && bind.data[12] == 77,
      "new reference command explicitly binds the frozen round ID")
check(bindIntent.canSend(status: frozenRound, modeReady: true, ownedSessionValid: true), "valid frozen owner may bind reference")
check(!bindIntent.canSend(status: nil, modeReady: true, ownedSessionValid: true), "disconnect forbids frozen bind")
check(!bindIntent.canSend(status: frozenRound, modeReady: false, ownedSessionValid: true), "wrong mode forbids frozen bind")
check(!bindIntent.canSend(status: frozenRound, modeReady: true, ownedSessionValid: false), "expired lease forbids frozen bind")
var movedBytes = frozenBytes
put32(80_000, &movedBytes, 42); put32(78_500, &movedBytes, 54)
put32(99_000, &movedBytes, 172); movedBytes[170] = 0
let moved = NTCCalibrationStatus(Data(movedBytes))!
check(moved.comparison == frozenRound.comparison, "live telemetry movement cannot overwrite frozen measurements")
check(bindIntent.canSend(status: moved, modeReady: true, ownedSessionValid: true),
      "later probe removal does not resample or discard the valid frozen window")
check(NTCCalibrationCommand.bindComparison(status: moved, referenceCelsius: 24, requestID: 99)?.data == bind.data,
      "reference input binds the same mean regardless of subsequent live readings")
for offset in [4, 8, 162, 184, 188, 192, 196, 204] {
    var changed = frozenBytes; changed[offset] &+= 1
    let changedState = NTCCalibrationStatus(Data(changed))!
    check(!bindIntent.canSend(status: changedState, modeReady: true, ownedSessionValid: true),
          "identity, generation, draft, token, boot or frozen value drift rejects queued bind at offset \(offset)")
}
for phase: UInt8 in [3, 4] {
    let ended = NTCCalibrationStatus(Data(comparisonBytes(stableEmptyBytes, phase: phase)))!
    check(wizard(ended).step == .retryComparison(point: 0), "ended round only offers explicit retry")
    check(NTCCalibrationCommand.bindComparison(status: ended, referenceCelsius: 24, requestID: 99) == nil,
          "timeout/cancelled round cannot save a reference")
}
var partialFrozen = frozenBytes; partialFrozen[182] = 4
check(NTCCalibrationStatus(Data(partialFrozen)) == nil, "malformed frozen sample count rejected")
var impossiblePhase = frozenBytes; impossiblePhase[180] = 6
check(NTCCalibrationStatus(Data(impossiblePhase)) == nil, "unknown phase cannot fabricate completion")
var boundBase = [UInt8](status(generation: 8, flags: 2, requestID: 99, opcode: 8,
    raw1: (24_120, 0), raw2: (24_880, 0), refs: (24_000, 0)))
boundBase[23] = 1; boundBase[24] = 1
let boundBytes = comparisonBytes(boundBase, phase: 5, count: 5)
let bound = NTCCalibrationStatus(Data(boundBytes))!
check(NTCCalibrationConfirmation.evaluate(bound, command: bind, deadlineExpired: false) == .complete &&
      bindIntent.matchesCompletedReadback(bound), "only exact frozen raw means plus reference readback complete room step")
check(wizard(bound).step == .startComparison(point: 1), "confirmed room point advances to a new cold comparison")
check(bound.recordedEffectiveTemperature(channel: .probe1, point: 0) == 22.62,
      "completed point uses fixed observed mean")
var incorrectBound = boundBytes; put32(24_121, &incorrectBound, 118)
check(NTCCalibrationConfirmation.evaluate(NTCCalibrationStatus(Data(incorrectBound))!, command: bind, deadlineExpired: false) == .conflict,
      "matching ACK with a wrong stored raw point is not success")
var wrongBoot = boundBytes; put32(89, &wrongBoot, 192)
check(!bindIntent.matchesCompletedReadback(NTCCalibrationStatus(Data(wrongBoot))!), "wrong frozen boot cannot confirm recording")
var coldBytes = comparisonBytes(boundBase, phase: 2, point: 1, id: 78, roundGeneration: 8, count: 5,
                                raw: (14_100, 14_900), shown: (12_600, 13_400))
put32(0, &coldBytes, 12); coldBytes[18] = 0
let coldFrozen = NTCCalibrationStatus(Data(coldBytes))!
check(wizard(coldFrozen).step == .recordCold(referenceCelsius: 24), "cold reference is requested only after new cold freeze")
check(NTCCalibrationCommand.bindComparison(status: coldFrozen, referenceCelsius: 14.001, requestID: 100) == nil,
      "cold reference remains at least ten degrees below room")
check(NTCCalibrationCommand.bindComparison(status: coldFrozen, referenceCelsius: 14, requestID: 100) != nil,
      "exact ten degree reference span is accepted")
check(NTCCalibrationComparisonTiming.remainingBudget(deadline: 130, now: 100) == 30_000,
      "one thirty-second tap deadline")
check(NTCCalibrationComparisonTiming.remainingBudget(deadline: 130, now: 118) == 12_000,
      "authorization and preparation reduce actual round budget")
check(NTCCalibrationComparisonTiming.remainingBudget(deadline: 130, now: 130) == nil,
      "late authorization cannot start a fresh thirty-second timer")
check(NTCCalibrationComparisonTiming.remainingBudget(deadline: .infinity, now: 100) == nil,
      "invalid deadline cannot create an unbounded round")
let start = NTCCalibrationCommand.startComparison(status: idleRound, point: 0, budgetMilliseconds: 12_000, requestID: 77)!
check(start.data[0] == 3 && start.data[1] == 7 && start.referenceMilliC == 12_000,
      "remaining budget is encoded into start command")
check(NTCCalibrationCommand.startComparison(status: parsed, point: 0, budgetMilliseconds: 30_000, requestID: 77) == nil,
      "legacy status cannot send new opcodes")
let savedCommand = NTCCalibrationCommand.finish(status: roomToCold, commit: true, requestID: 111)!
let savedIntent = NTCCalibrationWriteIntent(command: savedCommand, status: roomToCold)
let correctSaved = NTCCalibrationStatus(status(generation: 8, flags: 1, requestID: 111, opcode: 4,
    sessionToken: 0, sessionFlags: 0, raw1: (24_000, 14_000), raw2: (25_000, 15_000), refs: (24_000, 14_000)))!
check(savedIntent.matchesCompletedReadback(correctSaved), "final completion requires active points matching submitted draft")
let wrongSaved = NTCCalibrationStatus(status(generation: 8, flags: 1, requestID: 111, opcode: 4,
    sessionToken: 0, sessionFlags: 0, raw1: (24_000, 14_001), raw2: (25_000, 15_000), refs: (24_000, 14_000)))!
check(!savedIntent.matchesCompletedReadback(wrongSaved), "generation alone cannot claim final calibration completion")

print("NTC calibration protocol: \(checks) checks PASS")

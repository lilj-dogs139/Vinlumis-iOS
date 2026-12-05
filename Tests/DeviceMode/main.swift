import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message); checks += 1
}
func packet(desired: UInt8 = 2, applied: UInt8 = 2, flags: UInt8 = 2,
            attempts: UInt8 = 0, requestID: UInt16 = 0,
            revision: UInt32 = 7, error: Int32 = 0) -> Data {
    var b = [UInt8](repeating: 0, count: 20)
    b[0] = 1; b[1] = desired; b[2] = applied; b[3] = flags; b[4] = attempts; b[5] = 5
    b[6] = UInt8(truncatingIfNeeded: requestID); b[7] = UInt8(truncatingIfNeeded: requestID >> 8)
    for i in 0..<4 { b[8+i] = UInt8(truncatingIfNeeded: revision >> UInt32(i*8)) }
    for i in 0..<4 { b[16+i] = UInt8(truncatingIfNeeded: UInt32(bitPattern: error) >> UInt32(i*8)) }
    return Data(b)
}

let applied = DeviceModeState(packet())!
let uploadOff = DeviceModeState(packet(flags: 128 | 8 | 2, requestID: 3, revision: 8))!
let uploadOn = DeviceModeState(packet(flags: 128 | 64 | 2, requestID: 3, revision: 8))!
check(!applied.supportsTemperatureUpload && applied.allowsPhoneRelay, "legacy relay behavior preserved; no upload switch advertised")
check(uploadOff.supportsTemperatureUpload && !uploadOff.temperatureUploadEnabled && !uploadOff.allowsPhoneRelay, "capability is independent of default OFF")
check(uploadOn.temperatureUploadEnabled && uploadOn.allowsPhoneRelay, "confirmed ON allows temperature relay")
check(uploadOn.temperatureUploadCommand(false, requestID: 9)[2] == 0 && uploadOn.temperatureUploadCommand(true, requestID: 9)[1] == 3, "upload control opcode and value")
check(TemperatureUploadConfirmation.evaluate(uploadOff, enabled: false, requestID: 3, expectedRevision: 7, expired: false) == .complete, "OFF only confirmed after actual stop")
let stopping = DeviceModeState(packet(flags: 128 | 2, requestID: 3, revision: 8))!
check(TemperatureUploadConfirmation.evaluate(stopping, enabled: false, requestID: 3, expectedRevision: 7, expired: false) == .poll, "desired OFF alone cannot claim Wi-Fi stopped")
check(TemperatureUploadConfirmation.evaluate(stopping, enabled: false, requestID: 3, expectedRevision: 7, expired: true) == .fail, "stop has bounded confirmation")
check(TemperatureUploadConfirmation.evaluate(uploadOn, enabled: true, requestID: 3, expectedRevision: 7, expired: false) == .complete, "ON confirmed by exact request and revision")
check(TemperatureUploadConfirmation.evaluate(uploadOn, enabled: true, requestID: 4, expectedRevision: 7, expired: false) == .conflict, "other controller cannot confirm own command")
let decant = DeviceModeState(packet(desired: 1, applied: 1, flags: 128))!
check(decant.allowsPhoneRelay, "decant unchanged by OFF temperature preference")
check(DeviceDetailPolicy.settledMode(nil, busy: false) == nil, "unknown readback does not choose a mode")
check(DeviceDetailPolicy.settledMode(applied, busy: true) == nil, "busy request is not acknowledged")
check(DeviceDetailPolicy.settledMode(applied, busy: false) == .temperature, "actual mode becomes selectable")
let pendingDetail = DeviceModeState(packet(desired: 1, applied: 2, flags: 1))!
check(DeviceDetailPolicy.settledMode(pendingDetail, busy: false) == nil, "desired does not override actual during transition")
let readyDecant = DeviceModeState(packet(desired: 1, applied: 1, flags: 0))!
check(DeviceDetailPolicy.canStartObservation(state: readyDecant, busy: false, calibrationActive: false, alreadyObserving: false), "start allowed after device settles")
for state in [nil, applied, pendingDetail] {
    check(!DeviceDetailPolicy.canStartObservation(state: state, busy: false, calibrationActive: false, alreadyObserving: false), "start blocked with unknown, temperature, or pending mode")
}
check(!DeviceDetailPolicy.canStartObservation(state: readyDecant, busy: true, calibrationActive: false, alreadyObserving: false), "start blocked while a request is queued")
check(!DeviceDetailPolicy.canStartObservation(state: readyDecant, busy: false, calibrationActive: true, alreadyObserving: false), "calibration cannot start wine observation")
check(!DeviceDetailPolicy.canStartObservation(state: readyDecant, busy: false, calibrationActive: false, alreadyObserving: true), "double start does not reset an ongoing observation")
check(DeviceDetailPolicy.requiresObservationEnd(target: .temperature, observing: true), "temperature switch needs explicit end")
check(DeviceDetailPolicy.requiresObservationEnd(target: .environment, observing: true), "environment switch also needs explicit end")
check(!DeviceDetailPolicy.requiresObservationEnd(target: .decant, observing: true), "reselecting decant preserves record")
check(!DeviceDetailPolicy.requiresObservationEnd(target: .temperature, observing: false), "idle mode switch does not require unnecessary confirmation")
let approvedObservation = DeviceDetailPolicy.ObservationIdentity(recordID: "one", revision: 2, owner: "a")
check(DeviceDetailPolicy.canEndObservation(approved: approvedObservation, current: approvedObservation, observing: true), "exact approved observation can end")
for current in [nil, .init(recordID: "two", revision: 2, owner: "a"), .init(recordID: "one", revision: 3, owner: "a"), .init(recordID: "one", revision: 2, owner: "b")] as [DeviceDetailPolicy.ObservationIdentity?] {
    check(!DeviceDetailPolicy.canEndObservation(approved: approvedObservation, current: current, observing: true), "stale confirmation cannot end missing, newer, or another owner's observation")
}
check(!DeviceDetailPolicy.canEndObservation(approved: approvedObservation, current: approvedObservation, observing: false), "ended record not ended twice")
check(!DeviceDetailPolicy.canEndObservation(approved: nil, current: approvedObservation, observing: true), "no approval means no end")
check(applied.desired == .temperature && applied.applied == .temperature, "mode mapping")
check(applied.isGasStopped && !applied.isTransitionPending, "gas stopped readback")
check(CalibrationModeReadiness.evaluate(applied) == .ready,
      "calibration opens only after applied temperature and gas stop readback")
check(CalibrationModeReadiness.evaluate(nil) == .unknown,
      "calibration never infers hardware mode without readback")
let stillDecanting = DeviceModeState(packet(desired: 1, applied: 1, flags: 0))!
check(CalibrationModeReadiness.evaluate(stillDecanting) == .switchRequired,
      "applied decant offers an explicit temperature switch")
let switchingToTemperature = DeviceModeState(packet(desired: 2, applied: 1, flags: 1))!
check(CalibrationModeReadiness.evaluate(switchingToTemperature) == .transitioning,
      "desired temperature does not enable calibration before applied readback")
let unsafeTemperature = DeviceModeState(packet(desired: 2, applied: 2, flags: 0))!
check(CalibrationModeReadiness.evaluate(unsafeTemperature) == .gasStopUnconfirmed,
      "temperature without gas-stop confirmation stays blocked")
check(applied.nextRequestID == 1, "request ID differs from latest readback")
check([UInt8](applied.setCommand(.environment, requestID: 0x1234)) ==
      [1, 1, 3, 0, 7, 0, 0, 0, 0x34, 0x12], "versioned set command carries request ID")
let latched = DeviceModeState(packet(flags: 2|4|8, attempts: 5, revision: 0x12345678, error: -110))!
check(latched.isWiFiLatched && latched.isWiFiDriverStopped, "latched flags")
check(latched.lastError == -110, "signed error")
check([UInt8](latched.retryWiFiCommand(requestID: 0xabcd)) ==
      [1, 2, 2, 0, 0x78, 0x56, 0x34, 0x12, 0xcd, 0xab],
      "retry carries revision and request ID")
check(DeviceModeState(packet(desired: 9)) == nil, "unknown desired rejected")
check(DeviceModeState(packet().dropLast()) == nil, "short packet rejected")
var future = [UInt8](packet()); future[0] = 2
check(DeviceModeState(Data(future)) == nil, "future version rejected")
var badLimit = [UInt8](packet()); badLimit[4] = 6
check(DeviceModeState(Data(badLimit)) == nil, "invalid counter rejected")
check(DeviceModeConfirmation.evaluate(applied, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: nil,
                                      expectedRevision: nil, commandSent: false) == .complete,
      "initial read does not issue an inert same-mode command")
let initialDifferent = DeviceModeState(packet(desired: 1, applied: 1, flags: 0))!
check(DeviceModeConfirmation.evaluate(initialDifferent, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: nil,
                                      expectedRevision: nil, commandSent: false) == .write,
      "initial read writes only when the desired result differs")
let stale = DeviceModeState(packet(desired: 1, applied: 1, flags: 0))!
check(DeviceModeConfirmation.evaluate(stale, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: 42,
                                      expectedRevision: 7, commandSent: true) == .poll,
      "readback before queued command processing only polls")
let conflicting = DeviceModeState(packet(desired: 3, applied: 3, flags: 0,
                                         requestID: 99, revision: 8))!
check(DeviceModeConfirmation.evaluate(conflicting, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: 42,
                                      expectedRevision: 7, commandSent: true) == .conflict,
      "another controller revision cannot be overwritten")
let reusedRequestID = DeviceModeState(packet(desired: 3, applied: 3, flags: 0,
                                             requestID: 42, revision: 8))!
check(DeviceModeConfirmation.evaluate(reusedRequestID, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: 42,
                                      expectedRevision: 7, commandSent: true) == .conflict,
      "a colliding request ID cannot associate another controller's mode")
let advancedAfterAssociation = DeviceModeState(packet(desired: 2, applied: 1, flags: 1,
                                                       requestID: 42, revision: 9))!
check(DeviceModeConfirmation.evaluate(advancedAfterAssociation, target: .temperature,
                                      retryWiFi: false, deadlineExpired: false,
                                      requestID: 42, expectedRevision: 7,
                                      commandSent: true) == .conflict,
      "a later revision cannot be mistaken for the requested acknowledgement")
let pending = DeviceModeState(packet(desired: 2, applied: 1, flags: 1,
                                     requestID: 42, revision: 8))!
check(DeviceModeConfirmation.evaluate(pending, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: 42,
                                      expectedRevision: 7, commandSent: true) == .poll,
      "matching request ID keeps applied mismatch pending")
check(DeviceModeConfirmation.evaluate(pending, target: .temperature, retryWiFi: false,
                                      deadlineExpired: true, requestID: 42,
                                      expectedRevision: 7, commandSent: true) == .fail,
      "deadline fails without claiming applied")
let accepted = DeviceModeState(packet(requestID: 42, revision: 8))!
check(DeviceModeConfirmation.evaluate(accepted, target: .temperature, retryWiFi: false,
                                      deadlineExpired: false, requestID: 42,
                                      expectedRevision: 7, commandSent: true) == .complete,
      "only associated applied readback completes")
let latchedAccepted = DeviceModeState(packet(flags: 2|4|8, attempts: 5,
                                             requestID: 43, revision: 9, error: -110))!
check(DeviceModeConfirmation.evaluate(latchedAccepted, target: nil, retryWiFi: true,
                                      deadlineExpired: false, requestID: 43,
                                      expectedRevision: 8, commandSent: true) == .poll,
      "latched explicit retry polls")
let retryAccepted = DeviceModeState(packet(requestID: 43, revision: 9))!
check(DeviceModeConfirmation.evaluate(retryAccepted, target: nil, retryWiFi: true,
                                      deadlineExpired: false, requestID: 43,
                                      expectedRevision: 8, commandSent: true) == .complete,
      "retry completes only after latch clears")
let intervention = DeviceModeState(packet(flags: 2|32, requestID: 43, revision: 9,
                                          error: -74))!
check(intervention.requiresUploadIntervention, "upload intervention flag is distinct from network latch")
check(DeviceModeConfirmation.evaluate(intervention, target: nil, retryWiFi: true,
                                      deadlineExpired: false, requestID: 43,
                                      expectedRevision: 8, commandSent: true) == .poll,
      "retry waits until upload intervention clears")
print("Device mode protocol: \(checks) checks PASS")

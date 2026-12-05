#!/usr/bin/env python3
"""Exercise the actual monitor queue/cancellation methods with a paused BLE grant.

Only CoreBluetooth and unrelated app operations are mocked. Production Swift
methods are extracted verbatim, alongside the production protocol/intent gate.
No device transport or calibration values are touched.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "Sources/App/BluetoothMonitor.swift").read_text()


def method(signature):
    start = SOURCE.index(signature)
    opening = SOURCE.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (SOURCE[end] == "{") - (SOURCE[end] == "}")
        end += 1
    return SOURCE[start:end] + "\n"


PRELUDE = r'''
import Foundation
typealias CBUUID = Int
enum LinkState { case connected }
enum WriteType { case withResponse }
enum ModeReadiness { case ready }
enum DeviceOperationError: Error { case locked }
struct AccessState { var canOperate = true; func remaining(at: TimeInterval) -> TimeInterval { 86400 } }
struct Characteristic {}
@MainActor final class Transport {
 var state = LinkState.connected
 var writes: [Data] = []
 var persistentDraft = 19
 func writeValue(_ data: Data, for characteristic: Characteristic, type: WriteType) {
  writes.append(data)
  if data[1] == 2 { persistentDraft += 1 }
 }
 func readValue(for characteristic: Characteristic) {}
}
@MainActor final class Central { func cancelPeripheralConnection(_ p: Transport) {} }
@MainActor final class Monitor {
 static let target=1,timeSync=2,deviceAlias=3,wifiCommand=4,backupControl=5,modeCharacteristic=6,calibrationControlCharacteristic=7
 var operations: [(Int,Data?)] = []
 var activeOperation: Int?
 var peripheral: Transport? = Transport()
 var central: Central? = Central()
 var characteristics: [Int:Characteristic] = [7:Characteristic()]
 var pendingCalibrationCommand: NTCCalibrationCommand?
 var pendingCalibrationIntent: NTCCalibrationWriteIntent?
 var pendingCalibrationAttempt: NTCCalibrationAttempt?
 var calibrationCommandDispatched = false
 var calibrationAttemptGate = NTCCalibrationAttemptGate()
 var pendingComparisonCancellation: (id: UInt32,generation: UInt64)?
 var calibrationState: NTCCalibrationStatus? = fixture()
 var calibrationPrerequisiteMessage = ""
 var calibrationModeReadiness = ModeReadiness.ready
 var calibrationSessionValid = true
 var calibrationBusy = false
 var calibrationMessage = ""
 var calibrationDeadline: Date?
 var calibrationCommandGeneration: UInt32?
 var calibrationPoll: DispatchWorkItem?
 var connectionGeneration: UInt32 = 1
 var accessSupported = true, publicWriteAdmitted = false, preparingPublicWrite = false
 var publicWriteAdmission: (Int,Data?)?
 var publicAuthorizationSequence: UInt64=0, publicAuthorizationMode: UInt64?
 var publicAuthorizationTask: Task<Void,Never>?
 var modeBusy=false,modeAccessAdmitted=false
 var modeStartedAt: TimeInterval?
 var modeTransaction: UInt64=0,activeModeTransaction: UInt64?
 var operationState: AccessState? = AccessState()
 var accessWaiter: CheckedContinuation<Void,Error>?
 var operationTimeout: DispatchWorkItem?
 var status = "",operationMessage = "",wifiMessage = ""
 var pendingTarget: Int?,pendingWiFiCredentials: Int?
 var wifiBusy = false,timeSyncAttempts=0
 var screenNameDeadline: Date?
 func ensureOperationAccess() async throws {
  try await withCheckedThrowingContinuation { continuation in
   precondition(accessWaiter == nil);accessWaiter = continuation
  }
 }
 func refreshOperationState() async throws {}
 func refreshCalibration() {}
 func finishScreenNameWrite(_ message: String) {}
 func stopBackup(_ message: String) {}
 func finishMode(_ message: String) {}
 func recordMode(_ phase: String) {}
 func expireMode(_ transaction: UInt64) {}
 func resumeModeRecovery() {}
 func enqueue(_ uuid: Int,_ data: Data?) {operations.append((uuid,data));pump()}
'''

TESTS = r'''
 func releaseATT(_ uuid: Int) {finish(uuid)}
 func knownReadback() {finishCalibration("known readback")}
 func awaitGrant() async {
  for _ in 0..<100 {if accessWaiter != nil{return};await Task.yield()}
  preconditionFailure("Authorization did not pause")
 }
 func grant(fail: Bool = false) {
  let waiter=accessWaiter;accessWaiter=nil
  if fail {waiter?.resume(throwing: DeviceOperationError.locked)} else {waiter?.resume()}
 }
 func settle() async {for _ in 0..<100 {await Task.yield()}}
}
func put(_ value: UInt32,_ bytes: inout [UInt8],_ at: Int) {
 for i in 0..<4 {bytes[at+i]=UInt8(truncatingIfNeeded:value >> (8*i))}
}
func fixture(roundID: UInt32=0, phase: UInt8=0) -> NTCCalibrationStatus {
 var b=[UInt8](repeating:0,count:216)
 b[0]=3;b[1]=2;b[2]=3;b[3]=5
 put(7,&b,4);put(19,&b,8);put(123,&b,162);b[166]=120;b[168]=3
 b[170]=3;b[180]=phase;put(roundID,&b,184);put(7,&b,188);put(88,&b,192)
 return NTCCalibrationStatus(Data(b))!
}
@main struct QueueTests {
 @MainActor static func main() async {
  var checks=0
  // Cancel and page exit share this production revocation route, even when no
  // comparison ID exists because BEGIN_NEW is still behind authorization.
  for replace in [false, true] { for _ in ["cancel", "page exit"] {
   let m=Monitor(), now=ProcessInfo.processInfo.systemUptime
   let attempt=m.beginCalibrationAttempt(deadline:now+30)!
   m.beginCalibration(replaceDraft:replace,attempt:attempt)
   await m.awaitGrant();m.cancelCalibrationAttempt(attempt)
   m.grant();await m.settle()
   precondition(m.peripheral!.writes.isEmpty && m.peripheral!.persistentDraft==19)
   precondition(m.operations.isEmpty && !m.calibrationBusy);checks+=2
  } }
  // Timer expiration is enforced by the actual sender even before a delayed
  // UI timeout callback runs.
  for useStart in [false,true] {
   let m=Monitor();let attempt=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+0.02)!
   if useStart {_=m.startCalibrationComparison(point:0,attempt:attempt)}
   else {m.beginCalibration(replaceDraft:true,attempt:attempt)}
   await m.awaitGrant()
   try! await Task.sleep(for:.milliseconds(35));m.grant();await m.settle()
   precondition(m.peripheral!.writes.isEmpty && m.peripheral!.persistentDraft==19);checks+=1
  }
  for useStart in [false,true] {
   let m=Monitor();m.activeOperation=999
   let attempt=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+30)!
   if useStart {_=m.startCalibrationComparison(point:0,attempt:attempt)}
   else {m.beginCalibration(replaceDraft:true,attempt:attempt)}
   m.cancelCalibrationAttempt(attempt);m.releaseATT(999);await m.settle()
   precondition(m.peripheral!.writes.isEmpty && m.accessWaiter==nil && m.operations.isEmpty);checks+=1
  }
  // START that never left the queue must not become START-then-CANCEL.
  do {
   let m=Monitor();let attempt=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+30)!
   _=m.startCalibrationComparison(point:0,attempt:attempt);await m.awaitGrant()
   m.cancelCalibrationAttempt(attempt);m.grant();await m.settle()
   precondition(m.peripheral!.writes.isEmpty && m.pendingComparisonCancellation==nil);checks+=1
  }
  // Late success AND failure from old authorization cannot clear the new
  // attempt or lend it the obsolete authorization admission.
  for fail in [false,true] {
   let m=Monitor();let old=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+30)!
   m.beginCalibration(replaceDraft:true,attempt:old);await m.awaitGrant();m.cancelCalibrationAttempt(old)
   let fresh=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+30)!
   m.beginCalibration(replaceDraft:true,attempt:fresh)
   let freshRequest=m.pendingCalibrationCommand!.requestID
   m.grant(fail:fail);await m.awaitGrant()
   precondition(m.peripheral!.writes.isEmpty && m.calibrationBusy && m.pendingCalibrationCommand?.requestID==freshRequest)
   precondition(m.pendingCalibrationAttempt==fresh && m.calibrationAttemptGate.active==fresh);checks+=2
   m.cancelCalibrationAttempt(old) // late old page lifecycle callback is inert
   precondition(m.calibrationAttemptGate.active==fresh);checks+=1
   m.cancelCalibrationAttempt(fresh);m.grant();await m.settle()
   precondition(m.peripheral!.writes.isEmpty && m.peripheral!.persistentDraft==19);checks+=1
  }
  // BEGIN_NEW already handed to BLE remains an unknown/potentially applied
  // replacement. Cancellation must not pretend to restore it or enqueue START.
  do {
   let m=Monitor();m.activeOperation=999
   let attempt=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+30)!
   m.beginCalibration(replaceDraft:true,attempt:attempt)
   m.publicWriteAdmitted=true;m.publicWriteAdmission=(Monitor.calibrationControlCharacteristic,m.pendingCalibrationCommand!.data)
   m.releaseATT(999)
   m.cancelCalibrationAttempt(attempt)
   precondition(m.calibrationBusy && m.calibrationCommandDispatched && m.pendingCalibrationCommand?.opcode == .beginNew);checks+=1
   m.knownReadback();m.releaseATT(Monitor.calibrationControlCharacteristic);await m.settle()
   precondition(m.peripheral!.writes.map{$0[1]} == [2] && m.pendingComparisonCancellation==nil);checks+=1
   m.operationTimeout?.cancel()
  }
  // A genuinely dispatched START cannot be unsent. Keep its unknown outcome
  // pending, then issue a guarded CANCEL only when its own round is read back.
  do {
   let m=Monitor();m.activeOperation=999
   let attempt=m.beginCalibrationAttempt(deadline:ProcessInfo.processInfo.systemUptime+30)!
   let id=m.startCalibrationComparison(point:0,attempt:attempt)!
   m.publicWriteAdmitted=true;m.publicWriteAdmission=(Monitor.calibrationControlCharacteristic,m.pendingCalibrationCommand!.data)
   m.releaseATT(999)
   precondition(m.peripheral!.writes.map{$0[1]} == [7]);checks+=1
   m.cancelCalibrationAttempt(attempt)
   precondition(m.calibrationBusy && m.pendingCalibrationCommand?.requestID==id && m.pendingComparisonCancellation?.id==id);checks+=1
   m.calibrationState=fixture(roundID:id,phase:1)
   m.knownReadback();m.releaseATT(Monitor.calibrationControlCharacteristic)
   await m.awaitGrant();m.grant();await m.settle()
   precondition(m.peripheral!.writes.map{$0[1]} == [7,9] && m.peripheral!.persistentDraft==19);checks+=1
   m.operationTimeout?.cancel()
  }
  print("Calibration actual queue/attempt cancellation: \(checks) checks PASS")
 }
}
'''

names = ["func beginCalibrationAttempt(", "func completeCalibrationAttempt(",
         "func cancelCalibrationAttempt(", "func beginCalibration(replaceDraft:",
         "@discardableResult func startCalibrationComparison(",
         "func cancelCalibrationComparison(", "private func drainComparisonCancellation(",
         "private func startCalibration(", "private func finishCalibration(",
         "private func calibrationAttemptAllows(", "private func calibrationAuthorizationStillQueued(",
         "private func pump()", "private func finish(_ uuid:"]
with tempfile.TemporaryDirectory(prefix="vinlumis-attempt-queue-") as directory:
    directory = Path(directory)
    harness, binary = directory / "queue.swift", directory / "queue-tests"
    harness.write_text(PRELUDE + "\n".join(method(name) for name in names) + TESTS)
    subprocess.run(["swiftc", "-parse-as-library", "-module-cache-path", str(ROOT / "build/ModuleCache"),
                    str(ROOT / "Sources/Core/NTCCalibrationProtocol.swift"),
                    str(ROOT / "Sources/Core/SimpleCalibrationWizard.swift"), str(harness), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)

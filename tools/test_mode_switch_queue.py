#!/usr/bin/env python3
"""Run production mode transaction, queue, authorization and callback branches.

Only BLE transport, authorization I/O and unrelated calibration operations are
stubbed. DeviceModeConfirmation and every mode method are compiled unchanged.
The independent real 12-second timer is exercised once; no device is operated.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "Sources/App/BluetoothMonitor.swift").read_text()


def block(start):
    opening = SOURCE.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (SOURCE[end] == "{") - (SOURCE[end] == "}")
        end += 1
    return SOURCE[start:end] + "\n"


def method(signature):
    return block(SOURCE.index(signature))


def callback(signature):
    start = SOURCE.index(signature)
    return block(SOURCE.index("\n        if c.uuid == Self.modeCharacteristic {", start) + 1)


PRELUDE = r'''
import Foundation
typealias CBUUID = Int
enum LinkState { case connected }
enum WriteType { case withResponse }
enum DeviceUseMode: String {case temperature,decant,environment; var label: String {rawValue}}
enum DeviceOperationError: Error {case locked,unavailable}
enum ModeReadiness {case ready}
struct AccessState {var canOperate=true;var remainingSeconds:Double=300;func remaining(at:TimeInterval)->TimeInterval{remainingSeconds}}
struct Characteristic {let uuid:Int;var value:Data?=nil}
struct TestIdentity { let hardwareID:String }
struct ResearchBackup { static let shared=ResearchBackup(); func revokeBacklog(device:String)->Bool{true} }
@MainActor final class Transport {
 var state=LinkState.connected
 var sent:[(Int,Data?)]=[]
 func writeValue(_ data:Data,for c:Characteristic,type:WriteType){sent.append((c.uuid,data))}
 func readValue(for c:Characteristic){sent.append((c.uuid,nil))}
}
@MainActor final class Central {func cancelPeripheralConnection(_ p:Transport){}}
@MainActor final class Monitor {
 static let target=1,timeSync=2,deviceAlias=3,wifiCommand=4,backupControl=5,modeCharacteristic=6,calibrationControlCharacteristic=7,accessGrant=8,accessControl=9
 var ready=true,modeBusy=false,modeAccessAdmitted=false,modeRecoveryNeeded=false
 var modeSupported:Bool{ready}
 var modeState:DeviceModeState?=state()
 var modeMessage="",pendingMode:DeviceUseMode?,pendingModeRetry=false
 var pendingTemperatureUpload:Bool?
 var identity:TestIdentity?
 func updatePhoneRelayPolicy(blocked:Bool=false){}
 var modeDeadline:Date?,modePoll:DispatchWorkItem?,modeTimeout:DispatchWorkItem?
 var modeRequestID:UInt16?,modeExpectedRevision:UInt32?
 var modeCommandSent=false,modeObservingExistingTransition=false
 var modeTransaction:UInt64=0,activeModeTransaction:UInt64?,modeStartedAt:TimeInterval?
 var operations:[(Int,Data?)]=[],activeOperation:Int?
 var peripheral:Transport?=Transport(),central:Central?=Central()
 var characteristics:[Int:Characteristic]=Dictionary(uniqueKeysWithValues:(1...9).map{($0,Characteristic(uuid:$0))})
 var connectionGeneration:UInt32=1
 var publicWriteAdmitted=false,preparingPublicWrite=false,accessSupported=true
 var publicWriteAdmission:(Int,Data?)?
 var publicAuthorizationSequence:UInt64=0,publicAuthorizationMode:UInt64?
 var publicAuthorizationTask:Task<Void,Never>?,accessTask:Task<Void,Error>?
 var operationState:AccessState?=AccessState()
 var operationTimeout:DispatchWorkItem?,status="",operationMessage="",wifiMessage=""
 var pendingTarget:Int?,pendingWiFiCredentials:Int?,wifiBusy=false,timeSyncAttempts=0,screenNameDeadline:Date?
 var pendingCalibrationCommand:NTCCalibrationCommand?,pendingCalibrationIntent:NTCCalibrationWriteIntent?
 var pendingCalibrationAttempt:NTCCalibrationAttempt?,calibrationAttemptGate=NTCCalibrationAttemptGate()
 var calibrationCommandGeneration:UInt32?,calibrationCommandDispatched=false
 var calibrationState:NTCCalibrationStatus?,calibrationModeReadiness=ModeReadiness.ready,calibrationSessionValid=true
 var authorizationCalls=0,stateReads=0,pauseAuthorization=false
 var waiter:CheckedContinuation<Void,Error>?
 var events:[String]=[]
 func diagnose(_ event:String){events.append(event)}
 func ensureOperationAccess() async throws {
  authorizationCalls+=1
  if pauseAuthorization {try await withCheckedThrowingContinuation{waiter=$0}}
 }
 func refreshOperationState() async throws {stateReads+=1;if operationState==nil{operationState=AccessState()};operationState?.remainingSeconds=86400}
 func finishCalibration(_ s:String){}
 func finishScreenNameWrite(_ s:String){}
 func stopBackup(_ s:String){}
 func enqueue(_ uuid:Int,_ data:Data?){operations.append((uuid,data));pump()}
 func release(_ uuid:Int){finish(uuid)}
 func expire(){expireMode(modeTransaction)}
 func cancelTimers(){modeTimeout?.cancel();modePoll?.cancel();operationTimeout?.cancel()}
 func grant(fail:Bool=false){let w=waiter;waiter=nil;if fail{w?.resume(throwing:DeviceOperationError.locked)}else{w?.resume()}}
 func settle() async {for _ in 0..<100{await Task.yield()}}
 func awaitGrant() async {for _ in 0..<1000{if waiter != nil{return};await Task.yield()};preconditionFailure("no grant waiter")}
 func waitForRead() async {
  for _ in 0..<100 {
   if activeOperation==Self.modeCharacteristic,peripheral!.sent.last!.1==nil{return}
   try! await Task.sleep(for:.milliseconds(10))
  }
  preconditionFailure("no mode read")
 }
'''

TESTS = r'''
}
func state(desired:UInt8=2,applied:UInt8=2,pending:Bool=false,request:UInt16=7,revision:UInt32=10)->DeviceModeState{
 DeviceModeState(packet(desired:desired,applied:applied,pending:pending,request:request,revision:revision))!
}
func packet(desired:UInt8=2,applied:UInt8=2,pending:Bool=false,request:UInt16=7,revision:UInt32=10)->Data{
 var b=[UInt8](repeating:0,count:20);b[0]=1;b[1]=desired;b[2]=applied;b[3]=pending ? 1 : (applied==2 ? 2:0);b[5]=5
 b[6]=UInt8(truncatingIfNeeded:request);b[7]=UInt8(request>>8)
 for i in 0..<4{b[8+i]=UInt8(truncatingIfNeeded:revision>>(i*8))};return Data(b)
}
@main struct ModeQueueTests {
 @MainActor static func main() async {
  var checks=0
  func check(_ condition:Bool,_ message:String){precondition(condition,message);checks+=1}
  // A user transaction overtakes maintenance, never the in-flight ATT. A
  // fresh admission is shared only by its own write/readback sequence.
  do{
   let m=Monitor();defer{m.cancelTimers()}
   m.activeOperation=3;m.operations=[(1,nil),(2,nil)]
   m.setDeviceMode(.decant)
   check(m.peripheral!.sent.isEmpty,"in-flight ATT preempted")
   check(m.operations[0].0==6,"mode not prioritized")
   m.release(3);await m.settle()
   check(m.peripheral!.sent.first?.0==6 && m.peripheral!.sent.first?.1 != nil,"write delayed by maintenance")
   check(m.authorizationCalls==1 && m.stateReads==1,"initial admission absent")
   m.operations=[] // completion of unrelated maintenance is outside this fixture
   m.ackMode();await m.waitForRead()
   check(m.modeBusy && m.modeState?.applied == .temperature,"ACK claimed physical completion")
   m.readMode(packet(desired:1,applied:2,pending:true,request:8,revision:11))
   await m.waitForRead()
   check(m.authorizationCalls==1 && m.stateReads==1,"poll re-authorized")
   m.readMode(packet(desired:1,applied:1,request:8,revision:11))
   check(!m.modeBusy && m.modeState?.applied == .decant,"applied readback not completed")
   check(m.events.contains{$0.contains("phase=write_ack")} && m.events.contains{$0.contains("gas_stopped=false")},"timing diagnostics absent")
   m.setDeviceMode(.temperature);await m.settle()
   check(m.authorizationCalls==1 && m.stateReads==1 && m.events.contains{$0.contains("authorized_cached")},"valid connection lease was needlessly re-read")
  }
  // Unknown mode: authenticated read -> CAS write -> actual readback. A mode
  // transition already requested by the device needs reads only.
  do{
   let m=Monitor();defer{m.cancelTimers()};m.modeState=nil
   m.setDeviceMode(.decant);await m.settle()
   check(m.peripheral!.sent.first!.1==nil,"unknown mode wrote without revision")
   m.readMode(packet());await m.settle()
   check(m.peripheral!.sent.last!.1 != nil && m.stateReads==1,"unknown-mode extra access round trip")
  }
  do{
   let m=Monitor();defer{m.cancelTimers()};m.modeState=state(desired:1,applied:2,pending:true,request:8,revision:11)
   m.setDeviceMode(.decant);await m.waitForRead()
   check(m.peripheral!.sent.allSatisfy{$0.1==nil},"resent an existing transition")
  }
  // Actual timer ends UI wait even when authorization never completes; its
  // eventual result cannot send the canceled mode command.
  do{
   let m=Monitor();defer{m.cancelTimers()};m.pauseAuthorization=true
   let started=ProcessInfo.processInfo.systemUptime
   m.setDeviceMode(.decant);await m.awaitGrant()
   try! await Task.sleep(for:.seconds(12.15))
   check(!m.modeBusy && m.events.contains{$0.contains("phase=timeout")},"independent timeout absent")
   check(ProcessInfo.processInfo.systemUptime-started<13,"timeout unbounded")
   m.grant();await m.awaitGrant()
   check(m.peripheral!.sent.isEmpty && !m.modeBusy,"expired authorization sent mode")
   m.grant();await m.settle()
   check(m.peripheral!.sent.count==1 && m.peripheral!.sent.last!.1==nil,"bounded fresh recovery read missing")
   m.readMode(packet())
  }
  // Both success and denial from an expired authorization are inert after retry.
  for denied in [false,true]{
   let m=Monitor();defer{m.cancelTimers()};m.pauseAuthorization=true
   m.setDeviceMode(.decant);await m.awaitGrant();let old=m.modeTransaction;m.expire()
   m.setDeviceMode(.decant);let fresh=m.modeTransaction
   m.expireModeForTest(old)
   m.grant(fail:denied);await m.awaitGrant()
   check(m.modeBusy && m.modeTransaction==fresh && m.peripheral!.sent.isEmpty,"old grant damaged retry")
   m.grant();await m.settle()
   check(m.peripheral!.sent.count==1 && m.modeBusy,"retry failed to send")
  }
  // Lock denial remains authoritative; no command is sent or fake mode applied.
  do{
   let m=Monitor();defer{m.cancelTimers()};m.operationState?.canOperate=false
   m.setDeviceMode(.decant);await m.settle()
   check(!m.modeBusy && m.peripheral!.sent.isEmpty && m.modeState?.applied == .temperature,"lock bypassed")
  }
  // A valid cached connection lease sends promptly; firmware rejection still
  // wins and invalidates the cache before any retry can reuse it.
  do{
   let m=Monitor();defer{m.cancelTimers()};m.operationState?.remainingSeconds=86400
   m.setDeviceMode(.decant)
   check(m.peripheral!.sent.count==1 && m.authorizationCalls==0 && m.stateReads==0,"cached lease still waits for redundant permission RTT")
   check(m.modeBusy && m.modeState?.applied == .temperature,"cached admission faked applied mode")
   m.ackMode(error:DeviceOperationError.locked)
   check(!m.modeBusy && m.operationState==nil && m.modeState?.applied == .temperature,"firmware denial did not revoke local admission")
   m.setDeviceMode(.decant);await m.settle()
   check(m.authorizationCalls==1 && m.stateReads==1,"rejected cached lease was reused")
  }
  // Leases at/under the renewal threshold and absent membership use the real
  // authorization path. Cached locked state can never use the fast path.
  for remaining in [0.0,299.0,300.0]{
   let m=Monitor();defer{m.cancelTimers()};m.pauseAuthorization=true;m.operationState?.remainingSeconds=remaining
   m.setDeviceMode(.decant);await m.awaitGrant()
   check(m.peripheral!.sent.isEmpty,"expired/short lease bypassed authorization")
   m.grant(fail:true);await m.settle()
  }
  do{
   let m=Monitor();defer{m.cancelTimers()};m.operationState?.remainingSeconds=86400;m.operationState?.canOperate=false
   m.setDeviceMode(.decant);await m.settle()
   check(m.peripheral!.sent.isEmpty && m.stateReads==1,"cached lock bypassed access refresh")
  }
  // A priority mode write cannot borrow the previous queue item's admission.
  do{
   let m=Monitor();defer{m.cancelTimers()};m.publicWriteAdmitted=true;m.publicWriteAdmission=(1,Data([1]))
   m.setDeviceMode(.decant);await m.settle()
   check(m.authorizationCalls==1,"unrelated write admission reused")
  }
  // Timeout with an in-flight write: late ACK drains before retry's command,
  // without scheduling an old poll or confirming the new transaction.
  do{
   let m=Monitor();defer{m.cancelTimers()}
   m.setDeviceMode(.decant);await m.settle();m.expire();m.setDeviceMode(.decant)
   check(m.peripheral!.sent.count==1,"retried before old ATT drained")
   m.ackMode();await m.settle()
   check(m.peripheral!.sent.count==2 && m.modeBusy,"late ACK corrupted retry")
   check(m.events.filter{$0.contains("phase=write_ack")}.isEmpty,"old ACK was accepted")
  }
  // The equivalent late mode read cannot update the new attempt's state.
  do{
   let m=Monitor();defer{m.cancelTimers()}
   m.setDeviceMode(.decant);await m.settle();m.ackMode();await m.waitForRead()
   m.expire();m.setDeviceMode(.decant)
   m.readMode(packet(desired:1,applied:1,request:8,revision:11));await m.settle()
   check(m.modeState==nil && m.modeBusy,"stale read confirmed retry")
  }
  // After timeout the old read cannot establish state, but a new authenticated
  // read must recover an applied mode even when the user does not retry.
  do{
   let m=Monitor();defer{m.cancelTimers()}
   m.setDeviceMode(.decant);await m.settle();m.ackMode();await m.waitForRead();m.expire()
   check(m.modeState==nil && !m.modeBusy,"timeout retained false settled mode")
   m.readMode(packet(desired:1,applied:1,request:8,revision:11));await m.settle()
   check(m.modeState==nil && m.activeOperation==6 && m.peripheral!.sent.last!.1==nil,"new recovery read absent")
   m.readMode(packet(desired:1,applied:1,request:8,revision:11))
   check(m.modeState?.applied == .decant && !m.modeBusy,"completed hardware mode not recovered")
   check(m.events.filter{$0.contains("recovery_read_queued")}.count==1,"recovery was not bounded")
  }
  // Selecting the pre-timeout mode cannot be skipped as "already applied";
  // first obtain the fresh physical revision, then send the requested change.
  do{
   let m=Monitor();defer{m.cancelTimers()}
   m.setDeviceMode(.decant);await m.settle();m.expire();m.setDeviceMode(.temperature)
   check(m.modeBusy && m.pendingMode == .temperature,"stale mode caused early no-op")
   m.ackMode();await m.settle()
   m.readMode(packet(desired:1,applied:1,request:8,revision:11));await m.settle()
   check(m.peripheral!.sent.last!.1?[2]==2,"fresh CAS did not request original mode")
  }
  // Disconnect invalidates the generation and cancels independent deadlines.
  for denied in [false,true]{
   let m=Monitor();defer{m.cancelTimers()};m.pauseAuthorization=true
   m.setDeviceMode(.decant);await m.awaitGrant();m.disconnectForTest()
   m.grant(fail:denied);await m.settle()
   check(!m.modeBusy && m.peripheral!.sent.isEmpty && m.modeTimeout==nil,"late disconnected authorization escaped")
  }
  // Real protocol conflict stays visible rather than optimistically succeeding.
  do{
   let m=Monitor();defer{m.cancelTimers()}
   m.setDeviceMode(.decant);await m.settle();m.ackMode();await m.waitForRead()
   m.readMode(packet(desired:3,applied:3,request:9,revision:12))
   check(!m.modeBusy && m.modeMessage.contains("其他控制端"),"conflict lost")
  }
  do {
   let m=Monitor();defer{m.cancelTimers()}
   var off=packet();off[3]=128|8|2;m.modeState=DeviceModeState(off)
   m.setTemperatureUpload(true);await m.settle()
   check(m.peripheral!.sent.last!.1?[1]==3 && m.peripheral!.sent.last!.1?[2]==1,"opt-in did not use authorized upload opcode")
   m.ackMode();await m.waitForRead()
   check(m.modeBusy && !m.modeState!.temperatureUploadEnabled,"ATT ACK falsely enabled upload")
   var on=packet(request:8,revision:11);on[3]=128|64|2;m.readMode(on)
   check(!m.modeBusy && m.modeState!.temperatureUploadEnabled,"device readback did not confirm ON")
   m.setTemperatureUpload(false);await m.settle();m.ackMode();await m.waitForRead()
   var stopping=packet(request:9,revision:12);stopping[3]=128|2;m.readMode(stopping)
   check(m.modeBusy,"OFF confirmed without actual driver stop")
   await m.waitForRead();stopping[3]=128|8|2;m.readMode(stopping)
   check(!m.modeBusy && m.modeMessage.contains("Wi-Fi 已停止"),"actual OFF did not complete")
  }
  print("Mode actual queue/authorization/timer/callback: \(checks) checks PASS")
 }
}
'''

names = ["func setDeviceMode(", "func setTemperatureUpload(", "func retryModeWiFi()", "private func beginModeTransaction()",
         "private func recordMode(", "private func expireMode(", "private func resumeModeRecovery()", "private func enqueueMode(",
         "private func scheduleModeRead(", "private func finishMode(", "private static func modeDescription(",
         "private func calibrationAttemptAllows(", "private func calibrationAuthorizationStillQueued(",
         "private func pump()", "private func finish(_ uuid:"]
read = """func readMode(_ data: Data, error: Error? = nil) {
 let c = Characteristic(uuid: Self.modeCharacteristic, value: data)
 let modeCallback = activeModeTransaction
 defer { finish(c.uuid) }
""" + callback("func peripheral(_ p: CBPeripheral, didUpdateValueFor") + "}\n"
write = """func ackMode(error: Error? = nil) {
 let c = Characteristic(uuid: Self.modeCharacteristic)
 let modeCallback = activeModeTransaction
 defer { finish(c.uuid) }
""" + callback("func peripheral(_ p: CBPeripheral, didWriteValueFor") + "}\n"
# Keep the production disconnect mode/task cancellation prefix, then simulate
# the remaining unrelated transport teardown rather than mocking dozens of UI fields.
reset = method("private func clearConnection()")
reset = reset[reset.index("\n") + 1:reset.index("        completeAccess(")]
disconnect = "func disconnectForTest() {\n" + reset + """
 connectionGeneration &+= 1; preparingPublicWrite=false;publicWriteAdmitted=false
 operations=[];activeOperation=nil;modeBusy=false;ready=false
}
func expireModeForTest(_ transaction:UInt64){expireMode(transaction)}
"""
with tempfile.TemporaryDirectory(prefix="vinlumis-mode-queue-") as directory:
    directory = Path(directory)
    harness, binary = directory / "queue.swift", directory / "queue-tests"
    harness.write_text(PRELUDE + "\n".join(method(n) for n in names) + read + write + disconnect + TESTS)
    subprocess.run(["swiftc", "-parse-as-library", "-module-cache-path", str(ROOT / "build/ModuleCache"),
                    str(ROOT / "Sources/Core/DeviceModeProtocol.swift"),
                    str(ROOT / "Sources/Core/NTCCalibrationProtocol.swift"),
                    str(ROOT / "Sources/Core/SimpleCalibrationWizard.swift"), str(harness), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)

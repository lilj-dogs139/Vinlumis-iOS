"""Execute production AppModel mode/end methods with a deterministic BLE transport."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
source = (root/'Sources/App/AppModel.swift').read_text()

def method(marker):
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end].replace('private func ', 'func ', 1)

methods = '\n'.join(method(marker) for marker in (
    'func setUseMode(_ value:', 'private func reconcileDetailMode()',
    'func endWineObservation(approved:', 'var presentationUseMode:', 'var canStartWineObservation:'))
test = r'''
import Foundation
func state(_ desired: UInt8, _ applied: UInt8, _ flags: UInt8 = 0) -> DeviceModeState {
    DeviceModeState(Data([1, desired, applied, flags, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))!
}
final class Transport {
    var modeState: DeviceModeState? = state(2, 2, 2)
    var modeSupported = true, modeBusy = false, calibrationSessionActive = false, calibrationBusy = false
    var requests: [DeviceUseMode] = []
    func setDeviceMode(_ value: DeviceUseMode) { requests.append(value); modeBusy = true }
}
final class Model {
    var isActive = true, observingWine = false
    var wineIdentityRevoked = false, cloudHardwareID: String? = "fixture"
    var bluetooth = Transport()
    var detailModeError = ""
    var retryDetailMode: DeviceUseMode?, pendingDetailMode: DeviceUseMode?
    var manualUseMode: DeviceUseMode? = .temperature
    var saved = 0, ended = 0
    var observationIdentity: DeviceDetailPolicy.ObservationIdentity? = .init(recordID: "one", revision: 2, owner: "a")
    var settledUseMode: DeviceUseMode? { DeviceDetailPolicy.settledMode(bluetooth.modeState, busy: bluetooth.modeBusy) }
    var appliedUseMode: DeviceUseMode? { bluetooth.modeState?.applied }
    func save() { saved += 1 }
    func updateActivity(source: String) {}
    func endWineObservation() { ended += 1; observingWine = false }
    //PRODUCTION_METHODS
}
var checks = 0
func check(_ value: @autoclosure () -> Bool, _ label: String) { precondition(value(), label); checks += 1 }
let accepted = Model()
accepted.setUseMode(.decant)
check(accepted.bluetooth.requests == [.decant], "one requested mode")
check(accepted.presentationUseMode == .decant && accepted.appliedUseMode == .temperature, "tap changes page immediately without changing hardware state")
check(!accepted.canStartWineObservation && accepted.settledUseMode == nil, "pending page cannot start wine or claim settled hardware")
check(accepted.manualUseMode == .temperature && accepted.saved == 0, "queued request never persists phone-only selection")
accepted.reconcileDetailMode()
check(accepted.pendingDetailMode == .decant, "pending async request is retained")
accepted.setUseMode(.environment)
check(accepted.bluetooth.requests == [.decant], "second tap cannot enqueue another request")
check(accepted.presentationUseMode == .decant, "blocked duplicate tap cannot change pending page")
accepted.bluetooth.modeState = state(1, 2, 1)
accepted.reconcileDetailMode()
check(accepted.manualUseMode == .temperature, "desired readback does not acknowledge applied mode")
check(!accepted.canStartWineObservation, "desired without applied cannot start observation")
accepted.bluetooth.modeState = state(1, 1); accepted.bluetooth.modeBusy = false
accepted.reconcileDetailMode()
check(accepted.manualUseMode == .decant && accepted.saved == 1, "confirmed readback persists exactly once")
check(accepted.retryDetailMode == nil && accepted.detailModeError.isEmpty, "successful ack clears request error")
check(accepted.presentationUseMode == .decant && accepted.canStartWineObservation, "confirmed decant now enables start")
accepted.reconcileDetailMode()
check(accepted.saved == 1, "duplicate callback cannot save again")
let failed = Model(); failed.setUseMode(.decant); failed.bluetooth.modeBusy = false; failed.reconcileDetailMode()
check(failed.manualUseMode == .temperature && failed.saved == 0, "failure preserves original preference")
check(!failed.detailModeError.isEmpty && failed.retryDetailMode == .decant, "failure offers explicit retry")
check(failed.presentationUseMode == .temperature && !failed.canStartWineObservation, "failure restores truthful physical mode and disabled start")
failed.setUseMode(.decant)
check(failed.bluetooth.requests.count == 2 && failed.detailModeError.isEmpty, "user retry starts one fresh attempt")
check(failed.presentationUseMode == .decant && !failed.canStartWineObservation, "retry switches page immediately but cannot operate hardware-dependent start")
failed.bluetooth.modeState = state(2, 2, 2);failed.reconcileDetailMode()
check(failed.presentationUseMode == .decant && failed.pendingDetailMode == .decant, "old read during retry cannot roll pending navigation back")
let disconnected = Model(); disconnected.setUseMode(.decant)
disconnected.bluetooth.modeState = nil; disconnected.bluetooth.modeBusy = false; disconnected.reconcileDetailMode()
check(disconnected.saved == 0 && !disconnected.detailModeError.isEmpty, "disconnect cannot acknowledge")
check(disconnected.presentationUseMode == nil && !disconnected.canStartWineObservation, "unknown physical mode cannot pretend successful page selection")
let passive = Model(); passive.bluetooth.modeState = state(1, 1); passive.reconcileDetailMode()
check(passive.saved == 0 && passive.manualUseMode == .temperature, "passive reads do not overwrite saved choices")
let archived = Model(); archived.observingWine = true
archived.setUseMode(.temperature)
check(archived.bluetooth.requests == [.temperature] && archived.ended == 0 && archived.observingWine,
      "legacy wine record does not block temperature or get closed")
check(archived.pendingDetailMode == .temperature && archived.saved == 0, "temperature mode awaits hardware acknowledgement")
let active = Model(); active.observingWine = true
let approved = active.observationIdentity!
active.endWineObservation(approved: .init(recordID: "one", revision: 1, owner: "a"), thenSwitchTo: .temperature)
check(active.ended == 0 && active.bluetooth.requests.isEmpty, "stale record revision rejected")
active.endWineObservation(approved: .init(recordID: "one", revision: 2, owner: "b"), thenSwitchTo: .temperature)
check(active.ended == 0, "wrong owner rejected")
active.bluetooth.modeSupported = false
active.endWineObservation(approved: approved, thenSwitchTo: .temperature)
check(active.ended == 0, "lost connection before approval preserves observation")
active.bluetooth.modeSupported = true
active.endWineObservation(approved: approved, thenSwitchTo: .temperature)
check(active.ended == 1 && active.bluetooth.requests == [.temperature], "explicit approved end precedes switch")
active.endWineObservation(approved: approved, thenSwitchTo: .temperature)
check(active.ended == 1 && active.bluetooth.requests.count == 1, "double approval cannot end or resend")
let retired = Model(); retired.isActive = false; retired.setUseMode(.decant)
check(retired.bluetooth.requests.isEmpty, "retired account model cannot send")
let calibrating = Model(); calibrating.bluetooth.calibrationSessionActive = true; calibrating.setUseMode(.decant)
check(calibrating.bluetooth.requests.isEmpty, "local active calibration prevents switching")
calibrating.bluetooth.calibrationSessionActive = false; calibrating.bluetooth.calibrationBusy = true
calibrating.setUseMode(.decant)
check(calibrating.bluetooth.requests.isEmpty, "queued calibration also prevents switching")
check(calibrating.presentationUseMode == .temperature && calibrating.pendingDetailMode == nil, "calibration lock also preserves presentation")
let leaveDecant=Model();leaveDecant.bluetooth.modeState=state(1,1);leaveDecant.manualUseMode = .decant
leaveDecant.setUseMode(.temperature)
check(leaveDecant.presentationUseMode == .temperature && leaveDecant.appliedUseMode == .decant, "reverse page navigation is immediate too")
check(!leaveDecant.canStartWineObservation && leaveDecant.settledUseMode == nil, "reverse pending cannot use actual decant to start a conflicting observation")
print("Actual detail coordinator: \(checks) checks PASS")
'''.replace('//PRODUCTION_METHODS', methods)
directory = root/'build/tests/detail-coordinator'
directory.mkdir(parents=True, exist_ok=True)
(directory/'main.swift').write_text(test)
files = ['Sources/Shared/ProbeLamp.swift', 'Sources/Shared/FleetActivityDevice.swift', 'Sources/Shared/GasTrend.swift',
         'Sources/Shared/SensorActivity.swift', 'Sources/Shared/DecantActivityDevice.swift',
         'Sources/Core/DeviceModeProtocol.swift', 'Sources/Core/DeviceDetailPolicy.swift']
subprocess.run(['swiftc', '-module-cache-path', str(root/'build/ModuleCache'),
                *[str(root/f) for f in files], str(directory/'main.swift'), '-o', str(directory/'test')], check=True)
subprocess.run([str(directory/'test')], check=True)

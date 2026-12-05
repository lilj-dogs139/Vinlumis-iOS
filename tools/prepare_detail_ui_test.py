"""Create an isolated simulator harness using the production detail views.

Launch with --fixture=temperature|decant-ready|decant-running|settings|stale|switching.
Existing timer cases: settings-orphan, settings-remote-ended, timer-orphan,
timer-remote-ended, timer-expired.
Upload cases: upload-off, upload-on, upload-legacy, upload-offline.
The injected Bluetooth setter exists only in this separately generated app.
"""
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

source = Path(__file__).resolve().parents[1]
target = Path(sys.argv[1])
target.mkdir(parents=True, exist_ok=False)
for name in ('Sources', 'Resources', 'tools'):
    shutil.copytree(source/name, target/name)
# Project generation expects the sibling trend source; copy only this fixture's assets.
(target.parent/'statistics-web').mkdir(exist_ok=True)
for name in ('trend.js', 'stats.css'):
    destination = target.parent/'statistics-web'/name
    if not destination.exists():
        shutil.copyfile(source/'Resources/Trend'/name, destination)
shutil.copyfile(source/'Tests/DeviceDetailUITestApp.swift', target/'Sources/App/VinlumisApp.swift')
bluetooth = target/'Sources/App/BluetoothMonitor.swift'
text = bluetooth.read_text()
original = 'var modeSupported: Bool { ready && characteristics[Self.modeCharacteristic] != nil }'
assert text.count(original) == 1
text = text.replace(original, 'var modeSupported: Bool { ready }')
powered_on = 'var isPoweredOn: Bool { central?.state == .poweredOn }'
assert text.count(powered_on) == 1
text = text.replace(powered_on, 'var isPoweredOn: Bool { true }')
central_init = '''central = CBCentralManager(delegate: self, queue: .main,
            options: deviceID.map { [CBCentralManagerOptionRestoreIdentifierKey: "vinlumis.device." + $0.uuidString] })'''
assert text.count(central_init) == 1
text = text.replace(central_init, 'central = nil // isolated simulator fixture has no radio')
text += '''
// Simulator harness only. The production candidate has no synthetic state setter.
extension BluetoothMonitor {
    func installLayoutMode(name: String) {
        let mode: UInt8 = name.hasPrefix("decant") ? 1 : 2
        let desired: UInt8 = name == "switching" ? 1 : mode
        var flags: UInt8 = name == "switching" ? 1 : mode == 2 ? 2 : 0
        if name == "upload-off" { flags |= 128 | 8 }
        if name == "upload-on" { flags |= 128 | 64 }
        modeState = DeviceModeState(Data([1, desired, mode, flags, 0, 5, 0, 0] + bytes32(7) + bytes32(0) + bytes32(0)))
        modeBusy = name == "switching"; ready = name != "upload-offline"
        readyAt = ready ? Date() : nil
        status = ready ? "布局测试：模拟蓝牙已连接" : "布局测试：模拟设备离线"
        // Populate the same readback and local-operation state as a confirmed
        // connection. The fixture has no peripheral, central or device identity.
        operationState = ready ? DeviceOperationState(
            Data([1, 3] + bytes32(7) + bytes32(3600) + bytes32(86400)),
            uptime: ProcessInfo.processInfo.systemUptime) : nil
        operationMessage = ready ? "布局测试：模拟操作许可有效" : ""
        if let state = modeState { modeMessage = Self.modeDescription(state) }
        if name == "upload-offline" {
            modeState = nil
            modeMessage = "设备离线，连接后读取上传设置"
        }
        if name == "upload-off" || name == "upload-on" {
            // These are the production Toggle's exact eligibility conditions.
            let state = modeState!
            precondition(ready && modeSupported && !modeBusy &&
                !state.isTransitionPending && state.applied == .temperature &&
                state.desired == .temperature && state.supportsTemperatureUpload)
            precondition(operationState?.canOperate == true)
            precondition(state.temperatureUploadEnabled == (name == "upload-on"))
            precondition(name != "upload-off" || state.isWiFiDriverStopped)
        }
    }
}
'''
bluetooth.write_text(text)
subprocess.run([sys.executable, str(target/'tools/generate_project.py')], check=True)
path = target/'Vinlumis.xcodeproj/project.pbxproj'
project = plistlib.loads(path.read_bytes())
for obj in project['objects'].values():
    settings = obj.get('buildSettings', {})
    if 'PRODUCT_BUNDLE_IDENTIFIER' in settings:
        settings['PRODUCT_BUNDLE_IDENTIFIER'] = settings['PRODUCT_BUNDLE_IDENTIFIER'].replace('com.vinlumis.ios','com.vinlumis.layouttest88')
path.write_bytes(plistlib.dumps(project))
# Keep simulator caches, keychain service names and groups independent too.
for file in [*target.glob('*.plist'), *target.glob('*.entitlements'), *(target/'Sources').rglob('*.swift')]:
    text = file.read_text()
    file.write_text(text.replace('com.vinlumis.ios', 'com.vinlumis.layouttest88'))
print(target)

// Isolated simulator entry, copied by prepare_detail_ui_test.py. Not a release target.
import SwiftUI

@main struct DeviceDetailUITestApp: App {
    @StateObject private var model: AppModel
    @StateObject private var hermes = HermesClient()
    private let fixture: String
    init() {
        let name = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--fixture=") })?
            .replacingOccurrences(of: "--fixture=", with: "") ?? "temperature"
        fixture = name
        let now = Date(), onset = now.addingTimeInterval(-1320)
        let device = RegisteredDevice(id: UUID(uuidString: "A0000000-0000-0000-0000-000000000084")!,
            name: "V03FFFFFFFF", identity: DeviceIdentity(number: 3, hardwareID: "FFFFFFFFFFFF"))
        let wine = WineIdentity(producer: "示例酒庄", wineName: "黑皮诺", vintage: "2023")
        var record = ClientWineRecord(recordID: "fixture-84", deviceID: "i53_ffffffffffff", wine: wine,
            source: "manual", onset: onset, confirmedAt: onset, owner: "synthetic", syncedRevision: 1)
        if name.contains("remote-ended") { record.end(at: now.addingTimeInterval(-60)) }
        var session = WineSession()
        let segment = UUID()
        session.points = (0..<90).map { index in
            let value = 15.2 - Double(index) * 0.022
            return WinePoint(date: now.addingTimeInterval(Double(index - 90) * 15),
                p1: value - 0.1, p2: value + 0.1, room: 24, segment: segment)
        }
        if name == "decant-running" || name.contains("orphan") || name.contains("remote-ended") || name == "timer-expired" {
            session.decantStarted = now.addingTimeInterval(-300); session.decantMinutes = 30
        }
        if name == "timer-expired" { session.decantStarted = now.addingTimeInterval(-1900) }
        let saved = AppModel.Saved(device: device.id.uuidString, session: session,
            wineRecords: name == "decant-running" || name.contains("remote-ended") ? [record] : [], wineUserID: "synthetic")
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! JSONEncoder().encode(saved).write(to: DeviceAccountStorage(directory: dir, account: nil).sessionURL(device.id))
        let instance = AppModel(device: device)
        _ = instance.receiver.temperature(try! TemperaturePacket(Data([1,7] + bytes32(4) + bytes32(1) + bytes32(5000) + [130,0,134,0,240,0])))
        _ = instance.receiver.health(try! HealthPacket(Data([1,1] + bytes32(4) + bytes32(1) + bytes32(5000) + bytes32(1) + [7,0])),
            at: name == "stale" ? now.addingTimeInterval(-100) : now)
        instance.bluetooth.installLayoutMode(name: name)
        _model = StateObject(wrappedValue: instance)
    }
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if fixture.hasPrefix("upload-") {
                    TemperatureUploadSettings(bluetooth: model.bluetooth)
                } else if fixture.hasPrefix("settings") {
                    SettingsView(model: model, bluetooth: model.bluetooth, deviceName: "驭酒仪 03", hardwareTail: "FFFF",
                                 sourceLabel: "蓝牙连接", client: hermes, deviceID: model.cloudHardwareID)
                } else if fixture.hasPrefix("timer-") {
                    ExistingTastingReminderSettings(model: model)
                } else { MonitorView(model: model, hermes: hermes) }
            }.safeAreaInset(edge: .bottom) {
                Text("布局测试 · 合成数据 · 未连接设备").font(.caption2)
                    .frame(maxWidth: .infinity).padding(4).background(.yellow.opacity(0.2))
            }
        }
    }
}

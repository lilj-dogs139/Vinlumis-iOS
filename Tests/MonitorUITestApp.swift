// Copied into a separate simulator-only app by tools/prepare_detail_ui_test.py.
// Never included in the Vinlumis release target; no fleet/polling or real account.
import SwiftUI

@main struct MonitorUITestApp: App {
    @StateObject private var model: AppModel
    @StateObject private var hermes = HermesClient()
    init() {
        let now = Date(), onset = now.addingTimeInterval(-7800)
        let device = RegisteredDevice(id: UUID(uuidString: "A0000000-0000-0000-0000-000000000042")!,
            name: "V01FFFFFFFF", identity: DeviceIdentity(number: 1, hardwareID: "FFFFFFFFFFFF"))
        let wine = WineIdentity(producer: "Thomas Bouley", wineName: "Auxey-Duresses Les Boutonniers", vintage: "2023")
        let record = ClientWineRecord(recordID: "fixture-42", deviceID: "i53_ffffffffffff", wine: wine, source: "manual",
            onset: onset, confirmedAt: onset, owner: "synthetic", syncedRevision: 1)
        let indices = Array(0..<24).filter { !(9...12).contains($0) }
        let points: [ObservationHistory.Point] = indices.map { i in
            let offset = Double(i)*300, value = 12.0 + sin(Double(i)/5.0)*14.0 + Double(i)/2.0
            return .init(start: onset.addingTimeInterval(offset), at: onset.addingTimeInterval(offset+290),
                         value: value, segment: i<9 ? "a" : "b", isolated: false)
        }
        let history = ObservationHistory(userID: "synthetic", deviceID: record.deviceID, observationID: record.recordID,
            revision: 1, onset: onset, queriedAt: now, metric: ObservationHistory.supportedMetric, referenceID: "synthetic",
            status: "available", points: points, gaps: [.init(start: points[8].at, end: points[9].start)],
            lastSampleAt: points.last?.at, coverageStart: onset, coverageEnd: points.last?.at, sourceWindowHours: 72, truncated: false)
        var session = WineSession(); session.wine = wine
        session.decantStarted = now.addingTimeInterval(-155); session.decantMinutes = 60
        let state = AppModel.Saved(device: device.id.uuidString, session: session, wineRecords: [record],
            wineUserID: "synthetic", observationHistories: [history])
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! JSONEncoder().encode(state).write(to: dir.appendingPathComponent("wine-"+device.id.uuidString+".json"))
        _model = StateObject(wrappedValue: AppModel(device: device))
    }
    var body: some Scene {
        WindowGroup {
            NavigationStack { MonitorView(model: model, hermes: hermes) }
                .safeAreaInset(edge: .bottom) { Text("布局测试 · 合成数据 · 未连接设备").font(.caption2).frame(maxWidth: .infinity).padding(4).background(.yellow.opacity(0.2)) }
        }
    }
}

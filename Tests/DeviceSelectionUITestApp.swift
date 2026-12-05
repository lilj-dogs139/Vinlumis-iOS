// Synthetic-only simulator harness. No real account, Bluetooth or server writes.
import SwiftUI

final class SelectionFixture: URLProtocol {
    static var offline = false
    static var revoked = false
    static var delay = 0.0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if Self.delay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay) { self.reply() } }
        else { reply() }
    }
    func reply() {
        guard !Self.offline else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let owner = request.value(forHTTPHeaderField: "Cookie")?.components(separatedBy: "=").last ?? "alice"
        let now = Date().timeIntervalSince1970
        let ids = ["i53_ac276ed2f714", "i53_ac276ed30060", "i53_ac276ed300ac"]
        let rows: [[String: Any]] = ids.enumerated().compactMap { index, id in
            if Self.revoked && index == 2 { return nil }
            let points: [[String: Any]] = (0..<120).filter { !(50..<57).contains($0) }.map { i in
                let stamp = (now - Double(120-i)*60)*1000
                return ["start_ms":stamp,"end_ms":stamp+60000,"time_ms":stamp+30000,
                    "gas_response_log10":NSNull(),"gas_comparable_log10_ohm":6.5+sin(Double(i)/12)*0.025,
                    "gas_comparable_steps":[0,4,5,6,7,8,9],"gas_quality":"ready",
                    "sensor_temperature_c":26.0,"humidity_pct":55.0,"comparable_steps":0,
                    "complete_cycles":1,"received_records":10,"identity":["fixture",id],
                    "segment_id":id,"state":"air"]
            }
            return ["device_id":id,"number":String(format:"%02d",index+1),
                "latest_pair":["average":26.0+Double(index)/10,"captured_ms":(now-90)*1000],
                "latest_capture_ms":(now-60)*1000,"activity_timeline":["points":points]]
        }
        var body: [String: Any]
        if request.url!.path.hasSuffix("/api/snapshot") {
            body = ["source":"Hermes PostgreSQL","generated_at_ms":floor(now/60)*60000,"devices":rows]
        } else if request.url!.path.hasSuffix("/auth/me") { body = ["user_id":owner] }
        else { body = ["viewerID":owner,"leaseSeconds":20,"devices":[]] }
        let data = try! JSONSerialization.data(withJSONObject: body)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type":"application/json","Cache-Control":"no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct DeviceSelectionUITestApp: App {
    @StateObject private var fleet = FleetModel()
    @State private var result = "验证中"
    @State private var picker = ProcessInfo.processInfo.arguments.contains("--picker")
    private var detail: Bool { ProcessInfo.processInfo.arguments.contains("--detail") }
    var body: some Scene {
        WindowGroup {
            Group {
                if detail {
                    NavigationStack { StatisticsDeviceView(store: fleet.statisticsDevices,
                        client: fleet.hermes, deviceID: "i53_ac276ed300ac") }
                } else { FleetView(fleet: fleet) }
            }.sheet(isPresented: $picker) {
                DevicePickerView(selection: fleet.displaySelection,
                    options: fleet.statisticsDevices.devices(at: Date()).map {
                        .init(id: $0.selectionID, title: $0.name, code: $0.number, subtitle: "尾号 \($0.suffix) · 服务器")
                    }, pendingFourth: true)
            }.safeAreaInset(edge: .bottom) {
                HStack {
                    Text("合成测试 · \(result)").font(.caption2)
                    Button("切换账号") { fleet.hermes.fixtureLogin(fleet.hermes.userID == "alice" ? "bob" : "alice") }
                        .font(.caption2)
                }.padding(6).background(.yellow.opacity(0.1))
            }.task {
                fleet.hermes.fixtureLogin("alice")
                if ProcessInfo.processInfo.arguments.contains("--skip-checks") { result = "已验证" }
                else { await verify() }
                await fleet.statisticsDevices.refresh(force: true)
                await fleet.sharedDevices.refresh()
                if ProcessInfo.processInfo.arguments.contains("--only-third") {
                    fleet.displaySelection.switchAccount("alice")
                    fleet.displaySelection.setVisible("device:i53_ac276ed2f714", false)
                    fleet.displaySelection.setVisible("device:i53_ac276ed30060", false)
                    fleet.displaySelection.setVisible("device:i53_ac276ed300ac", true)
                }
            }
        }
    }
    @MainActor private func verify() async {
        let client = HermesClient(); client.fixtureLogin("alice")
        let store = StatisticsDeviceStore(client: client)
        let suite = "selection-fixture-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var checks = 0
        func check(_ value: Bool) { precondition(value); checks += 1 }
        let selection = DeviceSelectionStore(defaults: defaults); selection.switchAccount("alice")
        await store.refresh(force: true)
        check(store.devices(at: Date()).map(\.number) == ["01","02","03"])
        let ids = store.devices(at: Date()).map(\.selectionID)
        selection.setVisible(ids[0], false); selection.focus(ids[2])
        let restored = DeviceSelectionStore(defaults: defaults); restored.switchAccount("alice")
        check(restored.preference == selection.preference)
        restored.switchAccount("bob"); check(restored.preference == .init())
        restored.switchAccount("alice"); check(restored.preference == selection.preference)
        SelectionFixture.revoked = true; await store.refresh(force: true)
        check(store.devices(at: Date()).map(\.number) == ["01","02"])
        SelectionFixture.revoked = false; await store.refresh(force: true)
        check(store.devices(at: Date()).count == 3)
        SelectionFixture.offline = true; await store.refresh(force: true)
        check(store.devices(at: Date()).count == 3)
        check(store.devices(at: Date().addingTimeInterval(76)).isEmpty)
        check(store.knownDevices().map(\.number) == ["01", "02", "03"])
        SelectionFixture.offline = false; await store.refresh(force: true)
        check(store.devices(at: Date()).count == 3)
        SelectionFixture.delay = 0.25
        let late = Task { await store.refresh(force: true) }
        try? await Task.sleep(for: .milliseconds(60)); store.reset(); await late.value
        check(store.catalog == nil)
        SelectionFixture.delay = 0
        await store.refresh(force: true); client.fixtureLogin("bob")
        check(store.devices(at: Date()).isEmpty)
        await store.refresh(force: true)
        check(store.catalog?.viewerID == "bob")
        result = "\(checks) 项通过"
        try? Data(result.utf8).write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("checks.txt"))
    }
}

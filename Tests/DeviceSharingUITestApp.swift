// Isolated simulator fixture: no real device, identity, credentials, or network.
import SwiftUI

final class DeviceSharingFixture: URLProtocol {
    static var enabled = true
    static var revision = 1
    static var offline = false
    static let id = "30000000-0000-0000-0000-000000000048"
    static let start = Date().timeIntervalSince1970 - 7200
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard !Self.offline else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let user = request.value(forHTTPHeaderField: "Cookie")?.components(separatedBy: "=").last ?? "bob"
        var input = request.httpBody ?? Data()
        if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; input.append(buffer, count: n) }
        }
        let body = (try? JSONSerialization.jsonObject(with: input)) as? [String:Any] ?? [:]
        let path = request.url!.path
        var status = 200; var result: [String:Any] = [:]
        let key = "synthetic-selected-"+user
        if path.hasSuffix("/update") { Self.enabled = body["enabled"] as? Bool ?? false; Self.revision += 1 }
        if path.hasSuffix("/follow") { UserDefaults.standard.set(body["selected"] as? Bool ?? false, forKey: key) }
        let selected = UserDefaults.standard.bool(forKey: key)
        let permissions: [String:Any] = ["readOnly":true,"allowDownload":false,"allowControl":false]
        let device: [String:Any] = ["id":Self.id,"revision":Self.revision,"available":Self.enabled,
            "selected":selected,"isOwner":user=="alice","deviceName":Self.enabled ? "驭酒仪 01":"共享设备",
            "ownerName":Self.enabled ? "林先生":"","stateLabel":Self.enabled ? "控温中":"共享已关闭",
            "temperature":Self.enabled ? 13.2:NSNull(),"confirmedAt":Date().timeIntervalSince1970,
            "permissions":permissions,"ownershipNotice":"数据归所有者所有 · 仅供观察 · 不可下载"]
        if path.hasSuffix("/status") || path.hasSuffix("/update") {
            result = ["viewerID":user,"deviceID":"i53_ac276ed2f714","scope":"device","enabled":Self.enabled,"revision":Self.revision,"shareID":Self.id]
        } else if path.hasSuffix("/follow") {
            result = ["viewerID":user,"shareID":Self.id,"selected":selected]
        } else if path.hasSuffix("/list") || path.hasSuffix("/following") {
            result = ["viewerID":user,"leaseSeconds":20,"devices":(path.hasSuffix("/following") ? selected:Self.enabled) ? [device]:[]]
        } else if path.hasSuffix("/detail") && Self.enabled {
            let points: [[String:Any]] = (0..<120).filter { !(50..<57).contains($0) }.map { i in
                let time = (Self.start+Double(i)*60)*1000
                return ["start_ms":time,"end_ms":time+60000,"time_ms":time+30000,
                    "gas_response_log10":0.56+sin(Double(i)/16)*0.016+cos(Double(i)*1.7)*0.002,
                    "sensor_temperature_c":26.0,"humidity_pct":60.0,"comparable_steps":10,
                    "complete_cycles":3,"identity":["fixture"],"segment_id":"fixture",
                    "state":i<30 ? "air":i<80 ? "decant":"cooling"]
            }
            result = ["viewerID":user,"device":device,"generatedAt":Date().timeIntervalSince1970*1000,
                "leaseSeconds":20,"lastSampleAt":Date().timeIntervalSince1970,"points":points,
                "periods":[["id":"ambient","start":Self.start,"end":Self.start+1800,"label":"日常观察"],
                    ["id":"wine1","start":Self.start+1800,"end":Self.start+4800,"label":"醒酒观察","title":"第一瓶 · 已结束"],
                    ["id":"cool","start":Self.start+4800,"label":"控温观察"]]]
        } else { status = 404; result = ["detail":"共享已关闭"] }
        let data = try! JSONSerialization.data(withJSONObject: result)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type":"application/json","Cache-Control":"no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct DeviceSharingUITestApp: App {
    @StateObject private var owner = HermesClient()
    @StateObject private var fleet = FleetModel()
    @State private var checks = ""
    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack { VStack {
                    DeviceSharingControl(client: owner, deviceID: "i53_ac276ed2f714").padding(24)
                    Text("当前控温 · 无醒酒记录").foregroundStyle(.secondary); Spacer()
                }.navigationTitle("所有者 · 林先生") }.tabItem { Label("所有者", systemImage: "person") }
                FleetView(fleet: fleet).tabItem { Label("观察者", systemImage: "eye") }
            }.safeAreaInset(edge: .top) {
                VStack(spacing: 4) {
                    Text("合成测试 · 无设备/真实账号 · \(checks)").font(.caption2)
                    HStack {
                        Button("模拟撤销") { DeviceSharingFixture.enabled = false }
                        Button("模拟断网") { DeviceSharingFixture.offline.toggle() }
                        Button("切换账号") { fleet.hermes.fixtureLogin(fleet.hermes.userID == "bob" ? "charlie":"bob") }
                    }.font(.caption2)
                }.padding(6).background(.yellow.opacity(0.12))
            }.task {
                owner.fixtureLogin("alice"); fleet.hermes.fixtureLogin("bob")
                guard !UserDefaults.standard.bool(forKey: "fixture-checks-done") else { checks = "已验证"; return }
                do {
                    let store = SharedDeviceStore(client: fleet.hermes)
                    try await store.select(DeviceSharingFixture.id, selected: true)
                    precondition(store.devices.count == 1)
                    let restored = SharedDeviceStore(client: fleet.hermes)
                    await restored.refresh(); precondition(restored.devices.count == 1)
                    let at = restored.visibleUntil; precondition(restored.visibleDevices(at: at).first?.temperature == nil)
                    fleet.hermes.fixtureLogin("charlie")
                    precondition(restored.visibleDevices(at: Date()).isEmpty)
                    await restored.refresh(); precondition(restored.devices.isEmpty)
                    fleet.hermes.fixtureLogin("bob")
                    await restored.refresh(); precondition(restored.devices.count == 1)
                    DeviceSharingFixture.offline = true; await restored.refresh()
                    precondition(restored.devices.first?.temperature == nil && restored.devices.first?.selected == true)
                    DeviceSharingFixture.offline = false; await restored.refresh()
                    precondition(restored.devices.first?.temperature == 13.2)
                    DeviceSharingFixture.enabled = false; await restored.refresh()
                    precondition(restored.devices.first?.stateLabel == "共享已关闭")
                    try await restored.select(DeviceSharingFixture.id, selected: false)
                    precondition(restored.devices.isEmpty)
                    DeviceSharingFixture.enabled = true
                    UserDefaults.standard.set(true, forKey: "fixture-checks-done"); checks = "9 项通过"
                    let path = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("device-sharing-checks.txt")
                    try "9 store checks PASS: add, restore, expiry, account isolation, return, offline hide, recover, revoke, remove".write(to: path, atomically: true, encoding: .utf8)
                    await fleet.sharedDevices.refresh()
                } catch { checks = "失败 · \(error.localizedDescription)" }
            }
        }
    }
}

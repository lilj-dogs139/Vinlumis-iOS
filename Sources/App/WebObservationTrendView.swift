import SwiftUI
import WebKit
import CryptoKit

struct WebObservationTrendView: View {
    @ObservedObject var client: HermesClient
    var deviceID: String?
    var endedAt: Date?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("vinlumis.trend.hours") private var hours = 6
    @State private var snapshot: WebTrendSnapshot?
    @State private var message = ""
    @State private var height: CGFloat = 640
    private var key: String { "\(client.userID ?? ""):\(deviceID ?? "")" }
    private var visible: WebTrendSnapshot? {
        snapshot?.matches(owner: client.userID, deviceID: deviceID) == true ? snapshot : nil
    }
    private var cacheURL: URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("trend-\(digest).json")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("醒酒趋势").font(.headline)
                Spacer()
                Menu {
                    Picker("曲线时间范围", selection: $hours) {
                        ForEach(WebTrendSnapshot.hours, id: \.self) { Text("近 \($0) 小时").tag($0) }
                    }
                } label: { Label("近 \(hours) 小时", systemImage: "chevron.down").font(.subheadline) }
                    .accessibilityLabel("曲线时间范围，近 \(hours) 小时")
            }
            if let visible {
                TrendWebCanvas(snapshot: visible, hours: hours, endedAt: endedAt, height: $height)
                    .id(key).frame(height: height)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.path").font(.largeTitle).foregroundStyle(.teal)
                    Text(message.isEmpty ? "正在读取醒酒趋势" : message).font(.subheadline)
                }.frame(maxWidth: .infinity).frame(height: 180)
            }
            if visible != nil && !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: key) {
            snapshot = nil
            if let data = try? Data(contentsOf: cacheURL), let saved = try? JSONDecoder().decode(WebTrendSnapshot.self, from: data),
               saved.matches(owner: client.userID, deviceID: deviceID) { snapshot = saved }
            while !Task.isCancelled {
                if scenePhase == .active { await refresh() }
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await refresh() } } }
    }
    @MainActor private func refresh() async {
        let requestedKey = key
        guard let deviceID else { message = "连接设备确认身份后，可查看对应的云端趋势"; return }
        guard client.authenticated else { message = "登录 Aivo 账号后可查看云端趋势"; return }
        do {
            let result = try await client.webTrend(deviceID: deviceID)
            guard !Task.isCancelled, requestedKey == key, result.matches(owner: client.userID, deviceID: self.deviceID) else { return }
            // Empty/rebuilding snapshots must not erase already received history.
            if result.points == Data("[]".utf8), let visible, visible.points != Data("[]".utf8) {
                message = "正在补齐，已保留上次曲线"; return
            }
            guard visible.map({ $0.generatedAt <= result.generatedAt }) ?? true else { return }
            snapshot = result; message = ""
            try JSONEncoder().encode(result).write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            guard requestedKey == key, !Task.isCancelled else { return }
            message = visible == nil ? "暂未同步，联网后自动重试" : "暂未更新，显示上次曲线"
        }
    }
}

struct TrendWebCanvas: UIViewRepresentable {
    var snapshot: WebTrendSnapshot
    var hours: Int
    var endedAt: Date?
    @Binding var height: CGFloat
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "trendHeight")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator; web.isOpaque = false; web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Trend") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.parent = self; context.coordinator.update(web) }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeAllScriptMessageHandlers(); web.stopLoading()
    }
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: TrendWebCanvas
        var ready = false
        var sent = ""
        init(_ parent: TrendWebCanvas) { self.parent = parent }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true; update(webView) }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ActivityDiagnosticLog.shared.record("web_trend_renderer_restarted")
            ready = false; sent = ""; webView.reload()
        }
        func update(_ web: WKWebView) {
            guard ready else { return }
            let state = "\(parent.snapshot.generatedAt):\(parent.hours):\(parent.endedAt?.timeIntervalSince1970 ?? 0)"
            guard sent != state else { return }
            guard let points = try? JSONSerialization.jsonObject(with: parent.snapshot.points) else { return }
            let payload: [String: Any] = ["number": parent.snapshot.number, "generatedAt": parent.snapshot.generatedAt,
                "endedAt": parent.endedAt.map { $0.timeIntervalSince1970*1000 } as Any? ?? NSNull(), "points": points]
            guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
            sent = state
            // Data enters as an argument, never interpolated into executable JS.
            web.callAsyncJavaScript("window.receiveTrend(json, hours)", arguments: ["json": json, "hours": parent.hours], in: nil, in: .page) { [weak self] result in
                if case .failure = result {
                    self?.sent = ""
                    ActivityDiagnosticLog.shared.record("web_trend_render_failed")
                }
            }
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if message.name == "trendHeight", let value = message.body as? Double, value.isFinite {
                let value = min(12000, max(200, CGFloat(value)))
                if abs(parent.height-value) > 1 { parent.height = value }
            }
        }
    }
}

import SwiftUI
import CryptoKit

final class DeviceSelectionStore: ObservableObject {
    @Published private(set) var preference = DeviceDisplaySelection()
    @Published private(set) var message = ""
    private var owner: String?
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults; switchAccount(nil) }
    private var key: String {
        let account = owner.map { "account:" + $0 } ?? "local"
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return "vinlumis.display.devices.v1." + digest
    }
    func switchAccount(_ owner: String?) {
        self.owner = owner; preference = .restored(defaults.data(forKey: key)); message = ""
    }
    func setVisible(_ id: String, _ value: Bool) { preference.setVisible(id, value); save() }
    func focus(_ id: String?) { preference.focused = id; save() }
    func resolveIdentity(id: UUID, hardwareID: String) {
        let before = preference
        preference.resolveIdentity(id: id, hardwareID: hardwareID)
        if before != preference { save() }
    }
    private func save() {
        do { defaults.set(try JSONEncoder().encode(preference), forKey: key); message = "" }
        catch { message = "本次选择尚未保存" }
    }
}

final class StatisticsDeviceStore: ObservableObject {
    @Published private(set) var catalog: StatisticsDeviceCatalog?
    @Published private(set) var message = ""
    @Published private(set) var loading = false
    let client: HermesClient
    private var epoch = 0
    private var attemptedAt = Date.distantPast
    private var retryInterval: TimeInterval = 25
    init(client: HermesClient) { self.client = client }
    func reset() { epoch += 1; catalog = nil; message = ""; attemptedAt = .distantPast; retryInterval = 25 }
    // This cache is in memory only and bounded by a permission recheck interval.
    // Old sampling timestamps never exclude a device or its historical points.
    func devices(at now: Date) -> [StatisticsDevice] {
        guard client.authenticated, let catalog, catalog.viewerID == client.userID,
              now.timeIntervalSince(catalog.receivedAt) < 75 else { return [] }
        return catalog.devices
    }
    // Keep only device names in the selector while a permission refresh is
    // delayed. Measurements and trends still require the 75-second lease.
    func knownDevices() -> [StatisticsDevice] {
        guard client.authenticated, let catalog, catalog.viewerID == client.userID else { return [] }
        return catalog.devices
    }
    @MainActor func refresh(force: Bool = false) async {
        guard client.authenticated, !loading else { return }
        if let catalog, catalog.viewerID != client.userID { reset() }
        guard force || Date().timeIntervalSince(attemptedAt) >= retryInterval else { return }
        attemptedAt = Date()
        let requested = epoch, owner = client.userID
        loading = true; defer { loading = false }
        do {
            let value = try await client.statisticsDevices()
            guard requested == epoch, owner == client.userID, !Task.isCancelled else { return }
            catalog = value; message = ""; retryInterval = 25
        } catch {
            guard requested == epoch, owner == client.userID, !Task.isCancelled else { return }
            retryInterval = 5
            if HermesClient.permissionDenied(error) { catalog = nil }
            message = client.authenticated ? "云端设备暂未更新" : "请登录 Aivo 账号"
            let failure = error as NSError
            ActivityDiagnosticLog.shared.record("statistics_catalog_failed", [
                "domain": failure.domain, "code": failure.code, "authenticated": client.authenticated
            ], throttleKey: "statistics_catalog_failed", interval: 30)
        }
    }
}

struct DeviceDisplayOption: Identifiable {
    var id: String
    var title: String
    var code: String
    var subtitle: String
}

struct DevicePickerView: View {
    @ObservedObject var selection: DeviceSelectionStore
    var options: [DeviceDisplayOption]
    var pendingFourth: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(options) { option in
                        Toggle(isOn: Binding(get: { !selection.preference.hidden.contains(option.id) },
                                             set: { selection.setVisible(option.id, $0) })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.title)
                                Text(option.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }.tint(.teal).accessibilityIdentifier("display-" + option.id)
                    }
                    if pendingFourth { Text("04 · 待接入").foregroundStyle(.secondary) }
                    if options.isEmpty { Text("当前没有可选择的设备").foregroundStyle(.secondary) }
                } footer: { Text("仅调整本机显示，记录和提醒保留。") }
                if !selection.message.isEmpty { Text(selection.message).font(.caption) }
            }.navigationTitle("显示设备").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct DeviceFocusBar: View {
    @ObservedObject var selection: DeviceSelectionStore
    var options: [DeviceDisplayOption]
    private var visible: [DeviceDisplayOption] { options }
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                choice("全部", id: nil)
                ForEach(visible) { option in choice(option.code, id: option.id) }
            }
        }
    }
    private func choice(_ label: String, id: String?) -> some View {
        let focused = visible.contains { $0.id == selection.preference.focused } ? selection.preference.focused : nil
        return Button { selection.focus(id) } label: {
            Text(label).font(.subheadline.weight(.medium)).padding(.horizontal, 16).frame(minHeight: 40)
                .background(focused == id ? Color.teal : Color.secondary.opacity(0.1), in: Capsule())
                .foregroundStyle(focused == id ? .white : .primary)
        }.buttonStyle(.plain).accessibilityLabel(id == nil ? "查看全部设备" : "查看设备 " + label)
            .accessibilityAddTraits(focused == id ? [.isSelected] : [])
    }
}

struct StatisticsDeviceRow: View {
    var device: StatisticsDevice
    var now: Date
    var title: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title ?? device.name).font(.headline)
                Image(systemName: "cloud").font(.caption).foregroundStyle(.secondary).accessibilityLabel("服务器设备")
                Spacer()
                if let value = device.temperature { Text(String(format: "%.1f°C", value)).monospacedDigit() }
            }
            HStack {
                Text(device.status(at: now))
                Spacer()
                if let at = device.temperatureAt ?? device.lastSampleAt { Text(at, format: .dateTime.month().day().hour().minute()) }
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 6)
    }
}

struct StatisticsDevicePlaceholderRow: View {
    var device: StatisticsDevice
    var title: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title ?? device.name).font(.headline)
            Text("云端更新中").font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 6)
    }
}

struct StatisticsDeviceView: View {
    @ObservedObject var store: StatisticsDeviceStore
    @ObservedObject var client: HermesClient
    var deviceID: String
    @AppStorage("vinlumis.trend.hours") private var hours = 6
    @State private var height: CGFloat = 640
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TimelineView(.periodic(from: .now, by: scenePhase == .active ? 15 : 3_600)) { context in
            ScrollView {
                if let device = store.devices(at: context.date).first(where: { $0.id == deviceID }) {
                    VStack(alignment: .leading, spacing: 20) {
                        StatisticsDeviceRow(device: device, now: context.date)
                        HStack {
                            Text("观察趋势").font(.headline)
                            Spacer()
                            Menu {
                                Picker("曲线时间范围", selection: $hours) {
                                    ForEach(WebTrendSnapshot.hours, id: \.self) { Text("近 \($0) 小时").tag($0) }
                                }
                            } label: { Label("近 \(hours) 小时", systemImage: "chevron.down").font(.subheadline) }
                        }
                        TrendWebCanvas(snapshot: device.trend, hours: hours, endedAt: nil, height: $height)
                            .id("\(client.userID ?? ""):\(deviceID)").frame(height: height)
                        if !store.message.isEmpty { Text(store.message).font(.caption).foregroundStyle(.secondary) }
                    }.padding(20)
                } else {
                    ContentUnavailableView("暂未读取到此设备", systemImage: "cloud",
                        description: Text(client.authenticated ? "云端列表正在重试" : "请登录 Aivo 账号后重试"))
                    Button("刷新") { Task { await store.refresh(force: true) } }
                }
            }.navigationTitle(store.devices(at: context.date).first(where: { $0.id == deviceID })?.name ?? "设备")
                .navigationBarTitleDisplayMode(.inline)
        }
        .task(id: client.userID) {
            while !Task.isCancelled {
                if scenePhase == .active { await store.refresh() }
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
            }
        }.refreshable { await store.refresh(force: true) }
    }
}

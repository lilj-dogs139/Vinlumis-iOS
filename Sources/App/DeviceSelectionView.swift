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

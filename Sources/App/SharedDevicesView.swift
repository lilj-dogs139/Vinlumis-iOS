import SwiftUI

// Account-backed selections are separate from Bluetooth devices and activity preferences.
final class SharedDeviceStore: ObservableObject {
    @Published private(set) var devices: [SharedDevice] = []
    @Published private(set) var visibleUntil = Date.distantPast
    @Published private(set) var viewerID: String?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    let client: HermesClient
    private var epoch = 0
    init(client: HermesClient) { self.client = client }
    func reset() {
        epoch += 1; devices = []; viewerID = client.userID; visibleUntil = .distantPast; message = ""
    }
    func hide() {
        epoch += 1; devices = devices.map { $0.hidden() }; visibleUntil = .distantPast
    }
    func visibleDevices(at date: Date) -> [SharedDevice] {
        guard client.authenticated, viewerID == client.userID else { return [] }
        return date < visibleUntil ? devices : devices.map { $0.hidden() }
    }
    @MainActor func refresh() async {
        if viewerID != client.userID { reset() }
        guard client.authenticated, !busy else { return }
        epoch += 1
        let requested = epoch; let owner = client.userID
        do {
            let value = try await client.sharedDevices(selectedOnly: true)
            guard requested == epoch, owner == client.userID, !Task.isCancelled else { return }
            devices = value.devices; visibleUntil = value.visibleUntil; message = ""
        } catch {
            guard requested == epoch, owner == client.userID, !Task.isCancelled else { return }
            hide(); message = error.localizedDescription
        }
    }
    @MainActor func select(_ id: String, selected: Bool) async throws {
        guard !busy else { throw CancellationError() }
        epoch += 1; let requested = epoch; let owner = client.userID; busy = true
        defer { busy = false }
        do {
            try await client.followSharedDevice(id: id, selected: selected)
            guard requested == epoch, owner == client.userID else { throw CancellationError() }
            let value = try await client.sharedDevices(selectedOnly: true)
            guard requested == epoch, owner == client.userID else { throw CancellationError() }
            devices = value.devices; visibleUntil = value.visibleUntil; viewerID = owner; message = ""
        } catch {
            if requested == epoch, owner == client.userID { hide(); message = error.localizedDescription }
            throw error
        }
    }
}

struct DeviceSharingControl: View {
    @ObservedObject var client: HermesClient
    let deviceID: String
    @State private var state: DeviceSharingState?
    @State private var busy = false
    @State private var message = ""
    @State private var help = false
    private var key: String { "\(client.userID ?? ""):\(deviceID)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("共享此设备", systemImage: "person.2.wave.2").font(.subheadline.weight(.medium))
                Spacer()
                Button { help = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("设备共享说明")
            }
            if let state {
                Toggle(state.enabled ? "已对注册用户开放" : "未开放共享", isOn: Binding(
                    get: { state.enabled }, set: { enabled in Task { await change(enabled) } }))
                    .font(.subheadline).disabled(busy).tint(.teal)
                if state.enabled { Text("数据归你所有 · 仅供观察 · 不可下载").font(.caption).foregroundStyle(.secondary) }
            } else if busy { ProgressView().frame(maxWidth: .infinity) }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            if !busy && state == nil { Button("重试") { Task { await reload() } }.font(.caption) }
        }
        .task(id: key) {
            state = nil
            while !Task.isCancelled {
                await reload()
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .alert("共享整台设备", isPresented: $help) { Button("知道了", role: .cancel) {} } message: {
            Text("注册用户可在“我的 → 更多 → 远程观察”关注此设备，查看已保留的历史、当前和后续观察，包括醒酒、控温和日常采样。换酒或切换状态后继续共享，直到你关闭。数据归你所有，不提供下载、导出或设备控制。")
        }
    }
    @MainActor private func reload() async {
        guard !busy else { return }; busy = true; let requested = key
        defer { busy = false }
        do {
            let value = try await client.deviceSharingState(deviceID: deviceID)
            guard requested == key, !Task.isCancelled else { return }; state = value; message = ""
        } catch {
            guard requested == key, !Task.isCancelled else { return }; state = nil; message = error.localizedDescription
        }
    }
    @MainActor private func change(_ enabled: Bool) async {
        guard !busy, let state else { return }; busy = true; let requested = key
        defer { busy = false }
        do {
            let value = try await client.setDeviceSharing(deviceID: deviceID, enabled: enabled, revision: state.revision)
            guard requested == key else { return }; self.state = value; message = ""
        } catch {
            guard requested == key else { return }
            self.state = try? await client.deviceSharingState(deviceID: deviceID)
            if requested != key { self.state = nil; return }; message = error.localizedDescription
        }
    }
}

struct SharedDeviceRow: View {
    let device: SharedDevice
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(device.deviceName).font(.headline)
                Text("共享").font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.teal.opacity(0.1), in: Capsule()).foregroundStyle(.teal)
                Spacer()
                if let temperature = device.temperature { Text(String(format: "%.1f°C", temperature)).font(.subheadline.monospacedDigit()) }
            }
            HStack {
                Text(device.stateLabel).foregroundStyle(device.available ? .primary : .secondary)
                Spacer()
                if let at = device.confirmedAt { Text(at, format: .dateTime.hour().minute()).foregroundStyle(.secondary) }
            }.font(.subheadline)
            if !device.ownerName.isEmpty { Text("所有者 · \(device.ownerName)").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 6)
    }
}

struct SharedDevicesView: View {
    @ObservedObject var client: HermesClient
    @ObservedObject var store: SharedDeviceStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: SharedDeviceCatalog?
    @State private var message = ""
    @State private var login = false
    @State private var active = false
    var body: some View {
        List {
            if !client.authenticated {
                Text("登录后可添加共享设备，无需连接驭酒仪").font(.subheadline)
                Button("登录") { login = true }
            } else {
                TimelineView(.periodic(from: .now, by: scenePhase == .active ? 15 : 3_600)) { context in
                    if active, scenePhase == .active, let catalog, catalog.viewerID == client.userID, context.date < catalog.visibleUntil {
                        ForEach(catalog.devices.filter(\.available)) { device in
                            VStack(alignment: .leading, spacing: 12) {
                                SharedDeviceRow(device: device)
                                if device.isOwner || device.isMember == true {
                                    Text("已在我的设备中").font(.caption).foregroundStyle(.secondary)
                                }
                                else if store.devices.contains(where: { $0.id == device.id }) {
                                    NavigationLink("已关注 · 查看") { SharedDeviceView(client: client, shareID: device.id) }
                                } else {
                                    Button("关注") { Task {
                                        do { try await store.select(device.id, selected: true) }
                                        catch { message = error.localizedDescription }
                                    } }.disabled(store.busy).buttonStyle(.bordered).tint(.teal)
                                }
                            }.padding(.vertical, 6)
                        }
                        if !catalog.devices.contains(where: \.available) { Text("暂无可用的共享设备").foregroundStyle(.secondary) }
                    } else { Text("正在读取共享设备").foregroundStyle(.secondary) }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                Section {} footer: { Text("数据归所有者所有 · 仅供观察 · 不可下载") }
            }
        }.navigationTitle("发现共享设备").navigationBarTitleDisplayMode(.inline).tint(.teal)
        .task(id: client.userID) {
            active = true; catalog = nil
            while !Task.isCancelled {
                if scenePhase == .active { await refresh() }
                do { try await Task.sleep(for: .seconds(10)) } catch { break }
            }
        }.onAppear { active = true }.onDisappear { active = false; catalog = nil }
        .onChange(of: scenePhase) { _, phase in catalog = nil; if phase == .active { Task { await refresh() } } }
        .refreshable { await refresh() }
        .sheet(isPresented: $login) { NavigationStack {
            HermesNativeSignInView(client: client).navigationTitle("登录")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { login = false } } }
        } }
    }
    @MainActor private func refresh() async {
        guard client.authenticated, active else { return }; let owner = client.userID
        do {
            let value = try await client.sharedDevices()
            guard owner == client.userID, active, scenePhase == .active, !Task.isCancelled else { return }
            catalog = value; message = ""; await store.refresh()
        } catch {
            guard owner == client.userID, active, !Task.isCancelled else { return }
            catalog = nil; message = error.localizedDescription
        }
    }
}

struct SharedDeviceView: View {
    @ObservedObject var client: HermesClient
    let shareID: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var detail: SharedDeviceDetail?
    @State private var message = "正在确认共享权限"
    @State private var loading = false
    @State private var active = false
    @State private var hours = 6
    @State private var height: CGFloat = 600
    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: scenePhase == .active ? 1 : 3_600)) { context in
                if active, scenePhase == .active, client.authenticated,
                   let detail, detail.isVisible(viewerID: client.userID, at: context.date) {
                    VStack(alignment: .leading, spacing: 16) {
                        SharedDeviceRow(device: detail.device)
                        Label("数据归所有者所有 · 仅供观察 · 不可下载", systemImage: "lock.fill")
                            .font(.caption).foregroundStyle(.secondary)
                        if let start = detail.device.observationStarted {
                            HStack { Text("已醒酒").font(.caption).foregroundStyle(.secondary)
                                Text(start, style: .relative).font(.title2.monospacedDigit()) }
                        }
                        HStack {
                            Text("观察趋势").font(.headline); Spacer()
                            Menu { Picker("时间范围", selection: $hours) {
                                ForEach(WebTrendSnapshot.hours, id: \.self) { Text("近 \($0) 小时").tag($0) }
                            } } label: { Label("近 \(hours) 小时", systemImage: "chevron.down").font(.subheadline) }
                        }
                        TrendWebCanvas(snapshot: detail.trend, hours: hours, endedAt: nil, height: $height)
                            .id(shareID).frame(height: height)
                        if let at = detail.lastSampleAt {
                            HStack { Text("最近采样"); Text(at, format: .dateTime.month().day().hour().minute()) }
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        DisclosureGroup("观察过程") {
                            ForEach(detail.periods) { period in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(period.title?.isEmpty == false ? period.title! : period.label).font(.subheadline)
                                    HStack { Text(period.start, format: .dateTime.month().day().hour().minute()); Text("—")
                                        if let end = period.end { Text(end, format: .dateTime.month().day().hour().minute()) }
                                        else { Text("进行中") }
                                    }.font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                            }
                        }.font(.subheadline)
                    }.padding(16)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(.teal)
                        Text(message.isEmpty ? "正在重新确认共享权限" : message).font(.subheadline)
                        Button("重新读取") { Task { await refresh() } }.disabled(loading)
                    }.padding(28).frame(maxWidth: .infinity, minHeight: 250)
                }
            }
        }.navigationTitle("共享设备").navigationBarTitleDisplayMode(.inline).tint(.teal)
        .task(id: "\(client.userID ?? ""):\(shareID)") {
            active = true; detail = nil
            while !Task.isCancelled {
                if scenePhase == .active { await refresh() }
                do { try await Task.sleep(for: .seconds(10)) } catch { break }
            }
        }.onAppear { active = true }.onDisappear { active = false; detail = nil }
        .onChange(of: scenePhase) { _, phase in detail = nil; if phase == .active { Task { await refresh() } } }
        .refreshable { await refresh() }
    }
    @MainActor private func refresh() async {
        guard active, !loading else { return }; loading = true; let owner = client.userID
        defer { loading = false }
        do {
            let value = try await client.sharedDevice(id: shareID)
            guard owner == client.userID, active, scenePhase == .active, !Task.isCancelled else { return }
            detail = value; message = ""
        } catch {
            guard owner == client.userID, !Task.isCancelled else { return }
            detail = nil; message = error.localizedDescription
        }
    }
}

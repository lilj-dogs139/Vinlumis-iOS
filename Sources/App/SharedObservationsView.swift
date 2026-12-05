import SwiftUI

struct ObservationSharingControl: View {
    @ObservedObject var client: HermesClient
    let record: ClientWineRecord
    @State private var state: ObservationSharingState?
    @State private var busy = false
    @State private var message = ""
    @State private var help = false
    private var key: String { "\(client.userID ?? ""):\(record.recordID):\(record.revision)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("共享本次醒酒", systemImage: "person.2.wave.2").font(.subheadline.weight(.medium))
                Spacer()
                Button { help = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("共享说明")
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
        .alert("共享本次醒酒", isPresented: $help) { Button("知道了", role: .cancel) {} } message: {
            Text("注册并登录的用户可以查看本次醒酒的酒款、过程与趋势。数据归你所有，不提供下载、导出或设备控制。关闭后停止授权；下一瓶默认不共享。")
        }
    }
    @MainActor private func reload() async {
        guard !busy else { return }
        busy = true; let requested = key
        defer { busy = false }
        do {
            let result = try await client.sharingState(record: record)
            guard requested == key, !Task.isCancelled else { return }
            state = result; message = ""
        } catch {
            guard requested == key, !Task.isCancelled else { return }
            state = nil; message = error.localizedDescription
        }
    }
    @MainActor private func change(_ enabled: Bool) async {
        guard !busy, let state else { return }
        busy = true; let requested = key
        defer { busy = false }
        do {
            let result = try await client.setSharing(record: record, enabled: enabled, revision: state.revision)
            guard requested == key else { return }
            self.state = result; message = ""
        } catch {
            guard requested == key else { return }
            // An uncertain write is not displayed as success and is never queued for later publication.
            self.state = try? await client.sharingState(record: record)
            if requested != key { self.state = nil; return }
            message = error.localizedDescription
        }
    }
}

struct SharedObservationsView: View {
    @ObservedObject var client: HermesClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var observations: [SharedObservation] = []
    @State private var message = ""
    @State private var loading = false
    @State private var active = false
    @State private var login = false
    var body: some View {
        List {
            if !client.authenticated {
                Section {
                    Text("登录后可观察其他用户共享的醒酒过程").font(.subheadline)
                    Button("登录") { login = true }
                } footer: { Text("无需连接或拥有驭酒仪") }
            } else {
                ForEach(observations) { observation in
                    NavigationLink {
                        SharedObservationView(client: client, shareID: observation.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(observation.statusLabel).font(.caption.weight(.medium)).foregroundStyle(.teal)
                                Spacer()
                                Text(observation.deviceName).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(observation.title).font(.headline).lineLimit(2)
                            Text("所有者 · \(observation.ownerName)").font(.caption).foregroundStyle(.secondary)
                            Text(observation.onset, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 6)
                    }
                }
                if observations.isEmpty {
                    if loading { ProgressView("正在读取共享观察") }
                    else { Text(message.isEmpty ? "暂时没有共享的醒酒过程" : message).foregroundStyle(.secondary) }
                }
                Section {} footer: { Text("数据归各所有者所有 · 仅供观察 · 不可下载") }
            }
        }.navigationTitle("共享观察").navigationBarTitleDisplayMode(.inline).tint(.teal)
        .task(id: client.userID) {
            active = true; observations = []
            while !Task.isCancelled {
                if scenePhase == .active { await refresh() }
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .onDisappear { active = false }
        .onAppear { active = true }
        .onChange(of: scenePhase) { _, phase in
            observations = []
            if phase == .active { Task { await refresh() } }
        }
        .refreshable { await refresh() }
        .sheet(isPresented: $login, onDismiss: { Task { await refresh() } }) {
            NavigationStack {
                HermesNativeSignInView(client: client).navigationTitle("登录")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { login = false } } }
            }
        }
    }
    @MainActor private func refresh() async {
        guard client.authenticated, active, !loading else { return }
        loading = true; let owner = client.userID
        defer { loading = false }
        do {
            let result = try await client.sharedObservations()
            guard owner == client.userID, active, scenePhase == .active, !Task.isCancelled else { return }
            observations = result; message = ""
        } catch {
            observations = []; message = error.localizedDescription
        }
    }
}

struct SharedObservationView: View {
    @ObservedObject var client: HermesClient
    let shareID: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var detail: SharedObservationDetail?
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
                        HStack {
                            Label(detail.observation.statusLabel, systemImage: "wineglass").foregroundStyle(.teal)
                            Spacer()
                            Text(detail.observation.deviceName).foregroundStyle(.secondary)
                        }.font(.subheadline)
                        Text(detail.observation.title).font(.title3.weight(.semibold))
                        VStack(alignment: .leading, spacing: 6) {
                            Text("所有者 · \(detail.observation.ownerName)").font(.subheadline.weight(.medium))
                            Label("仅供观察 · 不可下载", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).background(.teal.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                        HStack {
                            Text("已醒酒").font(.caption).foregroundStyle(.secondary)
                            Text(duration(from: detail.observation.onset, to: detail.observation.endedAt ?? context.date))
                                .font(.title2.monospacedDigit())
                            Spacer()
                        }
                        HStack {
                            Text("醒酒趋势").font(.headline)
                            Spacer()
                            Menu {
                                Picker("时间范围", selection: $hours) {
                                    ForEach(WebTrendSnapshot.hours, id: \.self) { Text("近 \($0) 小时").tag($0) }
                                }
                            } label: { Label("近 \(hours) 小时", systemImage: "chevron.down").font(.subheadline) }
                        }
                        TrendWebCanvas(snapshot: detail.trend, hours: hours, endedAt: detail.observation.endedAt, height: $height)
                            .id(shareID).frame(height: height)
                        if let at = detail.lastSampleAt {
                            HStack { Text("最近采样"); Text(at, format: .dateTime.month().day().hour().minute()) }
                                .font(.caption).foregroundStyle(.secondary)
                        } else { Text("醒酒计时持续，等待本次采样").font(.caption).foregroundStyle(.secondary) }
                    }.padding(16)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(.teal)
                        Text(message.isEmpty ? "正在重新确认共享权限" : message).font(.subheadline)
                        Button("重新读取") { Task { await refresh() } }.disabled(loading)
                    }.padding(28).frame(maxWidth: .infinity, minHeight: 250)
                }
            }
        }.navigationTitle("共享观察").navigationBarTitleDisplayMode(.inline).tint(.teal)
        .task(id: "\(client.userID ?? ""):\(shareID)") {
            active = true; detail = nil
            while !Task.isCancelled {
                if scenePhase == .active { await refresh() }
                do { try await Task.sleep(for: .seconds(10)) } catch { break }
            }
        }
        .onDisappear { active = false; detail = nil }
        .onChange(of: scenePhase) { _, phase in
            detail = nil
            if phase == .active { Task { await refresh() } }
        }
        .refreshable { await refresh() }
    }
    @MainActor private func refresh() async {
        guard active, !loading else { return }
        loading = true; let owner = client.userID
        defer { loading = false }
        do {
            let result = try await client.sharedObservation(id: shareID)
            guard owner == client.userID, active, scenePhase == .active, !Task.isCancelled else { return }
            detail = result; message = ""
        } catch {
            detail = nil; message = error.localizedDescription
        }
    }
    private func duration(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60)
    }
}

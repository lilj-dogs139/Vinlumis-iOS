import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var bluetooth: BluetoothMonitor
    let deviceName: String
    let hardwareTail: String
    var sourceLabel: String? = nil
    var lastSampleAt: Date? = nil
    var client: HermesClient? = nil
    var deviceID: String? = nil
    var personalNames: PersonalDeviceNames? = nil
    var localDeviceID: UUID? = nil
    var expectedUseMode: () -> DeviceUseMode = { .decant }
    var requestTemperatureMode: () -> Void = {}
    var body: some View {
        List {
            Section("名称") {
                if let personalNames, let localDeviceID {
                    NavigationLink { PersonalNameSettings(names: personalNames, id: localDeviceID,
                                                          hardwareID: deviceID) } label: {
                        LabeledContent("我的简称", value: personalNames.values[localDeviceID.uuidString] ?? deviceName)
                    }
                }
                NavigationLink { ScreenNameSettings(bluetooth: bluetooth) } label: {
                    LabeledContent("设备屏幕名称", value: bluetooth.screenName ?? "未设置")
                }
            }
            Section("温度与提醒") {
                NavigationLink { TemperatureReminderSettings(model: model) } label: {
                    Label("到温提醒", systemImage: "bell")
                }
                if DeviceDetailPolicy.tastingReminder(end: model.session.decantEnd, at: Date()) != nil {
                    NavigationLink { ExistingTastingReminderSettings(model: model) } label: {
                        Label("已有试饮提醒", systemImage: "timer")
                    }.accessibilityIdentifier("existing-tasting-reminder-settings")
                }
                NavigationLink {
                    TemperatureCalibrationView(bluetooth: bluetooth, deviceName: deviceName,
                                               hardwareTail: hardwareTail,
                                               expectedUseMode: expectedUseMode,
                                               requestTemperatureMode: requestTemperatureMode)
                } label: {
                    Label("温度校准", systemImage: "thermometer.medium")
                }.accessibilityIdentifier("temperature-calibration-settings")
                    .disabled(model.observingWine)
                if model.observingWine {
                    Text("结束本次醒酒后可校准温度").font(.caption).foregroundStyle(.secondary)
                }
                NavigationLink { ReminderDeliverySettings(model: model) } label: {
                    Label("提醒测试", systemImage: "applewatch")
                }.accessibilityIdentifier("reminder-test-settings")
            }
            Section("连接与同步") {
                NavigationLink { TemperatureUploadSettings(bluetooth: bluetooth) } label: {
                    Label("数据上传", systemImage: "icloud.and.arrow.up")
                }.accessibilityIdentifier("temperature-upload-settings")
                NavigationLink { WiFiSettingsView(bluetooth: bluetooth) } label: {
                    Label("Wi-Fi 与数据同步", systemImage: "wifi")
                }.accessibilityIdentifier("wifi-sync-settings")
                NavigationLink { DeviceConnectionDetails(model: model) } label: {
                    Label("连接详情", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
            Section("进阶功能") {
                NavigationLink {
                    List {
                        Section {
                            DeviceModeControls(model: model, includesEnvironment: true)
                        } footer: { Text("环境对比用于记录周围环境，便于与醒酒数据比较。") }
                    }.navigationTitle("环境对比")
                } label: { Label("环境对比", systemImage: "leaf") }
                    .accessibilityIdentifier("environment-settings")
                NavigationLink { OperationLockSettings(bluetooth: bluetooth) } label: {
                    Label("共同操作", systemImage: "person.2")
                }
                NavigationLink { DeviceMoreView(client: client, deviceID: deviceID) } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
            Section("关于设备") {
                LabeledContent("硬件尾号", value: hardwareTail)
                if let identity = bluetooth.identity { LabeledContent("硬件编号", value: identity.hardwareID).font(.caption) }
                if let sourceLabel { LabeledContent("数据来源", value: sourceLabel) }
                if let lastSampleAt {
                    LabeledContent("最后温度采样", value: lastSampleAt.formatted(date: .abbreviated, time: .standard))
                }
                IdentityControls(bluetooth: bluetooth, name: deviceName, tail: hardwareTail)
            }
        }.navigationTitle("设备设置").navigationBarTitleDisplayMode(.inline)
    }
}

struct TemperatureUploadSettings: View {
    @ObservedObject var bluetooth: BluetoothMonitor
    var body: some View {
        Form {
            Section {
                if let state = bluetooth.modeState, state.supportsTemperatureUpload {
                    Toggle("上传温度数据", isOn: Binding(
                        get: { bluetooth.modeState?.temperatureUploadEnabled == true },
                        set: { bluetooth.setTemperatureUpload($0) }))
                        .disabled(!bluetooth.ready || bluetooth.modeBusy ||
                            state.isTransitionPending || state.applied != .temperature || state.desired != .temperature)
                        .accessibilityIdentifier("temperature-upload-toggle")
                    if state.applied != .temperature || state.desired != .temperature {
                        Text("切换到测温后可更改。醒酒上传使用原有设置。")
                    } else if bluetooth.modeBusy {
                        ProgressView(bluetooth.modeMessage)
                    } else if !state.temperatureUploadEnabled {
                        Text(state.isWiFiDriverStopped ? "上传已关闭 · Wi-Fi 已停止" : "上传已关闭 · 正在确认 Wi-Fi 停止")
                    } else if state.isWiFiLatched || state.requiresUploadIntervention {
                        Text("上传已暂停，请检查网络后重试")
                        Button("重试上传") { bluetooth.retryModeWiFi() }
                    } else { Text("每5分钟上传一批，上传后关闭 Wi-Fi。") }
                    Text(bluetooth.modeMessage).font(.caption).foregroundStyle(.secondary)
                } else if !bluetooth.ready {
                    Text("靠近设备并连接蓝牙后，可查看和设置上传。")
                } else if bluetooth.modeState == nil {
                    Text("正在读取设备设置")
                } else {
                    Text("设备需要升级到支持测温上传开关的固件。")
                }
            } footer: {
                Text("关闭后温度仍在设备和附近手机显示，记录保留在本地；手机也不自动代传。气体传感器在测温模式下保持关闭。")
            }
        }.navigationTitle("数据上传").navigationBarTitleDisplayMode(.inline)
    }
}

struct ExistingTastingReminderSettings: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        Form {
            Section("试饮提醒") {
                TimelineView(.periodic(from: .now, by: scenePhase == .active ? 1 : 3_600)) { context in
                    let now = max(context.date, Date())
                    switch DeviceDetailPolicy.tastingReminder(end: model.session.decantEnd, at: now) {
                    case let .pending(end):
                        VStack(alignment: .leading, spacing: 12) {
                            Text("距离提醒还有").font(.subheadline).foregroundStyle(.secondary)
                            Text(timerInterval: now...end, countsDown: true)
                                .font(.title.weight(.medium)).monospacedDigit()
                                .accessibilityIdentifier("tasting-reminder-countdown")
                            Text(end, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 8)
                    case let .due(end):
                        VStack(alignment: .leading, spacing: 8) {
                            Text("已到提醒时间").accessibilityIdentifier("tasting-reminder-due")
                            Text(end, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case nil:
                        Text("当前没有试饮提醒").foregroundStyle(.secondary)
                    }
                }
                if model.session.decantEnd != nil {
                    Button("取消试饮提醒", role: .destructive, action: model.stopDecant)
                        .accessibilityIdentifier("cancel-existing-tasting-reminder")
                }
            }
        }.navigationTitle("试饮提醒").navigationBarTitleDisplayMode(.inline)
    }
}

private struct DeviceConnectionDetails: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section("连接") {
                LabeledContent("蓝牙", value: model.bluetooth.ready ? "已连接" : "未连接")
                LabeledContent("温度来源", value: model.dataSourceLabel)
                if let sampled = model.confirmedAt {
                    LabeledContent("最后采样", value: sampled.formatted(date: .abbreviated, time: .standard))
                }
            }
            Section("设备工作状态") {
                Text(model.modeStatusText).font(.subheadline)
            }
            Section("记录同步") {
                Text(model.wineSyncStatus.isEmpty ? "暂无待同步的醒酒记录" : model.wineSyncStatus)
                    .font(.subheadline)
            }
        }.navigationTitle("连接详情")
    }
}

private struct ReminderDeliverySettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                Button("测试手表优先提醒") {
                    WatchReminderBridge.shared.deliver(title: "到温提醒测试", body: "这是测试提醒，不代表酒温已到目标。",
                        deviceID: model.id.uuidString) { model.reminderStatus = $0 }
                }
                Text("手表不可用时，会改为提醒手机。").font(.footnote).foregroundStyle(.secondary)
                if !model.reminderStatus.isEmpty { Text(model.reminderStatus).font(.footnote) }
            }
        }.navigationTitle("提醒测试")
    }
}

private struct OperationLockSettings: View {
    @ObservedObject var bluetooth: BluetoothMonitor
    @State private var busy = false
    var body: some View {
        Form {
            if !bluetooth.ready {
                Text("请靠近设备，连接后可设置")
            } else if !bluetooth.accessSupported {
                Text("设备升级后可使用共同操作")
            } else if let state = bluetooth.operationState, state.member {
                LabeledContent("操作权限", value: state.locked ? (state.canOperate ? "仅此账号" : "已由其他使用者锁定") : "向使用者开放")
                if state.canOperate {
                    Button(state.locked ? "开放共同操作" : "仅允许此账号操作") {
                        busy = true
                        Task { @MainActor in
                            await bluetooth.setOperationLock(!state.locked)
                            busy = false
                        }
                    }.disabled(busy)
                }
                Text("锁定后，其他使用者仍可观察。此账号的其他手机仍可操作。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !bluetooth.operationMessage.isEmpty {
                Text(bluetooth.operationMessage).font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle("共同操作")
            .onAppear { bluetooth.beginOperationSession() }
            .onDisappear { bluetooth.endOperationSession() }
            .task(id: bluetooth.ready) {
                guard bluetooth.accessSupported else { return }
                try? await bluetooth.ensureOperationAccess()
                try? await bluetooth.refreshOperationState()
            }
    }
}

private struct PersonalNameSettings: View {
    @ObservedObject var names: PersonalDeviceNames
    let id: UUID
    let hardwareID: String?
    @State private var draft = ""
    var body: some View {
        Form {
            TextField("1至8位英文字母或数字", text: $draft)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("保存") { _ = names.set(draft, for: id, hardwareID: hardwareID) }
                .disabled(!DeviceShortName.valid(draft))
            Button("使用设备名称") { names.remove(id, hardwareID: hardwareID); draft = "" }
            Text("只改变此账号看到的名称；联网后同步到同账号手机和网页。")
                .font(.caption).foregroundStyle(.secondary)
        }.navigationTitle("我的简称")
            .onAppear { draft = names.values[id.uuidString] ?? "" }
    }
}

private struct ScreenNameSettings: View {
    @ObservedObject var bluetooth: BluetoothMonitor
    @State private var draft = ""
    var body: some View {
        Form {
            TextField("1至8位英文字母或数字", text: $draft)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("写入设备") { bluetooth.setScreenName(draft) }
                .disabled(!DeviceShortName.valid(draft) || !bluetooth.screenNameSupported || bluetooth.screenNameBusy)
            if !bluetooth.screenNameMessage.isEmpty {
                Text(bluetooth.screenNameMessage).font(.caption).foregroundStyle(.secondary)
            }
            Text("写入后以设备回读的名称为准，设备屏幕会显示此名称。")
                .font(.caption).foregroundStyle(.secondary)
        }.navigationTitle("设备屏幕名称")
            .onAppear { draft = bluetooth.screenName ?? ""; bluetooth.beginOperationSession() }
            .onDisappear { bluetooth.endOperationSession() }
    }
}

private struct DeviceMoreView: View {
    let client: HermesClient?
    let deviceID: String?
    var body: some View {
        List {
            if let client, let deviceID {
                NavigationLink("远程共享") {
                    ScrollView {
                        DeviceSharingControl(client: client, deviceID: deviceID)
                            .padding(20)
                    }.navigationTitle("远程共享")
                }
            }
        }.navigationTitle("更多")
    }
}

struct IdentityControls: View {
    @ObservedObject var bluetooth: BluetoothMonitor
    let name: String
    let tail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("尾号 \(tail)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(action: bluetooth.identify) {
                    Label(bluetooth.identifyBusy ? "正在识别…" : "识别这台", systemImage: "scope")
                }.disabled(!bluetooth.identifySupported || bluetooth.identifyBusy)
                    .accessibilityLabel("识别\(name)，设备提亮并显示大编号约5秒")
            }
            if !bluetooth.identifyMessage.isEmpty {
                Text(bluetooth.identifyMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct WiFiSettingsView: View {
    @ObservedObject var bluetooth: BluetoothMonitor
    @ObservedObject private var research = ResearchBackup.shared
    @State private var ssid = ""
    @State private var password = ""
    @State private var open = false
    var body: some View {
        Form {
            Section("数据同步") {
                Text(bluetooth.batchMessage)
                Text(bluetooth.backupMessage).font(.footnote).foregroundStyle(.secondary)
                Text(research.message).font(.footnote).foregroundStyle(.secondary)
                Text("默认缓存5分钟，低电量10分钟。等待下一批上传时，Wi-Fi可暂时关闭。手机靠近并且App获准运行时，可备份设备上传失败的数据。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("设备网络") {
                if let state = bluetooth.modeState, state.isWiFiLatched || state.requiresUploadIntervention {
                    Text(state.requiresUploadIntervention ? "上传需要处理，自动联网已暂停" : "多次连接未成功，已暂停自动联网以节省电量")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("重新尝试 Wi-Fi", action: bluetooth.retryModeWiFi)
                        .disabled(!bluetooth.modeSupported || bluetooth.modeBusy)
                    if bluetooth.modeBusy { ProgressView("正在重试…") }
                }
                if let state = bluetooth.wifiState {
                    LabeledContent("状态", value: !state.available ? "设备不支持 Wi-Fi" : state.connecting ? "正在连接" : state.connected ? "已连接（设备回读）" : "未连接")
                    if !state.ssid.isEmpty { LabeledContent("网络名称", value: state.ssid) }
                    if state.connected { LabeledContent("IP 地址", value: state.ip) }
                    if state.error != 0 { Text("设备错误码：\(state.error)").foregroundStyle(.orange) }
                }
                Text(bluetooth.wifiMessage).font(.footnote).foregroundStyle(.secondary)
                Button("刷新状态", action: bluetooth.refreshWiFi).disabled(!bluetooth.wifiSupported || bluetooth.wifiBusy)
            }
            Section("附近 Wi-Fi") {
                Button(bluetooth.wifiBusy ? "正在处理…" : "搜索附近 Wi-Fi", action: bluetooth.searchWiFi)
                    .disabled(!bluetooth.wifiSupported || bluetooth.wifiBusy)
                ForEach(bluetooth.wifiNetworks) { network in
                    Button {
                        ssid = network.ssid; open = network.open; password = ""
                    } label: {
                        HStack {
                            Image(systemName: network.open ? "wifi" : "lock.fill")
                            Text(network.ssid); Spacer()
                            if !network.supported { Text("暂不支持").font(.caption) }
                            if ssid == network.ssid { Image(systemName: "checkmark") }
                        }
                    }.disabled(bluetooth.wifiBusy || !network.supported)
                }
            }
            if !ssid.isEmpty { Section {
                LabeledContent("已选网络", value: ssid)
                if !open {
                    SecureField("Wi-Fi 密码", text: $password).textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { values in password = values.first ?? "" }
                    Text("可从 iPhone 的“密码”App复制此网络密码，再点粘贴。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("发送网络配置") {
                    if bluetooth.configureWiFi(ssid: ssid, password: password, open: open) { password = "" }
                }.disabled(!bluetooth.wifiSupported || bluetooth.wifiBusy || DeviceWiFiCommand.credentials(ssid: ssid, password: password, open: open) == nil)
            } header: { Text("配置 Wi-Fi") } footer: {
                Text("设备搜索2.4 GHz网络。先发送配置，再连接。密码仅通过加密蓝牙发送，不保存在手机上。")
            } }
            if let state = bluetooth.wifiState, state.configured {
                Section("已配置网络") {
                    Text(state.ssid)
                    Button("连接此网络（无需再次输入密码）", action: bluetooth.connectWiFi)
                        .disabled(!bluetooth.wifiSupported || bluetooth.wifiBusy)
                }
            }
        }.navigationTitle("Wi-Fi")
            .onAppear {
                bluetooth.beginOperationSession()
                if bluetooth.ready { bluetooth.refreshWiFi(); bluetooth.searchWiFi() }
            }
            .onDisappear {
                password = ""; ssid = ""
                bluetooth.endOperationSession()
            }
            .onChange(of: bluetooth.ready) { _, ready in
                if ready { bluetooth.refreshWiFi(); bluetooth.searchWiFi() }
                else { password = ""; ssid = "" }
            }
            .onChange(of: open) { _, _ in password = "" }
    }
}

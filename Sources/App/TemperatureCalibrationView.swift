import SwiftUI

struct TemperatureCalibrationView: View {
    @ObservedObject var bluetooth: BluetoothMonitor
    let deviceName: String
    let hardwareTail: String
    let expectedUseMode: () -> DeviceUseMode
    let requestTemperatureMode: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var roomReference = ""
    @State private var coldReference = ""
    @State private var pendingPreparation: SimpleCalibrationPreparationIntent?
    @State private var modeRequestIssued = false
    @State private var confirmation: Confirmation?
    @State private var confirmationGeneration: UInt32?
    @State private var confirmationSession: UInt32?
    @State private var localMessage = ""
    @State private var confirmedCompletion = ""
    @State private var comparisonPoint: Int?
    @State private var comparisonDeadline: TimeInterval?
    @State private var comparisonAttempt: NTCCalibrationAttempt?
    @State private var comparisonID: UInt32?
    @State private var timedOutPoint: Int?

    private var state: NTCCalibrationStatus? { bluetooth.calibrationState }
    private var wizard: SimpleCalibrationWizardState {
        SimpleCalibrationWizardState(
            connected: bluetooth.ready,
            supported: bluetooth.calibrationComparisonSupported,
            canOperate: bluetooth.operationState?.canOperate != false,
            modeReady: bluetooth.calibrationModeReadiness == .ready,
            preparationRequested: pendingPreparation != nil,
            busy: bluetooth.calibrationBusy,
            status: state)
    }
    private var refreshKey: String { "\(bluetooth.ready)-\(scenePhase == .active)" }
    private var progressKey: String {
        "\(bluetooth.calibrationModeReadiness)-\(bluetooth.modeBusy)-\(bluetooth.calibrationBusy)-" +
        "\(state?.generation ?? 0)-\(state?.draftSessionID ?? 0)-\(state?.sessionOwned ?? false)-" +
        "\(state?.sessionActive ?? false)-\(state?.sessionToken ?? 0)-" +
        "\(state?.hasDraft ?? false)-\(state?.comparison?.id ?? 0)-\(state?.comparison?.phase.rawValue ?? 0)-\(state?.comparison?.count ?? 0)"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("设备", value: "\(deviceName) · \(hardwareTail)")
                Text("同一杯水，先测常温，再降温测冷水。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }

            currentStep
            primaryAction

            if !statusMessage.isEmpty {
                Section {
                    Text(statusMessage)
                        .foregroundStyle(localMessage.isEmpty ? Color.secondary : Color.orange)
                        .accessibilityIdentifier("calibration-status-message")
                }
            }

            Section {
                DisclosureGroup("操作提示") {
                    Text("只浸入允许接触液体的探针部分，机身保持干燥。探针和参考温度计不要贴杯壁，并轻轻搅匀。")
                    Text("冷水建议约 14°C，但不限定固定温度；参考温度必须比第一点至少低 10°C。")
                    Text("温度记录后会自动停下，再填写参考温度计读数。最后点击保存，才会更新设备的校准。")
                }.font(.subheadline)
            }
        }
        .navigationTitle("温度校准")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { bluetooth.beginOperationSession() }
        .onDisappear {
            cancelUnfinishedComparison()
            bluetooth.endOperationSession()
        }
        .task(id: refreshKey) {
            guard bluetooth.ready, scenePhase == .active else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(30 * 60))
            while clock.now < deadline {
                guard !Task.isCancelled, bluetooth.ready, scenePhase == .active else { return }
                if !bluetooth.calibrationBusy { bluetooth.refreshCalibration() }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .task(id: comparisonDeadline) {
            guard let deadline = comparisonDeadline else { return }
            let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard comparisonDeadline == deadline else { return }
            endComparisonWithRetry()
        }
        .onChange(of: progressKey) { _, _ in
            advancePreparationIfReady()
            advanceComparisonIfReady()
        }
        .onChange(of: bluetooth.ready) { _, ready in
            if !ready, comparisonDeadline != nil { endComparisonWithRetry(message: "连接已中断，请靠近设备后重新测量。") }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, comparisonDeadline != nil { endComparisonWithRetry() }
        }
        .onChange(of: bluetooth.calibrationMessage) { _, message in
            if message.hasPrefix("校准已保存到设备") {
                confirmedCompletion = "校准完成，已保存到设备。"
                localMessage = ""
            }
        }
        .alert(item: $confirmation) { action in
            Alert(title: Text(action.title), message: Text(action.message),
                  primaryButton: action.destructive
                    ? .destructive(Text(action.button)) { perform(action) }
                    : .default(Text(action.button)) { perform(action) },
                  secondaryButton: .cancel(Text("返回")))
        }
    }

    @ViewBuilder private var currentStep: some View {
        if !confirmedCompletion.isEmpty {
            instruction("校准完成", confirmedCompletion, "checkmark.circle.fill")
        } else if timedOutPoint != nil {
            instruction("本次测量已结束", "请搅匀水后重新测量。", "arrow.clockwise")
        } else if let point = comparisonPoint, comparisonDeadline != nil {
            measuringSection(point: point)
        } else { switch wizard.step {
        case .connect:
            instruction("连接设备", "请靠近驭酒仪并保持蓝牙开启。连接后会自动读取校准状态。", "antenna.radiowaves.left.and.right")
        case .updateFirmware:
            instruction("需要更新设备", "当前设备不支持安全的两点校准。更新固件后再继续。", "arrow.triangle.2.circlepath")
        case .readOnly:
            instruction("需要操作权限", "当前账号只能查看这台设备，不能切换模式或保存校准。", "lock")
        case .loading:
            instruction("正在连接", "请稍候。", "arrow.clockwise")
        case .prepare:
            instruction("先测常温水", "把两根探针和参考温度计放入同一杯水中，再开始对比。", "thermometer.medium")
        case .preparingMode:
            instruction("正在准备", "请稍候，完成后就能记录常温。", "hourglass")
        case .anotherPhone:
            instruction("另一部手机正在校准", "请等待对方完成或会话到期。这里不会覆盖对方的记录。", "iphone.gen2")
        case let .resume(draft):
            resumeSection(draft)
        case let .startComparison(point):
            comparisonStartSection(point: point)
        case let .measuring(point, _):
            measuringSection(point: point)
        case .retryComparison:
            instruction("本次测量已结束", "请搅匀水后重新测量。", "arrow.clockwise")
        case .recordRoom:
            measurementSection(title: "常温已记录", detail: "温度已记录，请填写参考温度计读数。", reference: $roomReference)
        case let .recordCold(reference):
            measurementSection(title: "冷水已记录", detail: "温度已记录，请填写参考温度计读数。常温为 \(temperature(reference))，冷水需至少低 10°C。", reference: $coldReference)
        case let .preview(room, cold):
            previewSection(title: "冷水已完成 · 核对后保存", firstLabel: "常温", first: room, secondLabel: "冷水", second: cold)
        case let .legacyPreview(cold, warm):
            previewSection(title: "核对上次记录", firstLabel: "旧流程第一点（低温）", first: cold,
                           secondLabel: "旧流程第二点（高温）", second: warm)
        case .inconsistentDraft:
            instruction("上次记录无法安全续接", "两个探针的记录不一致或温差不足。当前生效校准未改变，可以明确重新开始本流程。", "exclamationmark.triangle")
        case .working:
            instruction("正在处理", "请保持连接。", "hourglass")
        } }
    }

    @ViewBuilder private func comparisonStartSection(point: Int) -> some View {
        if point == 1, let reference = firstReference {
            instruction("常温已完成", "参考温度 \(temperature(reference))。将同一杯水降温至约 14°C，再开始第二次对比。", "checkmark.circle.fill")
        } else {
            instruction("第 1 步 · 常温水", "把两根探针和参考温度计放入水中，轻轻搅匀。", "thermometer.medium")
        }
    }

    private func measuringSection(point: Int) -> some View {
        Section(point == 0 ? "正在测量常温" : "正在测量冷水") {
            Text("保持探针浸入水中，轻轻搅匀。最多 30 秒，完成后会自动停下。")
                .font(.subheadline).foregroundStyle(.secondary)
            if let state, state.validChannelMask & 3 == 3,
               (state.sampleAgeMilliseconds ?? UInt32.max) <= 6000 {
                LabeledContent("P1", value: String(format: "%.1f°C", Double(state.effectiveTemperaturesMilliC[0]) / 1000))
                LabeledContent("P2", value: String(format: "%.1f°C", Double(state.effectiveTemperaturesMilliC[1]) / 1000))
            } else {
                Text("请检查两根探针是否已连接。")
            }
        }
    }

    private func instruction(_ title: String, _ detail: String, _ icon: String) -> some View {
        Section {
            Label(title, systemImage: icon).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func resumeSection(_ draft: SimpleCalibrationDraft) -> some View {
        Section {
            switch draft {
            case let .firstPoint(reference):
                Text("发现一条未完成记录").font(.headline)
                Text("第一点是 \(temperature(reference))。只有确认它确实来自本次常温水时才继续；否则重新开始。")
                    .font(.subheadline).foregroundStyle(.secondary)
            case let .roomThenCold(room, cold):
                Text("发现常温→冷水记录").font(.headline)
                Text("已记录 \(temperature(room)) 和 \(temperature(cold))。继续后可核对并保存。")
                    .font(.subheadline).foregroundStyle(.secondary)
            case let .legacyColdThenWarm(cold, warm):
                Text("发现旧流程记录").font(.headline)
                Text("记录顺序为低温 \(temperature(cold)) → 高温 \(temperature(warm))。可以按旧顺序继续核对，或重新开始常温→冷水流程。")
                    .font(.subheadline).foregroundStyle(.secondary)
            case .empty:
                Text("未发现可继续的记录。")
            case .inconsistent:
                Text("上次记录不完整或不一致，请重新开始。")
            }
        }
    }

    private func measurementSection(title: String, detail: String,
                                    reference: Binding<String>?) -> some View {
        Section(title) {
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
            if let round = state?.comparison, round.phase == .frozen {
                LabeledContent("P1 已记录", value: temperature(Double(round.effectiveMeansMilliC[0]) / 1000))
                LabeledContent("P2 已记录", value: temperature(Double(round.effectiveMeansMilliC[1]) / 1000))
            }
            if let reference {
                HStack {
                    TextField("参考温度计读数", text: reference)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("°C").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func previewSection(title: String, firstLabel: String, first: Double,
                                secondLabel: String, second: Double) -> some View {
        Section(title) {
            LabeledContent(firstLabel, value: temperature(first))
            LabeledContent(secondLabel, value: temperature(second))
            if let state, let preview = NTCCalibrationPreview(status: state) {
                ForEach(preview.channels, id: \.channel.rawValue) { item in
                    let raw = Double(state.point(item.channel, index: 1, draft: true)?.rawMilliC ?? 0) / 1000
                    let current = state.recordedEffectiveTemperature(channel: item.channel, point: 1)
                    LabeledContent("\(item.channel.label) 已记录 → 保存后",
                                   value: "\(temperature(current)) → \(temperature(item.corrected(rawCelsius: raw)))")
                }
                Text("核对后点击保存。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("设备尚未确认可保存的结果，请刷新后再核对。")
                    .font(.subheadline).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var primaryAction: some View {
        Section {
            if !confirmedCompletion.isEmpty {
                Button("已保存到设备") {}.disabled(true)
            } else if let point = timedOutPoint {
                Button("重新测量") { beginComparison(point: point) }.disabled(!canStartPreparation)
            } else if comparisonDeadline != nil {
                Button("结束本次测量") { endComparisonWithRetry() }
            } else { switch wizard.step {
            case .connect, .loading, .updateFirmware:
                Button("刷新设备状态") { bluetooth.refreshCalibration() }
                    .disabled(!bluetooth.ready || bluetooth.calibrationBusy)
            case .prepare:
                Button("开始对比温度") { beginComparison(point: 0) }
                    .disabled(!canStartPreparation)
                    .accessibilityIdentifier("calibration-primary")
            case .preparingMode:
                Button(bluetooth.modeBusy ? "正在准备…" : "重试准备") {
                    modeRequestIssued = false; advancePreparationIfReady()
                }.disabled(bluetooth.modeBusy)
            case let .resume(draft):
                Button(draft == .inconsistent ? "重新开始" : "继续上次记录") {
                    if draft == .inconsistent { requestConfirmation(.restart) }
                    else { startPreparation(.resume) }
                }.disabled(!canStartPreparation)
                if draft != .inconsistent {
                    Button("重新开始常温→冷水", role: .destructive) { requestConfirmation(.restart) }
                        .disabled(!canStartPreparation)
                }
            case .recordRoom:
                Button("确认常温") { capture(point: 0, text: roomReference) }
                    .disabled(referenceValue(roomReference) == nil || !canMutate)
                    .accessibilityIdentifier("calibration-primary")
            case let .recordCold(room):
                Button("确认冷水") { capture(point: 1, text: coldReference) }
                    .disabled(!coldReferenceAllowed(room: room) || !canMutate)
                    .accessibilityIdentifier("calibration-primary")
            case .preview, .legacyPreview:
                Button("保存校准") { requestConfirmation(.save) }
                    .disabled(!canMutate || state?.readyToCommit != true || preview == nil)
                    .accessibilityIdentifier("calibration-primary")
            case .inconsistentDraft:
                Button("重新开始") { requestConfirmation(.restart) }
                    .disabled(!canStartPreparation)
            case let .startComparison(point), let .retryComparison(point):
                Button("开始对比温度") { beginComparison(point: point) }.disabled(!canStartPreparation)
            case .measuring:
                Button("结束本次测量") { endComparisonWithRetry() }
            default:
                Button(primaryWaitingTitle) {}.disabled(true)
            } }
        }
    }

    private var canStartPreparation: Bool {
        bluetooth.ready && bluetooth.calibrationSupported && !bluetooth.calibrationBusy &&
            bluetooth.operationState?.canOperate != false
    }
    private var canMutate: Bool {
        canStartPreparation && bluetooth.calibrationModeReadiness == .ready &&
            state?.sessionOwned == true && bluetooth.calibrationSessionValid &&
            state?.commandPending != true
    }
    private var preview: NTCCalibrationPreview? { state.flatMap(NTCCalibrationPreview.init(status:)) }
    private var primaryWaitingTitle: String {
        switch wizard.step {
        case .anotherPhone: return "等待另一部手机完成"
        case .readOnly: return "当前账号不可操作"
        case .working: return "正在处理…"
        default: return "请先完成当前步骤"
        }
    }
    private var statusMessage: String {
        if !confirmedCompletion.isEmpty { return "" }
        if !localMessage.isEmpty { return localMessage }
        return SimpleCalibrationUserMessage.visibleDiagnostic(bluetooth.calibrationMessage)
    }

    private func startPreparation(_ kind: SimpleCalibrationPreparationKind) {
        if comparisonAttempt == nil {
            let deadline = ProcessInfo.processInfo.systemUptime + NTCCalibrationComparisonTiming.maximumSeconds
            guard let attempt = bluetooth.beginCalibrationAttempt(deadline: deadline) else { return }
            comparisonAttempt = attempt; comparisonDeadline = deadline
        }
        guard let state else {
            localMessage = "尚未读到设备校准状态，请刷新后再操作。"
            bluetooth.refreshCalibration()
            return
        }
        localMessage = ""
        pendingPreparation = SimpleCalibrationPreparationIntent(kind: kind, status: state)
        modeRequestIssued = false
        advancePreparationIfReady()
    }

    private func advancePreparationIfReady() {
        if let deadline = comparisonDeadline, ProcessInfo.processInfo.systemUptime >= deadline {
            endComparisonWithRetry(); return
        }
        guard let preparation = pendingPreparation, canStartPreparation else { return }
        guard let state else { bluetooth.refreshCalibration(); return }
        guard preparation.stillMatches(state) else {
            endComparisonWithRetry(message: "设备记录已变化，请刷新后重新测量。")
            bluetooth.refreshCalibration()
            return
        }
        guard bluetooth.calibrationModeReadiness == .ready else {
            if bluetooth.calibrationModeReadiness == .switchRequired,
               !bluetooth.modeBusy, !modeRequestIssued {
                modeRequestIssued = true
                requestTemperatureMode()
            }
            bluetooth.refreshCalibration()
            return
        }
        pendingPreparation = nil
        modeRequestIssued = false
        guard let attempt = comparisonAttempt else { return }
        switch preparation.kind {
        case .begin, .resume: bluetooth.beginCalibration(replaceDraft: false, attempt: attempt)
        case .restart: bluetooth.beginCalibration(replaceDraft: true, attempt: attempt)
        }
    }

    private func beginComparison(point: Int) {
        if let previous = comparisonAttempt { bluetooth.cancelCalibrationAttempt(previous) }
        let deadline = ProcessInfo.processInfo.systemUptime + NTCCalibrationComparisonTiming.maximumSeconds
        guard let attempt = bluetooth.beginCalibrationAttempt(deadline: deadline) else { return }
        comparisonPoint = point
        comparisonID = nil
        timedOutPoint = nil
        localMessage = ""
        pendingPreparation = nil
        comparisonAttempt = attempt; comparisonDeadline = deadline
        if point == 0 { roomReference = "" } else { coldReference = "" }
        if state?.sessionOwned == true && bluetooth.calibrationModeReadiness == .ready {
            advanceComparisonIfReady()
        } else {
            startPreparation(state?.hasDraft == true ? .resume : .begin)
        }
    }

    private func advanceComparisonIfReady() {
        guard let deadline = comparisonDeadline else { return }
        guard ProcessInfo.processInfo.systemUptime < deadline else { endComparisonWithRetry(); return }
        guard bluetooth.ready, let state else { return }
        if let id = comparisonID {
            guard let round = state.comparison, round.id == id else { return }
            if round.phase == .frozen && !bluetooth.calibrationBusy {
                if let attempt = comparisonAttempt { bluetooth.completeCalibrationAttempt(attempt) }
                comparisonAttempt = nil
                comparisonPoint = nil; comparisonID = nil; comparisonDeadline = nil
                localMessage = ""
            } else if round.phase == .timeout || round.phase == .cancelled {
                endComparisonWithRetry()
            }
            return
        }
        guard pendingPreparation == nil, state.sessionOwned,
              !bluetooth.calibrationBusy, bluetooth.calibrationModeReadiness == .ready else { return }
        guard let point = comparisonPoint else {
            // Explicit resume/restart has acquired its draft; a new measurement
            // still requires the separate Start comparison tap.
            comparisonDeadline = nil
            if let attempt = comparisonAttempt { bluetooth.completeCalibrationAttempt(attempt) }
            comparisonAttempt = nil
            return
        }
        guard let attempt = comparisonAttempt,
              let id = bluetooth.startCalibrationComparison(point: point, attempt: attempt) else {
            endComparisonWithRetry(message: "本次测量未开始，请刷新后重试。")
            return
        }
        comparisonID = id
    }

    private func endComparisonWithRetry(message: String = "") {
        let point = comparisonPoint ?? (firstReference == nil ? 0 : 1)
        let attempt = comparisonAttempt
        let observedID = state?.comparison?.phase == .measuring ? state?.comparison?.id : nil
        comparisonDeadline = nil; comparisonPoint = nil; comparisonID = nil
        comparisonAttempt = nil
        pendingPreparation = nil; modeRequestIssued = false
        timedOutPoint = point
        localMessage = message
        if let attempt {
            bluetooth.cancelCalibrationAttempt(attempt)
        } else if let observedID {
            // Recovery of an already observed device round; never an unsent START.
            bluetooth.cancelCalibrationComparison(id: observedID)
        }
    }

    private func cancelUnfinishedComparison() {
        if comparisonDeadline != nil || state?.comparison?.phase == .measuring {
            endComparisonWithRetry()
        }
    }

    private func capture(point: Int, text: String) {
        guard canMutate, let value = referenceValue(text) else { return }
        if point == 1, let first = firstReference,
           !SimpleCalibrationWizardState.hasMinimumSpan(roomCelsius: first, coldCelsius: value) {
            localMessage = "冷水参考温度需比第一点至少低 10°C。"
            return
        }
        guard state?.comparison?.phase == .frozen, state?.comparison?.point == point else {
            localMessage = "请先重新测量并记录温度。"; return
        }
        bluetooth.bindCalibrationComparison(referenceCelsius: value)
    }

    private var firstReference: Double? {
        guard let point = state?.point(.probe1, index: 0, draft: true) else { return nil }
        return Double(point.referenceMilliC) / 1000
    }
    private func coldReferenceAllowed(room: Double) -> Bool {
        referenceValue(coldReference).map {
            SimpleCalibrationWizardState.hasMinimumSpan(roomCelsius: room, coldCelsius: $0)
        } == true
    }
    private func referenceValue(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), value.isFinite, (-40...125).contains(value) else { return nil }
        return value
    }
    private func temperature(_ value: Double) -> String { String(format: "%.2f°C", value) }

    private func requestConfirmation(_ action: Confirmation) {
        guard let state else { return }
        confirmationGeneration = state.generation
        confirmationSession = state.draftSessionID
        confirmation = action
    }
    private func perform(_ action: Confirmation) {
        guard let state, state.generation == confirmationGeneration,
              state.draftSessionID == confirmationSession else {
            localMessage = "设备记录已变化，请刷新后重新核对。"
            return
        }
        switch action {
        case .restart: startPreparation(.restart)
        case .save:
            guard canMutate, state.readyToCommit, preview != nil else {
                localMessage = "设备尚未确认可保存的结果。"; return
            }
            bluetooth.commitCalibration()
        }
    }

    private enum Confirmation: String, Identifiable {
        case restart, save
        var id: String { rawValue }
        var title: String { self == .restart ? "重新开始校准？" : "保存 P1、P2 校准？" }
        var message: String {
            self == .restart ? "未完成的记录会被替换，当前已经生效的校准保持不变。" :
                "设备将分别保存 P1、P2 的新参数。只有设备回读确认后才会显示完成。"
        }
        var button: String { self == .restart ? "重新开始" : "保存" }
        var destructive: Bool { self == .restart }
    }
}

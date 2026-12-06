import SwiftUI
import Charts

struct Product1203DeviceRow: View {
    let row: Product1203Client.Row
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { tick in
            let now = max(Date(), tick.date)
            if row.isFresh(at: now) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(degrees(row.wineTemperature)).font(.title2.weight(.bold)).monospacedDigit()
                            .temperatureInk(row.currentLamp(at: now))
                        TemperatureSourceIcon(source: "bluetooth")
                        Spacer()
                        TargetTemperatureMark(value: row.targetLabel).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(row.title).font(.subheadline)
                    probeValues(row.sample.temperatures)
                }.foregroundStyle(.primary).padding(.vertical, 5)
            }
        }
    }
}

private func degrees(_ value: Double?) -> String { value.map { String(format: "%.1f°C", $0) } ?? "—" }

private func probeValues(_ raw: [Int16?]) -> some View {
    let names = ["P1", "P2", "环境"]
    return HStack(spacing: 12) {
        ForEach(names.indices, id: \.self) { i in
            Text(names[i] + " " + (raw[i].map { String(format: "%.1f°", Double($0)/10) } ?? "—"))
        }
    }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
}

struct Product1203MonitorView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var client: Product1203Client
    @ObservedObject private var log: Product1203MeasurementLog
    let id: UUID
    @State private var route = Product1203Presentation()
    @State private var field = ProbeField.target
    @State private var confirmConnectionChange = false
    @State private var archived: [Product1203MeasurementLog.Point] = []
    @State private var archivedScope: String?
    private var row: Product1203Client.Row? { client.rows.first { $0.id == id } }
    private var measuring: Bool { client.measuringID == id }
    private var displayedPoints: [Product1203MeasurementLog.Point] {
        log.deviceID == id ? log.points : (archivedScope == log.scope ? archived : [])
    }
    init(client: Product1203Client, id: UUID) {
        self.client = client; self.id = id; self.log = client.measurementLog
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TimelineView(.periodic(from: .now, by: 2)) { tick in
                    let now = max(Date(), tick.date)
                    let fresh = row?.isFresh(at: now) == true
                    VStack(spacing: 12) {
                        DetailTemperatureReading(value: fresh ? row?.wineTemperature : nil,
                                                 lamp: row?.currentLamp(at: now))
                        probeValues(fresh ? (row?.sample.temperatures ?? [nil,nil,nil]) : [nil,nil,nil])
                        HStack {
                            TemperatureSourceIcon(source: fresh ? "bluetooth" : nil)
                            Text(fresh ? "蓝牙" : "等待温度更新")
                            if fresh, let row, !row.sample.usesZoneLamp, let status = row.sample.drinkText { Text(status) }
                            if fresh, row?.sample.usesZoneLamp == true,
                               let code = row?.currentLamp(at: now)?.code, code == 201 || code == 210 { Text("酒温适饮") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 24)
                        .background(.background, in: RoundedRectangle(cornerRadius: 22))
                }
                VStack(spacing: 0) {
                    Button { edit(.target) } label: {
                        HStack {
                            TargetTemperatureMark(value: client.knownTargetLabel(id))
                            Spacer(); Image(systemName: "chevron.right").font(.caption)
                        }.padding(16)
                    }.disabled(row?.isFresh(at: Date()) != true)
                    Divider().padding(.horizontal)
                    Toggle(isOn: Binding(get: { log.remindersEnabled(for: id) }, set: { enabled in
                        client.setArrivalReminder(enabled, for: id)
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("到温提醒", systemImage: "bell")
                            Text(row?.sample.usesZoneLamp == true ? "降入目标区间后，两支酒温探头连续在区间内 15 秒时提醒" :
                                row?.sample.supportsBroadcastTarget == true ? "收到蓝牙温度更新、驭酒仪转为蓝灯常亮时提醒" :
                                (measuring ? "驭酒仪转为蓝灯常亮时提醒" : "连接设备后可接收到温提醒")).font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(!measuring && row?.sample.supportsBroadcastTarget != true && !log.remindersEnabled(for: id)).padding(16)
                }.foregroundStyle(.primary).background(.background, in: RoundedRectangle(cornerRadius: 16))
                if !log.message.isEmpty { Text(log.message).font(.footnote).foregroundStyle(.secondary) }
                ProbeMeasurementChart(points: displayedPoints)
                if let row, !client.hasMeasurementLink(id) {
                    Button("连接设备") {
                        if client.measuringID != nil && !measuring { confirmConnectionChange = true }
                        else { edit(.connect) }
                    }.buttonStyle(.bordered)
                        .disabled(!row.isFresh(at: Date()) || row.connectable == false)
                }
                NavigationLink { ProbeRecords(log: log, id: id, archived: archived, scope: archivedScope) } label: {
                    HStack {
                        Label("测温记录", systemImage: "clock.arrow.circlepath")
                        Spacer(); Image(systemName: "chevron.right").font(.caption)
                    }.padding(18).foregroundStyle(.primary).background(.background, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
            }.padding(20)
        }.background(Color(uiColor: .systemGroupedBackground)).tint(.teal)
            .navigationTitle(client.knownTitle(id)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { edit(.name) } label: { Image(systemName: "pencil") }.disabled(row?.isFresh(at: Date()) != true).accessibilityLabel("修改设备名称")
                }
            }
            .task(id: log.scope) { refreshArchive() }
            .onChange(of: log.deviceID) { _, _ in refreshArchive() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refreshArchive() } }
            .confirmationDialog("连接这台驭酒仪？", isPresented: $confirmConnectionChange, titleVisibility: .visible) {
                Button("切换连接") { edit(.connect) }
                Button("取消", role: .cancel) {}
            } message: { Text("当前设备将切换为接收广播。") }
            .modifier(ProbeEditorPresenter(client: client, route: $route, field: field))
    }
    private func edit(_ value: ProbeField) { field = value; route.open(id, client: client) }
    private func refreshArchive() {
        archived = log.deviceID == id ? [] : log.archivedPoints(for: id)
        archivedScope = log.scope
    }
}

private struct ProbeMeasurementChart: View {
    let points: [Product1203MeasurementLog.Point]
    private struct Sample: Identifiable {
        let id: String
        let date: Date
        let average: Double
        let series: Int64
    }
    private func samples(in window: ClosedRange<Date>) -> [Sample] {
        var result: [Sample] = []
        var segment: Int64?
        var series: Int64 = 0
        for point in points where point.end >= window.lowerBound && point.start <= window.upperBound {
            guard let average = point.average else { segment = nil; continue }
            if segment != point.segment { series = point.id; segment = point.segment }
            let start = max(point.start, window.lowerBound), end = min(point.end, window.upperBound)
            result.append(.init(id: "\(point.id)-start", date: start, average: average, series: series))
            if end > start {
                result.append(.init(id: "\(point.id)-end", date: end, average: average, series: series))
            }
        }
        return result
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { tick in
            let from = tick.date.addingTimeInterval(-1800)
            let recent = samples(in: from...tick.date)
            VStack(alignment: .leading, spacing: 16) {
                Text("近 30 分钟温度").font(.subheadline.weight(.semibold))
                if recent.isEmpty {
                    Text("收到温度后显示曲线").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).frame(height: 100)
                } else {
                    Chart(recent) { point in
                        LineMark(x: .value("时间", point.date), y: .value("°C", point.average),
                                 series: .value("片段", String(point.series)))
                            .interpolationMethod(.stepEnd)
                        if point.id == recent.last?.id {
                            PointMark(x: .value("时间", point.date), y: .value("°C", point.average)).symbolSize(20)
                        }
                    }.foregroundStyle(.teal).chartXScale(domain: from...tick.date)
                        .chartYScale(domain: .automatic(includesZero: false)).chartYAxisLabel("°C").frame(height: 140)
                }
            }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

private struct ProbeRecords: View {
    @ObservedObject var log: Product1203MeasurementLog
    let id: UUID
    let archived: [Product1203MeasurementLog.Point]
    let scope: String?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            let cutoff = tick.date.addingTimeInterval(-Product1203MeasurementLog.retention)
            let points = log.deviceID == id ? log.points : (scope == log.scope ? archived : [])
            let records = points.filter { $0.end >= cutoff }
            List {
                if records.isEmpty { Text("最近 48 小时暂无测温记录").foregroundStyle(.secondary) }
                ForEach(records.reversed()) { point in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(interval(from: max(cutoff, point.start), to: point.end)).font(.subheadline)
                            Spacer(); Text(degrees(point.average)).fontWeight(.semibold)
                        }
                        Text("P1 " + degrees(point.values[0]) + "   P2 " + degrees(point.values[1]) + "   环境 " + degrees(point.values[2]))
                            .font(.caption).foregroundStyle(.secondary)
                    }.monospacedDigit()
                }
            }
        }.navigationTitle("测温记录")
    }
    private func interval(from start: Date, to end: Date) -> String {
        let dateTime = Date.FormatStyle.dateTime.month().day().hour().minute().second()
        let first = start.formatted(dateTime)
        guard end > start else { return first }
        let sameDay = Calendar.current.isDate(start, inSameDayAs: end)
        return first + "–" + (sameDay ? end.formatted(.dateTime.hour().minute().second()) : end.formatted(dateTime))
    }
}

private enum ProbeField { case target, name, connect }

private struct ProbeEditorPresenter: ViewModifier {
    @ObservedObject var client: Product1203Client
    @Binding var route: Product1203Presentation
    let field: ProbeField
    func body(content: Content) -> some View {
        let owner = route.owner
        content.sheet(item: $route.presented, onDismiss: { route.dismissed(owner, client: client) }) { session in
            ProbeEditor(client: client, session: session, field: field)
        }.onDisappear { if let owner { route.dismissed(owner, client: client) } }
    }
}

private struct ProbeEditor: View {
    @ObservedObject var client: Product1203Client
    let session: Product1203Client.Session
    let field: ProbeField
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String?
    @State private var saving = false
    private var requestedName: String? {
        guard let draft, let name = DeviceAlias.normalized(draft), name != client.alias else { return nil }
        return name
    }
    private var writingName: Bool {
        field == .name && (client.phase == .writing || client.phase == .verifying)
    }
    private func saveName() {
        guard client.session == session, client.phase == .ready, let requestedName else { return }
        saving = true
        client.saveAlias(requestedName, in: session)
    }
    var body: some View {
        NavigationStack {
            Form {
                if client.session == session {
                    if client.phase == .ready, let range = client.range {
                        if field == .connect {
                            Text("已连接驭酒仪")
                        } else if field == .target {
                            let suggested = range.midpoint.map(TemperatureRange.format) ?? TemperatureRange.defaultTargetText
                            let request = TemperatureRange(target: draft ?? suggested)
                            Section {
                                LabeledContent("目标温度（°C）") {
                                    TextField("输入温度", text: binding(suggested)).keyboardType(.numbersAndPunctuation)
                                        .multilineTextAlignment(.trailing)
                                }
                                if range.isSet && range.storedTarget == nil {
                                    LabeledContent("设备原温区", value: range.displayInterval)
                                }
                                if let request { LabeledContent("适饮温区（±1°C）", value: request.displayInterval) }
                                if request != TemperatureRange.defaultRange {
                                    Button("使用默认温度（\(TemperatureRange.defaultTargetText)°C）") {
                                        draft = TemperatureRange.defaultTargetText
                                    }
                                }
                                Button("保存目标温度") {
                                    if let request { saving = true; client.saveRange(request, in: session) }
                                }.disabled(request == nil || request == range)
                            }
                        } else if let alias = client.alias {
                            TextField("设备名称", text: binding(alias))
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .submitLabel(.done).onSubmit(saveName)
                            if let draft, DeviceAlias.normalized(draft) == nil {
                                Text("名称最多 20 个字符、64 个 UTF-8 字节，不能包含控制字符。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } else { Text("无法读取名称，请重新连接。") }
                    } else if client.phase == .waitingForButton {
                        Label("请双击驭酒仪按键", systemImage: "hand.tap")
                        Text("设备显示 PAIR 后，在 iPhone 上确认配对。")
                    } else if client.phase == .failed {
                        Button("重新连接") { saving = false; client.retry(session) }
                    } else {
                        ProgressView(saving ? "正在保存并核对" : "正在连接驭酒仪")
                    }
                    if let message = client.message { Text(message).font(.footnote) }
                }
            }.navigationTitle(field == .connect ? "连接设备" : field == .target ? "目标温度" : "设备名称").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if field == .name {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { dismiss() }.disabled(writingName)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存", action: saveName)
                                .disabled(client.session != session || client.phase != .ready || requestedName == nil)
                        }
                    } else {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                    }
                }
        }.tint(.teal)
            .interactiveDismissDisabled(writingName)
            .onChange(of: client.phase) { _, next in
                if field == .connect && next == .ready {
                    client.startMeasuring(session.device)
                    dismiss()
                }
                if saving && next == .ready && client.message == "设备已读回，设置已生效" { dismiss() }
            }
            .onChange(of: client.session) { _, next in if next != session { dismiss() } }
    }
    private func binding(_ initial: String) -> Binding<String> {
        Binding(get: { draft ?? initial }, set: { draft = $0 })
    }
}

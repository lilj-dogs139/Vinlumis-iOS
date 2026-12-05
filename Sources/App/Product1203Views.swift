import SwiftUI
import Charts

struct Product1203DeviceRow: View {
    let row: Product1203Client.Row
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { tick in
            let fresh = row.isFresh(at: max(Date(), tick.date))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(fresh ? degrees(row.wineTemperature) : "—").font(.title2.weight(.semibold)).monospacedDigit()
                    if fresh { TemperatureSourceIcon(source: "bluetooth") }
                    Spacer()
                    Text(row.targetLabel).font(.subheadline)
                }
                Text(row.title + " · 测温").font(.subheadline)
                if fresh { probeValues(row.sample.temperatures) }
            }.foregroundStyle(.primary).padding(.vertical, 5)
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
    @State private var entered = false
    @State private var confirmSwitch = false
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
                    let fresh = row?.isFresh(at: max(Date(), tick.date)) == true
                    VStack(spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text((fresh ? row?.wineTemperature : nil).map { String(format: "%.1f", $0) } ?? "—")
                                .font(.system(size: 78, weight: .semibold, design: .rounded)).monospacedDigit()
                            Text("°C").font(.title2).foregroundStyle(.secondary)
                        }
                        probeValues(fresh ? (row?.sample.temperatures ?? [nil,nil,nil]) : [nil,nil,nil])
                        HStack {
                            TemperatureSourceIcon(source: fresh ? "bluetooth" : nil)
                            Text(fresh ? "蓝牙" : "等待温度更新")
                            if fresh, let status = row?.sample.drinkText { Text(status) }
                        }.font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 24)
                        .background(.background, in: RoundedRectangle(cornerRadius: 22))
                }
                VStack(spacing: 0) {
                    Button { edit(.target) } label: {
                        HStack {
                            Label(client.knownTargetLabel(id), systemImage: "thermometer.medium")
                            Spacer(); Image(systemName: "chevron.right").font(.caption)
                        }.padding(16)
                    }.disabled(row == nil)
                    Divider().padding(.horizontal)
                    Toggle(isOn: Binding(get: { measuring && log.remindersEnabled(for: id) }, set: { enabled in
                        if enabled {
                            if measuring { log.requestReminders(for: id) }
                        } else { log.setReminders(false, for: id) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("到温提醒", systemImage: "bell")
                            Text(measuring ? "驭酒仪转为蓝灯常亮时提醒" : "开始测温后可接收到温提醒").font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(!measuring).padding(16)
                }.foregroundStyle(.primary).background(.background, in: RoundedRectangle(cornerRadius: 16))
                if !log.message.isEmpty { Text(log.message).font(.footnote).foregroundStyle(.secondary) }
                ProbeMeasurementChart(points: displayedPoints)
                NavigationLink { ProbeRecords(log: log, id: id, archived: archived, scope: archivedScope) } label: {
                    HStack {
                        Label("测温记录", systemImage: "clock.arrow.circlepath")
                        Spacer(); Image(systemName: "chevron.right").font(.caption)
                    }.padding(18).foregroundStyle(.primary).background(.background, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
                Button(measuring ? "结束测温" : "开始测温") {
                    if measuring { client.stopMeasuring() }
                    else if client.measuringID != nil { confirmSwitch = true }
                    else { client.startMeasuring(id) }
                }.disabled(!measuring && row?.isFresh(at: Date()) != true).buttonStyle(.bordered).frame(maxWidth: .infinity)
            }.padding(20)
        }.background(Color(uiColor: .systemGroupedBackground)).tint(.teal)
            .navigationTitle(client.knownTitle(id)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { edit(.name) } label: { Image(systemName: "pencil") }.disabled(row == nil).accessibilityLabel("修改设备名称")
                }
            }
            .onAppear {
                guard !entered else { return }
                entered = true
                let firstAddition = !client.knownProbeIDs.contains(id)
                if client.measuringID == nil { client.startMeasuring(id) }
                if firstAddition { edit(.target) }
            }
            .task(id: log.scope) { refreshArchive() }
            .onChange(of: log.deviceID) { _, _ in refreshArchive() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refreshArchive() } }
            .confirmationDialog("切换测温设备？", isPresented: $confirmSwitch, titleVisibility: .visible) {
                Button("切换到此设备") { client.startMeasuring(id) }
                Button("取消", role: .cancel) {}
            } message: { Text("另一台 1203 的测温和到温提醒将暂停。") }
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

private enum ProbeField { case target, name }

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
    var body: some View {
        NavigationStack {
            Form {
                if client.session == session {
                    if client.phase == .ready, let range = client.range {
                        if field == .target {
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
                            let request = DeviceAlias.normalized(draft ?? alias)
                            TextField("设备名称", text: binding(alias))
                            Button("保存名称") {
                                if let request { saving = true; client.saveAlias(request, in: session) }
                            }.disabled(request == nil || request == alias)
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
            }.navigationTitle(field == .target ? "目标温度" : "设备名称").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }.tint(.teal)
            .onChange(of: client.phase) { _, next in
                if saving && next == .ready && client.message == "设备已读回，设置已生效" { dismiss() }
            }
            .onChange(of: client.session) { _, next in if next != session { dismiss() } }
    }
    private func binding(_ initial: String) -> Binding<String> {
        Binding(get: { draft ?? initial }, set: { draft = $0 })
    }
}

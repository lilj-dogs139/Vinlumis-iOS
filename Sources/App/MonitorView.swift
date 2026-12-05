import SwiftUI
import Charts

struct MonitorView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hermes: HermesClient
    @ObservedObject var names = PersonalDeviceNames()
    @Environment(\.scenePhase) private var scenePhase
    @State private var durationPresented = false
    @State private var endPresented = false
    @State private var approvedEnd: DeviceDetailPolicy.ObservationIdentity?
    @State private var minutes = 30
    private var record: ClientWineRecord? { model.currentWineRecord }
    private var observing: Bool { model.observingWine }
    // Page navigation is immediate. Start/calibration remain gated by actual
    // confirmed hardware state, never by this presentation-only selection.
    private var showingDecant: Bool { model.presentationUseMode == .decant || (model.presentationUseMode == nil && observing) }
    private var refreshKey: String { "\(hermes.userID ?? ""):\(record?.recordID ?? ""):\(record?.revision ?? 0):\(showingDecant)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DeviceModeControls(model: model)
                temperatureHero
                if showingDecant { decantContent }
                else {
                    arrivalReminder
                    temperatureChart
                    NavigationLink { TemperatureRecordsView(model: model) } label: {
                        detailRow("测温记录", icon: "clock.arrow.circlepath")
                    }.buttonStyle(.plain).accessibilityIdentifier("temperature-records")
                }
            }.padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(names.displayName(for: model)).navigationBarTitleDisplayMode(.inline).tint(.teal)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            NavigationLink { settings } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("设备设置").accessibilityIdentifier("device-settings")
        } }
        .sheet(isPresented: $durationPresented) {
            NavigationStack {
                VStack(spacing: 24) {
                    Text(model.session.decantEnd.map { $0 > Date() } == true ? "在现有提醒后增加时长" : "从现在设置试饮提醒")
                        .font(.subheadline).foregroundStyle(.secondary)
                    DecantDurationPicker(minutes: $minutes)
                    Button("确定") { adjust(minutes); durationPresented = false }.buttonStyle(.borderedProminent)
                    Spacer()
                }.padding(24).navigationTitle("试饮提醒").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { durationPresented = false } } }
            }.presentationDetents([.medium, .large]).tint(.teal)
        }
        .confirmationDialog("结束本次醒酒？", isPresented: $endPresented, titleVisibility: .visible) {
            if let approvedEnd {
                Button("结束醒酒", role: .destructive) { model.endWineObservation(approved: approvedEnd) }
            }
        } message: { Text("保留酒款和记录，取消本次试饮提醒。") }
        .task(id: refreshKey) {
            guard showingDecant else { return }
            while !Task.isCancelled {
                if scenePhase == .active { await model.refreshHistory(client: hermes) }
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
        .refreshable { if showingDecant { await model.refreshHistory(client: hermes) } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.updateActivity(startIfNeeded: true)
                if showingDecant { Task { await model.refreshHistory(client: hermes) } }
            }
        }
    }

    private var temperatureHero: some View {
        TimelineView(.periodic(from: .now, by: scenePhase == .active ? 1 : 3_600)) { context in
            let row = model.activityRow
            let now = max(context.date, Date())
            let value = row.currentTemperature(at: now)
            VStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value.map { String(format: "%.1f", $0) } ?? "—")
                        .font(.system(size: showingDecant ? 60 : 78, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                    Text("°C").font(.title2).foregroundStyle(.secondary)
                }.accessibilityIdentifier("detail-temperature")
                HStack(spacing: 24) {
                    probe("P1", value: value == nil ? nil : model.values[0])
                    probe("P2", value: value == nil ? nil : model.values[1])
                }.font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TemperatureSourceIcon(source: value == nil ? nil : row.dataSource)
                    Text(value == nil ? "等待温度更新" : model.dataSourceLabel)
                    if value != nil, row.dataSource == "hermes", let at = row.confirmedAt {
                        Text(at, format: .dateTime.hour().minute())
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).padding(.vertical, 24)
                .background(.background, in: RoundedRectangle(cornerRadius: 22))
        }
    }
    private func probe(_ label: String, value: Double?) -> some View {
        Text(label + "  " + (value.map { String(format: "%.1f°", $0) } ?? "—")).monospacedDigit()
    }
    private var arrivalReminder: some View {
        NavigationLink { TemperatureReminderSettings(model: model) } label: {
            HStack(spacing: 12) {
                Image(systemName: "bell").foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 5) {
                    Text("到温提醒").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(model.session.temperatureRemindersEnabled ? "每次降到目标温度都提醒" : "未开启")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.1f°C", model.session.reminderTarget ?? model.decantTargetDraft))
                    .font(.headline).foregroundStyle(.primary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain).accessibilityIdentifier("arrival-reminder")
    }
    private var temperatureChart: some View {
        TimelineView(.periodic(from: .now, by: scenePhase == .active ? 15 : 3_600)) { _ in
            let now = Date()
            let points = model.chartPoints.filter { $0.date <= now && now.timeIntervalSince($0.date) <= 1800 }
            VStack(alignment: .leading, spacing: 16) {
                Text("近 30 分钟温度").font(.subheadline.weight(.semibold))
                if points.contains(where: { $0.average != nil }) {
                    Chart(points) { point in
                        if let value = point.average {
                            LineMark(x: .value("时间", point.date), y: .value("°C", value),
                                     series: .value("片段", point.segment.uuidString))
                                .foregroundStyle(.teal).interpolationMethod(.stepEnd)
                        }
                    }.chartXScale(domain: now.addingTimeInterval(-1800)...now)
                        .chartYAxisLabel("°C").frame(height: 140)
                } else {
                    Text("收到温度后显示曲线").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).frame(height: 100)
                }
            }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 16))
        }.accessibilityIdentifier("temperature-chart")
    }
    @ViewBuilder private var decantContent: some View {
        if observing, let record {
            VStack(alignment: .leading, spacing: 14) {
                NavigationLink {
                    WineLabelSection(model: model, client: hermes)
                } label: {
                    Text(record.wine.title.isEmpty ? "正在醒酒 · 添加酒款" : record.wine.title)
                        .font(.headline).lineLimit(2).foregroundStyle(.primary)
                }.buttonStyle(.plain)
                HStack(alignment: .firstTextBaseline) {
                    Text("已用时间").font(.subheadline).foregroundStyle(.secondary); Spacer()
                    Text(record.onset, style: .timer).font(.title2.weight(.medium)).monospacedDigit()
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("试饮提醒").font(.subheadline.weight(.medium))
                        if let end = model.session.decantEnd {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(end > Date() ? "\(end.formatted(date: .omitted, time: .shortened)) 提醒" : "已到提醒时间")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else { Text("未设置").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Button(model.session.decantEnd == nil ? "设置" : "延长") { minutes = 30; durationPresented = true }
                        .font(.subheadline)
                }
                if model.session.decantEnd != nil {
                    Button("取消试饮提醒", action: model.stopDecant).font(.caption).foregroundStyle(.secondary)
                }
                if ["通知未获允许", "醒酒通知未安排成功"].contains(where: model.message.hasPrefix) {
                    Text(model.message).font(.caption).foregroundStyle(.orange)
                }
            }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 18))
            WebObservationTrendView(client: hermes, deviceID: model.cloudHardwareID, endedAt: nil)
                .padding(16).background(.background, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityIdentifier("decant-gas-trend")
        } else {
            VStack(alignment: .leading, spacing: 20) {
                NavigationLink {
                    WineLabelSection(model: model, client: hermes)
                } label: {
                    detailRow(record?.endedAt == nil && record?.wine.title.isEmpty == false ? record!.wine.title : "添加酒款（可选）", icon: "wineglass")
                }.buttonStyle(.plain)
                Button("开始醒酒", action: model.startWineObservation)
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    .buttonStyle(.borderedProminent).disabled(!model.canStartWineObservation)
                    .accessibilityIdentifier("start-decant")
                if !model.canStartWineObservation {
                    Text("设备确认醒酒模式后即可开始").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 18))
        }
        NavigationLink { ObservationRecordsView(model: model, hermes: hermes) } label: {
            detailRow("醒酒记录", icon: "clock.arrow.circlepath")
        }.buttonStyle(.plain).accessibilityIdentifier("decant-records")
        if observing {
            Button("结束本次醒酒", role: .destructive) {
                approvedEnd = model.observationIdentity; endPresented = true
            }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("end-decant")
        }
    }
    private func detailRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.teal)
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 8)
    }
    private var settings: some View {
        SettingsView(model: model, bluetooth: model.bluetooth, deviceName: names.displayName(for: model), hardwareTail: model.hardwareTail,
                     sourceLabel: model.dataSourceLabel, lastSampleAt: model.confirmedAt,
                     client: hermes, deviceID: model.cloudHardwareID, personalNames: names,
                     localDeviceID: model.id, expectedUseMode: { model.useMode },
                     requestTemperatureMode: { model.setUseMode(.temperature) })
    }
    private func adjust(_ value: Int) {
        guard observing else { return }
        if model.session.decantEnd == nil { model.beginDecant(minutes: value) }
        else { model.extendDecant(minutes: value) }
    }
}

struct TemperatureReminderSettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section("到温提醒") {
                Stepper(value: $model.decantTargetDraft, in: 9...16, step: 0.1) {
                    Text("目标温度  \(model.decantTargetDraft, specifier: "%.1f")°C")
                }
                Button(model.session.temperatureRemindersEnabled ? "保存目标温度" : "开启提醒", action: model.saveTemperatureReminder)
                if model.session.temperatureRemindersEnabled { Button("关闭提醒", action: model.disableTemperatureReminder) }
            }
            Section {
                Text("每次从较高温度降到目标温度都会提醒。保持在目标以下不重复提醒，回升后自动准备下一次。优先提醒手表，手表不可用时提醒手机。")
                    .font(.footnote).foregroundStyle(.secondary)
                if !model.reminderStatus.isEmpty { Text(model.reminderStatus).font(.footnote) }
            }
        }.navigationTitle("到温提醒").navigationBarTitleDisplayMode(.inline)
    }
}

private struct TemperatureRecordsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List {
            if model.chartPoints.isEmpty { Text("暂无测温记录").foregroundStyle(.secondary) }
            ForEach(model.chartPoints.reversed()) { point in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(point.date, format: .dateTime.month().day().hour().minute().second())
                        Text("P1 " + formatted(point.p1) + "   P2 " + formatted(point.p2))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(); Text(formatted(point.average)).font(.headline).monospacedDigit()
                }
            }
        }.navigationTitle("测温记录")
    }
    private func formatted(_ value: Double?) -> String { value.map { String(format: "%.1f°C", $0) } ?? "—" }
}

private struct ObservationRecordsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hermes: HermesClient
    var body: some View {
        List {
            if !model.visibleWineRecords.contains(where: { $0.confirmedAt != nil }) {
                Text("暂无醒酒记录").foregroundStyle(.secondary)
            }
            ForEach(model.visibleWineRecords.filter { $0.confirmedAt != nil }.reversed(), id: \.recordID) { record in
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Text(record.wine.title.isEmpty ? "未填写酒款" : record.wine.title).font(.headline)
                            Text(record.onset, format: .dateTime.year().month().day().hour().minute()).font(.subheadline)
                            ObservationChartView(history: model.history(for: record), onset: record.onset,
                                                 endedAt: record.endedAt, message: model.historyStatus)
                            ForEach(model.observationEvents.filter { $0.observationID == record.recordID }) { event in
                                HStack {
                                    Text(event.title); Spacer()
                                    Text(event.at, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
                                }.font(.caption)
                            }
                            if record.recordID == model.currentWineRecord?.recordID, !model.wineSyncStatus.isEmpty {
                                Text(model.wineSyncStatus).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding()
                    }.navigationTitle("醒酒记录").task { await model.refreshHistory(client: hermes, record: record) }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.wine.title.isEmpty ? "未填写酒款" : record.wine.title).lineLimit(2)
                        HStack {
                            Text(record.onset, format: .dateTime.month().day().hour().minute())
                            Text(record.endedAt == nil ? "进行中" : "已结束")
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.navigationTitle("醒酒记录")
    }
}

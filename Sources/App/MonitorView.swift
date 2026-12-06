import SwiftUI
import Charts

struct DetailTemperatureReading: View {
    let value: Double?
    var lamp: ProbeLamp? = nil
    @ScaledMetric(relativeTo: .largeTitle) private var readingSize = 62.0
    @ScaledMetric(relativeTo: .title3) private var unitSize = 23.0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(value.map { String(format: "%.1f", $0) } ?? "—")
                .font(.system(size: readingSize, weight: .semibold)).monospacedDigit()
            Text("°C").font(.system(size: unitSize, weight: .medium))
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .temperatureInk(lamp)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("detail-temperature")
    }
}

struct MonitorView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hermes: HermesClient
    @ObservedObject var names = PersonalDeviceNames()
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                temperatureHero
                arrivalReminder
                temperatureChart
                NavigationLink { TemperatureRecordsView(model: model) } label: {
                    detailRow("测温记录", icon: "clock.arrow.circlepath")
                }.buttonStyle(.plain).accessibilityIdentifier("temperature-records")
            }.padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(names.displayName(for: model)).navigationBarTitleDisplayMode(.inline).tint(.teal)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            NavigationLink { settings } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("设备设置").accessibilityIdentifier("device-settings")
        } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.updateActivity(startIfNeeded: true) }
        }
    }

    private var temperatureHero: some View {
        TimelineView(.periodic(from: .now, by: scenePhase == .active ? 1 : 3_600)) { context in
            let row = model.activityRow
            let now = max(context.date, Date())
            let value = row.currentTemperature(at: now)
            VStack(spacing: 12) {
                DetailTemperatureReading(value: value)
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


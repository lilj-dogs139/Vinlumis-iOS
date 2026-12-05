import SwiftUI
import Charts

struct ObservationChartView: View {
    var history: ObservationHistory?
    var onset: Date?
    var endedAt: Date?
    var message = ""
    @State private var recent = false
    @State private var raw = false
    @State private var selected: Date?
    private var upper: Date { endedAt ?? Date() }
    private var lower: Date {
        let start = onset ?? history?.onset ?? upper.addingTimeInterval(-7200)
        return recent ? max(start, upper.addingTimeInterval(-7200)) : start
    }
    private var domain: ClosedRange<Date> { lower...max(upper, lower.addingTimeInterval(60)) }
    private var points: [ObservationHistory.Point] { (history?.smoothed ?? []).filter { $0.at >= lower && $0.at <= upper } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("醒酒趋势").font(.headline)
                Spacer()
                Text(history?.trendLabel(at: Date()) ?? "记录中").font(.caption).foregroundStyle(.teal)
            }
            if let last = history?.lastSampleAt {
                HStack {
                    Text("最后采样").font(.caption2).foregroundStyle(.secondary)
                    Text(last, format: .dateTime.month().day().hour().minute())
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Picker("曲线时间范围", selection: $recent) {
                Text("本次").tag(false); Text("近 2 小时").tag(true)
            }.pickerStyle(.segmented)
            if points.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "waveform.path").font(.largeTitle).foregroundStyle(.teal.opacity(0.5))
                    Text("这个时段尚无可计算的趋势").font(.subheadline)
                    Text("已收到的片段会保留，有新数据时自动更新").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).frame(height: 170)
            } else {
                Chart {
                    ForEach(Array((history?.gaps ?? []).enumerated()), id: \.offset) { _, gap in
                        if gap.end > lower && gap.start < upper {
                            RectangleMark(xStart: .value("开始", max(gap.start, lower)), xEnd: .value("结束", min(gap.end, upper)))
                                .foregroundStyle(.gray.opacity(0.1))
                        }
                    }
                    ForEach(points) { p in
                        LineMark(x: .value("采样时间", p.at), y: .value("相对响应", p.value), series: .value("趋势片段", "trend-"+p.segment))
                            .foregroundStyle(.teal).lineStyle(StrokeStyle(lineWidth: 2.5))
                        PointMark(x: .value("采样时间", p.at), y: .value("相对响应", p.value))
                            .foregroundStyle(.teal).symbolSize(12)
                    }
                    if raw {
                        ForEach((history?.validPoints ?? []).filter { $0.at >= lower && $0.at <= upper }) { p in
                            LineMark(x: .value("采样时间", p.at), y: .value("采样汇总", p.value), series: .value("采样片段", "raw-"+p.segment))
                                .foregroundStyle(.gray.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3,3]))
                        }
                    }
                    if let selected {
                        RuleMark(x: .value("查看时间", selected)).foregroundStyle(.secondary.opacity(0.5))
                    }
                }.frame(height: 190).chartXScale(domain: domain)
                    .chartXSelection(value: $selected)
                    .chartGesture { proxy in
                        SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
                            .simultaneously(with: DragGesture().onChanged { proxy.selectXValue(at: $0.location.x) })
                    }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(); AxisTick()
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                VStack(spacing: 2) {
                                    Text(date, format: .dateTime.month(.twoDigits).day(.twoDigits))
                                    Text(date, format: .dateTime.hour().minute())
                                }.font(.caption2).fixedSize()
                            }
                        }
                    } }
                    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
                    .chartYAxisLabel("相对气体响应")
                if let selected {
                    HStack {
                        Text(selected, format: .dateTime.month().day().hour().minute())
                        Spacer()
                        if let point = history?.point(at: selected) { Text("响应 \(point.value, specifier: "%.1f")") }
                        else { Text("该时段缺测").foregroundStyle(.secondary) }
                    }.font(.caption).monospacedDigit().accessibilityElement(children: .combine)
                }
            }
            Toggle("叠加采样汇总", isOn: $raw).font(.caption).tint(.teal)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            if let history, let first = history.coverageStart, let last = history.coverageEnd {
                Text("已收到 \(first.formatted(date: .abbreviated, time: .shortened)) — \(last.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
                if history.truncated || first.timeIntervalSince(history.onset) > 600 {
                    Text("目前仅覆盖部分时段").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text("曲线依据气体响应汇总；平滑仅在同一片段内进行，不代表香气浓度或最佳试饮时点。")
                .font(.caption2).foregroundStyle(.secondary)
        }.onChange(of: recent) { _, _ in selected = nil }
            .onChange(of: history?.observationID) { _, _ in selected = nil; recent = false }
    }
}

struct DecantSummaryView: View {
    var onset: Date?
    var endedAt: Date?
    var reminderEnd: Date?
    var now: Date
    var observing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(endedAt != nil ? "本次醒酒已结束" : observing ? "醒酒中" : "等待开始醒酒",
                  systemImage: endedAt != nil ? "checkmark.circle" : "circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.teal)
            if let reminderEnd, endedAt == nil {
                if reminderEnd > now {
                    Text("距试饮提醒").font(.caption).foregroundStyle(.secondary)
                    Text(reminderEnd, style: .timer).font(.system(size: 48, weight: .medium, design: .rounded))
                        .monospacedDigit().minimumScaleFactor(0.55).lineLimit(1)
                } else {
                    Text("试饮提醒已到").font(.title2.weight(.semibold))
                    Text("可以试饮，也可以继续延时").font(.caption).foregroundStyle(.secondary)
                }
            } else if observing { Text("持续观察中").font(.title2.weight(.medium)) }
            if let onset {
                HStack(spacing: 6) {
                    Text(endedAt == nil ? "已醒" : "共观察")
                    Text(duration(max(0, (endedAt ?? now).timeIntervalSince(onset))))
                    Text("· \(onset.formatted(date: .omitted, time: .shortened)) 开始")
                }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes/60) 小时 \(minutes%60) 分钟" : "\(minutes) 分钟"
    }
}

import SwiftUI

/// A subtle indication of the source of this reading, not connection status.
struct TemperatureSourceIcon: View {
    let source: String?
    var size: CGFloat = 11
    var body: some View {
        Group {
            if source == "bluetooth" {
                BluetoothSourceGlyph().stroke(style: StrokeStyle(lineWidth: max(1, size / 9), lineCap: .round, lineJoin: .round))
                    .frame(width: size * 0.65, height: size)
                    .accessibilityLabel("数据来源：蓝牙")
            } else if source == "hermes" {
                Image(systemName: "cloud").font(.system(size: size, weight: .medium))
                    .accessibilityLabel("数据来源：云端")
            }
        }.foregroundStyle(.secondary).fixedSize()
    }
}

private struct BluetoothSourceGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        path.move(to: point(0.5, 0.02)); path.addLine(to: point(0.5, 0.98))
        path.move(to: point(0.1, 0.26)); path.addLine(to: point(0.9, 0.74)); path.addLine(to: point(0.5, 0.98))
        path.move(to: point(0.1, 0.74)); path.addLine(to: point(0.9, 0.26)); path.addLine(to: point(0.5, 0.02))
        return path
    }
}

/// Shared device content: temperature keeps its own space in every purpose.
struct SensorStatusView: View {
    let row: FleetActivityDevice
    var now = Date()
    var compact = false
    var dense = false
    var displayCode: String? = nil

    private var observing: Bool { row.activity?.hasConfirmedObservation(at: now) == true }
    private var temperature: Double? { row.currentTemperature(at: now) }
    @ViewBuilder private var progress: some View {
        if let end = row.decantEnd {
            if end > now {
                HStack(spacing: 3) {
                    Text("距试饮")
                    Text(timerInterval: now...end, countsDown: true).monospacedDigit()
                }
            } else { Text("试饮提醒已到点") }
        } else if observing, let start = row.activity?.decantAt {
            HStack(spacing: 3) {
                Text("已观察")
                Text(start, style: .timer).monospacedDigit()
            }
        }
    }
    @ViewBuilder private var temperatureReading: some View {
        if let temperature {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text("\(temperature, specifier: "%.1f")°C").monospacedDigit().layoutPriority(1)
                    TemperatureSourceIcon(source: row.dataSource, size: dense ? 10 : compact ? 11 : 12)
                }
            }
        } else if let sample = row.displayedTemperature(at: now), let at = row.confirmedAt {
            VStack(alignment: .leading, spacing: 2) {
                Text("上次 \(sample, specifier: "%.1f")°C").font(.headline)
                Text(at, style: .time).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    private var identityAndMode: some View {
        HStack(spacing: 4) {
            Text(displayCode ?? row.code).fontWeight(.semibold)
            Text("· \(row.useMode(at: now).label)").foregroundStyle(.secondary)
            if !dense, temperature != nil, row.dataSource == "hermes", let sampled = row.confirmedAt {
                Text("远程 · \(sampled.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }.lineLimit(1).minimumScaleFactor(0.8)
    }
    var body: some View {
        if dense {
            HStack(alignment: .center, spacing: 8) {
                temperatureReading.font(.system(size: 22, weight: .semibold, design: .rounded))
                    .frame(minWidth: 100, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                identityAndMode.font(.system(size: 11))
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                HStack(alignment: .center) {
                    temperatureReading
                        .font(.system(size: compact ? 30 : 40, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !compact { VinlumisActivityLogo(size: 24) }
                }
                identityAndMode.font(.system(size: compact ? 12 : 14))
                progress.font(.system(size: compact ? 11 : 13, weight: .medium))
                    .foregroundStyle(.secondary).lineLimit(1)
                if temperature != nil, let target = row.displayedTarget(at: now) {
                    Text("\(row.isProduct1203 ? "目标" : "提醒目标") \(target, specifier: "%.1f")°C")
                        .font(.system(size: compact ? 10 : 12)).foregroundStyle(.secondary)
                }
                GasTrendView(trend: row.gas, now: now, compact: true, observing: observing, silentWhenMissing: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct FleetLockScreenView: View {
    let devices: [FleetActivityDevice]
    var now = Date()
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if devices.count > 1 {
                HStack {
                    Text("驭酒仪 · \(devices.count) 台").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    VinlumisActivityLogo(size: 16)
                }
            }
            if devices.count == 2 {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(devices) { row in
                        SensorStatusView(row: row, now: now, compact: true)
                    }
                }
            } else {
                ForEach(devices) { row in
                    SensorStatusView(row: row, now: now, dense: devices.count > 2)
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, devices.count > 2 ? 6 : 8).foregroundStyle(.white)
    }
}

/// Compact/minimal islands never trade a current reading for mode or countdown.
/// Explicit sample deadlines also clear a reading without waiting for a packet.
struct IslandTemperatureView: View {
    let devices: [FleetActivityDevice]
    var position = 0
    var minimal = false
    var now = Date()
    var body: some View {
        let deadlines = FleetActivityDevice.refreshDates(devices, at: now)
        TimelineView(.explicit(([now] + deadlines.filter { $0 > now }).sorted())) { context in
            let instant = max(now, context.date)
            let rows = FleetActivityDevice.temperatureRows(devices, at: instant)
            if rows.indices.contains(position), let value = rows[position].displayedTemperature(at: instant) {
                let row = rows[position]
                let stale = row.currentTemperature(at: instant) == nil
                HStack(spacing: 2) {
                    if !minimal, rows.count > 1 { Text(row.code).font(.system(size: 8)) }
                    if stale { Image(systemName: "clock").font(.system(size: minimal ? 7 : 8)).accessibilityLabel("上次") }
                    if minimal { Text("\(value, specifier: "%.0f")°").monospacedDigit().layoutPriority(1) }
                    else { Text("\(value, specifier: "%.1f")°").monospacedDigit().layoutPriority(1) }
                    if !stale { TemperatureSourceIcon(source: row.dataSource, size: minimal ? 7 : 8) }
                }.font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }
}

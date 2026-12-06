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

private struct TemperatureInk: ViewModifier {
    let lamp: ProbeLamp?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let active = lamp.flatMap { $0.code == 203 ? nil : $0 }
        let isGold = active.map { (85...115).contains($0.code) || $0.code == 207 || $0.code == 209 } ?? false
        let ink = active.map { lamp -> Color in
            if isGold {
                return Color(red: 1, green: 212 / 255, blue: 69 / 255)
            }
            let value = lamp.rgb
            if value.blue == 1 && value.red == 0 {
                return scheme == .light ? Color.blue : Color(red: 0.30, green: 0.65, blue: 1)
            }
            return Color(red: value.red, green: value.green, blue: value.blue)
        }
        content.foregroundStyle(ink ?? .primary)
            .background {
                if scheme == .light, active?.code == 208 {
                    RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.18))
                }
            }
            .accessibilityValue(Text(lamp?.label ?? ""))
    }
}

extension View {
    func temperatureInk(_ lamp: ProbeLamp?) -> some View { modifier(TemperatureInk(lamp: lamp)) }
}

struct TargetTemperatureMark: View {
    let value: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.right.to.line").imageScale(.small)
            Text(verbatim: value).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("目标温度")
        .accessibilityValue(Text(verbatim: value))
    }
}

struct SensorStatusView: View {
    let row: FleetActivityDevice
    var now = Date()
    var compact = false
    var dense = false
    var displayCode: String? = nil
    var inlineTarget = false
    private var temperature: Double? { row.currentTemperature(at: now) }
    @ViewBuilder private var targetMark: some View {
        if temperature != nil, let target = row.displayedTarget(at: now) {
            TargetTemperatureMark(value: target.formatted(.number.precision(.fractionLength(0...3))) + "°C")
                .font(.system(size: compact || dense ? 10 : 12)).foregroundStyle(.secondary)
                .fixedSize()
        }
    }
    @ViewBuilder private var temperatureReading: some View {
        if let temperature {
            HStack(spacing: 3) {
                Text("\(temperature, specifier: "%.1f")°C").monospacedDigit()
                    .temperatureInk(row.currentLamp(at: now)).layoutPriority(1)
                if inlineTarget { targetMark }
                TemperatureSourceIcon(source: row.dataSource, size: dense ? 10 : compact ? 11 : 12)
            }
        }
    }
    private var identity: some View {
        Text(displayCode ?? row.code).fontWeight(.semibold).lineLimit(1)
    }
    var body: some View {
        if dense {
            HStack(alignment: .center, spacing: 8) {
                temperatureReading.font(.system(size: 22, weight: .semibold, design: .rounded))
                    .frame(minWidth: 100, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                identity.font(.system(size: 11))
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
                identity.font(.system(size: compact ? 12 : 14))
                if !inlineTarget { targetMark }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct VinlumisActivityLogo: View {
    var size: CGFloat = 40
    var body: some View {
        Image("VinlumisLogo", bundle: .main).renderingMode(.original)
            .resizable().scaledToFit().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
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
                        SensorStatusView(row: row, now: now, compact: true, inlineTarget: true)
                    }
                }
            } else {
                ForEach(devices) { row in
                    SensorStatusView(row: row, now: now, dense: devices.count > 2, inlineTarget: true)
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, devices.count > 2 ? 6 : 8).foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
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
            if rows.indices.contains(position), let value = rows[position].currentTemperature(at: instant) {
                let row = rows[position]
                VStack(spacing: 0) {
                    Text(row.code).font(.system(size: 8, weight: .medium))
                        .frame(maxWidth: minimal ? 32 : 64)
                    HStack(spacing: 2) {
                        Group {
                            if minimal { Text("\(value, specifier: "%.0f")°") }
                            else { Text("\(value, specifier: "%.1f")°") }
                        }.monospacedDigit().temperatureInk(row.currentLamp(at: instant)).layoutPriority(1)
                        if !minimal { TemperatureSourceIcon(source: row.dataSource, size: 8) }
                    }.font(.system(size: 14, weight: .semibold, design: .rounded))
                }.lineLimit(1).minimumScaleFactor(0.75)
                    .environment(\.colorScheme, .dark)
            }
        }
    }
}

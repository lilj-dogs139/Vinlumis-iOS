import SwiftUI

struct DecantCountdown: View {
    let device: DecantActivityDevice
    var now = Date()
    var body: some View {
        if device.isFinished(at: now) {
            Text("建议试饮").foregroundStyle(.mint)
        } else {
            Text(timerInterval: now...device.end, countsDown: true)
                .monospacedDigit()
                // Keep the timer's native spoken value. Replacing its label causes
                // SwiftUI accessibility-text archiving to abort on the test phone.
        }
    }
}

struct DecantTemperature: View {
    let device: DecantActivityDevice
    var now = Date()
    var body: some View {
        if let value = device.currentTemperature(at: now) {
            Text("\(value, specifier: "%.1f")°C \(device.arrow)").monospacedDigit()
        }
    }
}

struct DecantTemperatureContext: View {
    let device: DecantActivityDevice
    var now = Date()
    var body: some View {
        HStack(spacing: 4) {
            DecantTemperature(device: device, now: now)
            if device.currentTemperature(at: now) != nil, let target = device.decantTarget {
                Text("· 目标 \(target, specifier: "%.1f")°").monospacedDigit()
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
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

struct DecantLockScreenView: View {
    let devices: [DecantActivityDevice]
    var now = Date()
    var body: some View {
        let rows = DecantActivityDevice.ordered(devices)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: rows.count == 1 ? 0 : 4) {
                if let device = rows.first, rows.count == 1 {
                    HStack {
                        Text("\(device.name) · 醒酒")
                        Spacer()
                        DecantTemperatureContext(device: device, now: now)
                    }.font(.caption2).lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        DecantCountdown(device: device, now: now)
                            .font(.system(size: 34, weight: .medium, design: .rounded))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                        GasTrendView(trend: device.gas, now: now, observing: true, silentWhenMissing: true)
                            .fixedSize(horizontal: true, vertical: false)
                    }.lineLimit(1).minimumScaleFactor(0.6)
                    if !device.isFinished(at: now) {
                        Text("剩余时间").font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    Text("醒酒 · \(rows.count) 台").font(.caption2).foregroundStyle(.secondary)
                    ForEach(rows) { device in
                        HStack(spacing: 8) {
                            Text(device.code).font(.caption.weight(.semibold))
                                .frame(width: 25, alignment: .leading)
                            VStack(alignment: .leading, spacing: 0) {
                                DecantCountdown(device: device, now: now)
                                    .font(.system(size: 22, weight: .medium, design: .rounded))
                                DecantTemperatureContext(device: device, now: now)
                                    .font(.system(size: 9))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            GasTrendView(trend: device.gas, now: now, compact: true, observing: true, silentWhenMissing: true)
                        }.lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            VinlumisActivityLogo().fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .foregroundStyle(.white)
    }
}

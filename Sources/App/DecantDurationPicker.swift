import SwiftUI

struct DecantExtensionButtons: View {
    var expired: Bool
    var extend: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(expired ? "继续醒酒" : "延长醒酒").font(.subheadline.weight(.medium))
            HStack(spacing: 10) {
                ForEach([30, 60], id: \.self) { minutes in
                    Button { extend(minutes) } label: {
                        Text(minutes == 30 ? "+30 分钟" : "+1 小时")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(expired ? "从现在继续计时" : "延长醒酒")\(minutes)分钟")
                }
            }
        }
    }
}

struct DecantDurationPicker: View {
    @Binding var minutes: Int

    private var durationText: String {
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(remainder) 分钟" }
        if remainder == 0 { return "\(hours) 小时" }
        return "\(hours) 小时 \(remainder) 分钟"
    }

    var body: some View {
        VStack(spacing: 12) {
            Stepper(durationText, onIncrement: {
                if minutes <= Int.max - 30 { minutes += 30 }
            }, onDecrement: {
                minutes = max(30, minutes - 30)
            })
            .accessibilityLabel("醒酒时长")
            .accessibilityValue(durationText)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 8)], spacing: 8) {
                ForEach(2...6, id: \.self) { hours in
                    let selected = minutes == hours * 60
                    Button {
                        minutes = hours * 60
                    } label: {
                        Text("\(hours)小时")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? Color.white : Color.accentColor)
                            .background(selected ? Color.accentColor : Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(hours) 小时")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

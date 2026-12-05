import SwiftUI

struct DeviceModeControls: View {
    @ObservedObject var model: AppModel
    var includesEnvironment = false
    @State private var pendingMode: DeviceUseMode?
    @State private var approvedObservation: DeviceDetailPolicy.ObservationIdentity?
    @State private var confirmEnd = false
    private var modes: [DeviceUseMode] {
        includesEnvironment ? [.temperature, .decant, .environment] : [.temperature, .decant]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(modes) { mode in
                    let selected = model.presentationUseMode == mode
                    Button { select(mode) } label: {
                        Text(mode.label).font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? Color.teal : Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain).accessibilityIdentifier("use-mode-" + mode.rawValue)
                        .accessibilityLabel(mode.label + "模式")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .disabled(model.bluetooth.modeBusy || !model.bluetooth.modeSupported ||
                                  model.bluetooth.calibrationSessionActive || model.bluetooth.calibrationBusy)
                }
            }
            if model.bluetooth.modeBusy {
                HStack(spacing: 8) { ProgressView(); Text("设备切换中…") }
                    .font(.caption).foregroundStyle(.secondary)
            } else if !model.detailModeError.isEmpty {
                HStack {
                    Text(model.detailModeError); Spacer(minLength: 8)
                    if let retry = model.retryDetailMode {
                        Button("重试") { select(retry) }.disabled(!model.bluetooth.modeSupported)
                    }
                }.font(.caption).foregroundStyle(.orange)
            } else if model.appliedUseMode == nil {
                Text(model.bluetooth.ready ? "正在确认设备模式" : "连接设备后可切换模式")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let state = model.bluetooth.modeState, state.isTransitionPending {
                HStack {
                    Text("设备尚未确认切换"); Spacer()
                    Button("重试") { select(state.desired) }
                }.font(.caption).foregroundStyle(.orange)
            } else if model.appliedUseMode == .environment && !includesEnvironment {
                Text("当前为环境对比，可选择测温或醒酒").font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("结束本次醒酒并切换模式？", isPresented: $confirmEnd, titleVisibility: .visible) {
            if let mode = pendingMode, let approved = approvedObservation {
                Button("结束并切换为" + mode.label, role: .destructive) {
                    model.endWineObservation(approved: approved, thenSwitchTo: mode)
                    pendingMode = nil; approvedObservation = nil
                }
            }
            Button("继续醒酒", role: .cancel) { pendingMode = nil; approvedObservation = nil }
        } message: { Text("本次醒酒记录会保留，试饮提醒将取消。") }
    }
    private func select(_ mode: DeviceUseMode) {
        if DeviceDetailPolicy.requiresObservationEnd(target: mode, observing: model.observingWine) {
            pendingMode = mode; approvedObservation = model.observationIdentity; confirmEnd = true
        } else { model.setUseMode(mode) }
    }
}

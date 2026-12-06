import SwiftUI
import WidgetKit
import ActivityKit

@main struct VinlumisWidgets: WidgetBundle { var body: some Widget { WineLiveActivity() } }

struct WineLiveActivity: Widget {
    private func devices(_ context: ActivityViewContext<WineActivity>) -> [FleetActivityDevice] {
        TemperatureActivityRecoveryPolicy.rows(for: context.attributes.sessionID, isCurrent: LocalTemperatureCache.isCurrentFleet) {
            currentDevices(context)
        }
    }
    private func currentDevices(_ context: ActivityViewContext<WineActivity>) -> [FleetActivityDevice] {
        LocalTemperatureCache.merge(context.state.fleetDevices ?? [], at: Date())
    }
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WineActivity.self) { context in
            ActivityRenderProbe(context: context, rows: devices(context), surface: "lock_screen")
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let rows = devices(context)
            ActivityDiagnosticLog.shared.record("island_configuration", ["id": context.activityID,
                "revision": context.state.diagnosticRevision ?? "legacy", "rows": rows.count, "isStale": context.isStale],
                throttleKey: "island:" + context.activityID, interval: 5)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { ActivityRenderProbe(context: context, rows: rows, surface: "island_expanded") }
            } compactLeading: {
                IslandTemperatureView(devices: rows)
            } compactTrailing: {
                IslandTemperatureView(devices: rows, position: 1)
            } minimal: {
                IslandTemperatureView(devices: rows, minimal: true)
            }
            .keylineTint(.blue)
        }
    }
}

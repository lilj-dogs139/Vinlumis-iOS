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
        if let rows = context.state.fleetDevices { return LocalTemperatureCache.merge(rows, at: Date()) }
        // Existing activities remain decodable while the app migrates them into one card.
        if let decants = context.state.decantDevices {
            return decants.map { row in
                FleetActivityDevice(id: row.id, name: row.name, code: row.code, temperature: row.temperature,
                    arrow: row.arrow, confirmedAt: row.confirmedAt, fresh: row.fresh,
                    monitoring: false, target: context.state.target, decantTarget: row.decantTarget,
                    decantEnd: row.end, finished: row.finished)
            }
        }
        return [FleetActivityDevice(id: context.attributes.sessionID,
            name: context.state.deviceName ?? context.attributes.deviceName ?? "驭酒仪",
            code: context.state.deviceCode ?? "酒", temperature: context.state.temperature,
            arrow: context.state.arrow, confirmedAt: context.state.confirmedAt, fresh: context.state.fresh,
            monitoring: true, target: context.state.target, decantEnd: context.state.decantEnd,
            finished: context.state.decantEnd.map { $0 <= Date() } ?? false)]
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

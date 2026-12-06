import ActivityKit
import SwiftUI
import WidgetKit

/// Entry into a SwiftUI render evaluation is not a successful archive or visible frame.
struct ActivityRenderProbe: View {
    let context: ActivityViewContext<WineActivity>
    let rows: [FleetActivityDevice]
    let surface: String
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        let now = Date()
        let revision = context.state.diagnosticRevision ?? "legacy"
        let fields: [String: Any] = ["id": context.activityID, "revision": revision, "surface": surface,
            "isStale": context.isStale, "dimmed": dimmed, "redaction": redaction.rawValue,
            "submittedAt": context.state.diagnosticSubmittedAt.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
            "rows": FleetActivityDevice.visibleRows(rows, at: now).map { row -> [String: Any] in
                ["code": row.code, "valid": row.currentTemperature(at: now) != nil,
                 "hasCountdown": row.decantEnd != nil, "mode": row.mode.rawValue]
            }]
        let _ = ActivityDiagnosticLog.shared.record("render_evaluation", fields,
            throttleKey: "\(context.activityID):\(surface):\(dimmed):\(redaction.rawValue):\(context.isStale)", interval: 5)
        let deadlines = FleetActivityDevice.refreshDates(rows, at: now)
        TimelineView(.explicit(([now] + deadlines.filter { $0 > now }).sorted())) { timeline in
            let instant = max(now, timeline.date)
            let online = FleetActivityDevice.visibleRows(rows, at: instant)
            if !online.isEmpty { FleetLockScreenView(devices: online, now: instant) }
        }
    }
}

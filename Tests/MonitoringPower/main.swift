import Foundation

typealias Policy = MonitoringPowerPolicy
let epoch = Date(timeIntervalSince1970: 1_790_580_000)
var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
    checks += 1
}
func input(_ age: TimeInterval = 0) -> Policy.Input {
    Policy.Input(knownDevice: true, subscriptionHealthy: true,
                 discoveryPurpose: .none, discoveryStartedAt: nil,
                 scene: .foreground, remoteViewing: false,
                 lastNonCriticalCloudQuery: epoch, now: epoch.addingTimeInterval(age))
}

var state = input()
check(!Policy.evaluate(state).shouldScan, "A healthy saved device needs no discovery")
state.discoveryPurpose = .recoverKnownDevice
state.discoveryStartedAt = epoch
check(!Policy.evaluate(state).shouldScan, "Healthy subscription stops a recovery window immediately")
state.subscriptionHealthy = false
check(Policy.evaluate(state).shouldScan, "An explicit recovery event opens a window")
check(Policy.evaluate(state).scanDeadline == epoch.addingTimeInterval(25), "Window is bounded")
state.now = epoch.addingTimeInterval(24.99)
check(Policy.evaluate(state).shouldScan, "Window remains open before the deadline")
check(Policy.evaluate(state).scanDeadline == epoch.addingTimeInterval(25), "Evaluation never extends scan deadline")
state.now = epoch.addingTimeInterval(25)
check(!Policy.evaluate(state).shouldScan, "Stop at the deadline, not on a later polling interval")
state.now = epoch.addingTimeInterval(3600)
check(Policy.evaluate(state).scanDeadline == nil, "No automatic scan restart after timeout")
state.discoveryStartedAt = nil
check(!Policy.evaluate(state).shouldScan, "No event marker means no new scan")
state.discoveryStartedAt = state.now.addingTimeInterval(1)
check(!Policy.evaluate(state).shouldScan, "A future event cannot create an unbounded window")
state = input()
state.discoveryPurpose = .recoverKnownDevice
state.discoveryStartedAt = epoch
state.subscriptionHealthy = false
state.knownDevice = false
check(!Policy.evaluate(state).shouldScan, "Unknown devices need explicit discovery, not saved-device recovery")
state = input()
state.discoveryPurpose = .addDevice
state.discoveryStartedAt = epoch
check(Policy.evaluate(state).shouldScan, "Adding a second device is possible while first is healthy")
state.scene = .background
check(!Policy.evaluate(state).shouldScan, "Leaving add-device UI ends its discovery")
state.discoveryPurpose = .nearbyDevices
check(!Policy.evaluate(state).shouldScan, "Nearby UI cannot leave background scanning active")
state.discoveryPurpose = .recoverKnownDevice
state.subscriptionHealthy = false
check(Policy.evaluate(state).shouldScan, "Known-connection recovery remains possible from a system event")
state.now = epoch.addingTimeInterval(25)
check(!Policy.evaluate(state).shouldScan, "Background recovery is bounded too")

state = input(179)
check(!Policy.evaluate(state).shouldQuery, "Healthy BLE coalesces optional cloud queries")
check(Policy.evaluate(state).nextCloudQuery == epoch.addingTimeInterval(180), "Healthy BLE uses 180 seconds")
state.now = epoch.addingTimeInterval(180)
check(Policy.evaluate(state).shouldQuery, "Query at the foreground deadline")
state = input(29)
state.subscriptionHealthy = false
state.remoteViewing = true
check(!Policy.evaluate(state).shouldQuery, "No early remote foreground query")
check(Policy.evaluate(state).nextCloudQuery == epoch.addingTimeInterval(30), "Remote foreground uses 30 seconds")
state.now = epoch.addingTimeInterval(30)
check(Policy.evaluate(state).shouldQuery, "Remote view refreshes at 30 seconds")
state.subscriptionHealthy = true
check(!Policy.evaluate(state).shouldQuery, "Healthy BLE takes priority over stale remote-view preference")
state = input(1)
state.explicitRefresh = true
check(Policy.evaluate(state).shouldQuery, "User refresh bypasses optional coalescing")
state.explicitRefresh = false
state.lastNonCriticalCloudQuery = nil
check(Policy.evaluate(state).shouldQuery, "Initial query is immediate")
state.lastNonCriticalCloudQuery = epoch.addingTimeInterval(1000)
check(Policy.evaluate(state).shouldQuery, "Wall-clock reversal does not leave a distant future deadline")
state.lastNonCriticalCloudQuery = Date(timeIntervalSinceReferenceDate: .infinity)
check(Policy.evaluate(state).shouldQuery, "Malformed persisted date cannot disable all cloud refresh")
state = input(3600)
state.scene = .background
check(!Policy.evaluate(state).shouldQuery, "Background elapsed time alone never generates a cloud poll")
check(Policy.evaluate(state).nextCloudQuery == nil, "No recurring background deadline")
state.systemRefreshEvent = true
check(Policy.evaluate(state).shouldQuery, "Existing system event can request one refresh")
check(Policy.evaluate(state).nextCloudQuery == nil, "A system event does not start a periodic timer")
state.systemRefreshEvent = false
state.now = epoch.addingTimeInterval(7200)
check(!Policy.evaluate(state).shouldQuery, "Later background ticks remain silent")
state.scene = .foreground
check(Policy.evaluate(state).shouldQuery, "Returning foreground can consume an overdue query")

let healthyCloudDeadline = Policy.evaluate(input()).nextCloudQuery
check(healthyCloudDeadline == epoch.addingTimeInterval(180),
      "Healthy subscriptions expose one 180-second cloud deadline, not 5-second ticks")
for tick in stride(from: 5.0, through: 175.0, by: 5.0) {
    check(!Policy.evaluate(input(tick)).shouldQuery,
          "Healthy multi-device scheduling remains silent before the real deadline")
}
let deviceOne = DeviceMaintenancePolicy.nextDeadline(
    now: epoch, freshness: [epoch.addingTimeInterval(90)],
    decant: epoch.addingTimeInterval(600), link: epoch.addingTimeInterval(60),
    backup: epoch.addingTimeInterval(30))
let deviceTwo = DeviceMaintenancePolicy.nextDeadline(
    now: epoch, freshness: [epoch.addingTimeInterval(120)], decant: nil,
    link: epoch.addingTimeInterval(75), backup: nil)
check(deviceOne == epoch.addingTimeInterval(30), "Backup retry keeps its exact business deadline")
check(deviceTwo == epoch.addingTimeInterval(75), "Each device keeps an independent link deadline")
check([deviceOne, deviceTwo].compactMap { $0 }.min() == epoch.addingTimeInterval(30),
      "Multiple devices coalesce at the earliest real deadline")
check(DeviceMaintenancePolicy.nextDeadline(
    now: epoch.addingTimeInterval(30), freshness: [epoch.addingTimeInterval(90)],
    decant: epoch.addingTimeInterval(600), link: epoch.addingTimeInterval(60),
    backup: epoch.addingTimeInterval(30)) == epoch.addingTimeInterval(60),
      "A consumed backup deadline is not recreated as a periodic tick")
check(DeviceMaintenancePolicy.nextDeadline(
    now: epoch, freshness: [], decant: nil, link: nil, backup: nil) == nil,
      "No business deadline means no per-device timer")

let late61 = DeviceMaintenancePolicy.evaluate(
    now: epoch.addingTimeInterval(61),
    deadlines: [epoch.addingTimeInterval(60)])
check(late61.due && late61.handledThrough == epoch.addingTimeInterval(60),
      "A foreground wake one second late still consumes the snapshot deadline")
let late121 = DeviceMaintenancePolicy.evaluate(
    now: epoch.addingTimeInterval(121),
    deadlines: [epoch.addingTimeInterval(60), epoch.addingTimeInterval(120)])
check(late121.due && late121.handledThrough == epoch.addingTimeInterval(120),
      "A late wake consumes the newest reconnect deadline once")
let late300 = DeviceMaintenancePolicy.evaluate(
    now: epoch.addingTimeInterval(300),
    deadlines: [epoch.addingTimeInterval(90), epoch.addingTimeInterval(120)])
check(late300.due && late300.nextDeadline == nil,
      "A long suspension reports overdue work instead of dropping it")
let consumed = DeviceMaintenancePolicy.evaluate(
    now: epoch.addingTimeInterval(300),
    deadlines: [epoch.addingTimeInterval(90), epoch.addingTimeInterval(120)],
    previouslyHandledThrough: epoch.addingTimeInterval(120))
check(!consumed.due && consumed.nextDeadline == nil,
      "Re-arming after foreground recovery does not replay consumed work")
let racedNewSample = DeviceMaintenancePolicy.evaluate(
    now: epoch.addingTimeInterval(121),
    deadlines: [epoch.addingTimeInterval(120), epoch.addingTimeInterval(210)],
    previouslyHandledThrough: epoch.addingTimeInterval(120))
check(!racedNewSample.due && racedNewSample.nextDeadline == epoch.addingTimeInterval(210),
      "A new sample arriving with expiry handling preserves its new deadline")

print("Monitoring power policy: \(checks) checks PASS")

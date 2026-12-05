import Foundation

var checks = 0
func check(_ condition: Bool, _ label: String) {
    checks += 1
    if !condition { fatalError("FAIL: \(label)") }
}
let start = Date(timeIntervalSince1970: 1793170000.123)
let configuration = "12345678-1234-5678-9abc-123456789abc"
check(ArrivalEventIdentity.make(configurationID: configuration, at: start) ==
      "5CAE8D16-C033-5130-8234-ADB54D6ED2F7", "cross-language UUID vector")
check(ArrivalEventIdentity.make(configurationID: configuration, at: Date(timeIntervalSince1970: 1793170000.999)) ==
      "4550ED4D-451D-531F-BDC9-606F3CDC48DB", "millisecond floor vector")
check(ArrivalEventIdentity.make(configurationID: configuration, at: Date(timeIntervalSince1970: 1793170001)) ==
      "8E536376-8D08-58DC-90E3-1F4455E12989", "second boundary vector")

var session = WineSession()
session.configureReminder(target: 13, enabled: true)
let originalConfiguration = session.reminderID!
var events: [String] = []
var firstAt: Date?
for cycle in 0..<5 {
    let above = start.addingTimeInterval(Double(cycle) * 60)
    let at = above.addingTimeInterval(15)
    check(!session.observeRemoteTemperature(13.1, at: above, now: above), "above sample arms cycle \(cycle)")
    check(session.observeRemoteTemperature(13, at: at, now: at), "downward cycle \(cycle) reminds")
    let event = session.arrivalEventID!
    events.append(event)
    if firstAt == nil { firstAt = at }
    check(UUID(uuidString: event) != nil && event != originalConfiguration, "cycle is a valid independent watch id")
    check(!session.observeRemoteTemperature(13, at: at, now: at), "duplicate sample ignored")
    check(!session.observeRemoteTemperature(12.8, at: at.addingTimeInterval(15), now: at.addingTimeInterval(15)), "below target does not repeat")
    session.acknowledgeArrival(configurationID: originalConfiguration, eventID: events[0], at: firstAt!, now: at)
    check(session.arrivalEventID == event, "late old receipt cannot replace latest event")
    session = try JSONDecoder().decode(WineSession.self, from: JSONEncoder().encode(session))
    session.breakContinuity() // Same launch behavior as AppModel.
    check(!session.observeRemoteTemperature(12.9, at: at.addingTimeInterval(30), now: at.addingTimeInterval(30)), "restart below does not repeat")
}
check(Set(events).count == 5, "five cycles use five watch event ids")
check(session.reminderID == originalConfiguration && session.reminderTarget == 13 && session.remindersEnabled == true,
      "automatic rearming preserves user configuration")

var interrupted = TemperatureArrival()
check(!interrupted.observe(14, target: 13, at: start, continuous: true), "initial high baseline")
check(!interrupted.observe(12, target: 13, at: start.addingTimeInterval(120), continuous: true), "gap cannot fabricate crossing")
check(!interrupted.observe(14, target: 13, at: start.addingTimeInterval(110), continuous: true), "out of order high cannot rearm")
check(!interrupted.observe(12, target: 13, at: start.addingTimeInterval(135), continuous: true), "low after replay remains silent")
check(!interrupted.observe(14, target: 13, at: start.addingTimeInterval(150), continuous: false), "disconnected high is baseline only")
check(interrupted.observe(12.9, target: 13, at: start.addingTimeInterval(165), continuous: true), "new post-gap descent alerts")
check(!interrupted.observe(14, target: 13, at: start.addingTimeInterval(180), continuous: true), "upward crossing silent")
check(interrupted.observe(13, target: 13, at: start.addingTimeInterval(195), continuous: true), "no invented 1-degree or 30-second rearm gate")

var initialNear = TemperatureArrival()
for offset in [0.0, 15, 30, 45, 60] {
    check(!initialNear.observe(13, target: 13, at: start.addingTimeInterval(offset), continuous: true), "initial stable target not a descent")
}
var legacy = try JSONDecoder().decode(TemperatureArrival.self, from: Data("{\"delivered\":true}".utf8))
check(legacy.hasDelivered, "old persistent receipt is preserved")
check(!legacy.observe(12.9, target: 13, at: start, continuous: true), "upgrade below target cannot invent alert")
check(!legacy.observe(13.1, target: 13, at: start.addingTimeInterval(15), continuous: true), "old delivered state rearms on fresh high")
check(legacy.observe(13, target: 13, at: start.addingTimeInterval(30), continuous: true), "old one-shot state does not block next descent")

var remote = WineSession(); remote.configureReminder(target: 13, enabled: true)
let remoteConfiguration = remote.reminderID!
let crossedAt = start.addingTimeInterval(15)
let remoteEvent = ArrivalEventIdentity.make(configurationID: remoteConfiguration, at: crossedAt)!
_ = remote.observeRemoteTemperature(14, at: start, now: start)
remote.acknowledgeArrival(configurationID: remoteConfiguration, eventID: remoteEvent, at: crossedAt, now: crossedAt)
check(!remote.observeRemoteTemperature(13, at: crossedAt, now: crossedAt), "same remote-delivered crossing does not repeat locally")
_ = remote.observeRemoteTemperature(14, at: start.addingTimeInterval(30), now: start.addingTimeInterval(30))
remote.acknowledgeArrival(configurationID: remoteConfiguration, eventID: remoteEvent, at: crossedAt, now: start.addingTimeInterval(30))
check(remote.observeRemoteTemperature(13, at: start.addingTimeInterval(45), now: start.addingTimeInterval(45)), "late receipt cannot lock new cycle")
let latestEvent = remote.arrivalEventID
remote.acknowledgeArrival(configurationID: UUID().uuidString, eventID: remoteEvent, at: crossedAt, now: crossedAt)
remote.acknowledgeArrival(configurationID: remoteConfiguration, eventID: UUID().uuidString, at: crossedAt, now: crossedAt)
check(remote.arrivalEventID == latestEvent, "wrong configuration and forged event receipts ignored")
check(!remote.observeRemoteTemperature(14, at: start.addingTimeInterval(60), now: start.addingTimeInterval(200)), "stale remote high cannot arm")
check(!remote.observeRemoteTemperature(14, at: start.addingTimeInterval(300), now: start.addingTimeInterval(200)), "future remote high cannot arm")
print("Arrival cycle production rules: \(checks) checks PASS")

import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ name: String) {
    precondition(value(), name); checks += 1
}
let ids = ["device:i53_ac276ed2f714", "device:i53_ac276ed30060", "device:i53_ac276ed300ac"]
var selection = DeviceDisplaySelection()
check(selection.selected(ids) == ids, "First use shows all authorized devices")
selection.setVisible(ids[0], false); selection.setVisible(ids[1], false)
check(selection.selected(ids) == [ids[2]], "Hide 01 and 02, leaving 03")
selection = .restored(try JSONEncoder().encode(selection))
check(selection.selected(ids) == [ids[2]], "Hidden devices stay hidden after reload")
selection.focused = ids[2]
check(selection.selected(ids) == [ids[2]], "Focus a device")
selection.setVisible(ids[0], true)
check(selection.selected(ids) == [ids[2]], "Restoring another device keeps focus")
selection.focused = nil
check(selection.selected(ids) == [ids[0], ids[2]], "All only includes checked devices")
selection.setVisible(ids[2], false); selection.setVisible(ids[0], false)
check(selection.selected(ids).isEmpty, "All may be hidden without resetting choice")
let fourth = "device:i53_ac276ed300aa"
check(selection.selected(ids + [fourth]) == [fourth], "New approved device is offered without restoring hidden devices")
selection.setVisible(ids[2], true); selection.focused = ids[2]
check(selection.selected([fourth]) == [fourth], "Revoked focus falls back to available devices")
check(selection.selected([]).isEmpty, "Preference cannot grant access to absent hardware")
selection.setVisible(ids[2], false)
check(selection.focused == nil, "Hiding focused device resets focus")
check(DeviceDisplaySelection.restored(Data("invalid".utf8)) == .init(), "Corrupt preference safely resets")
check(DeviceDisplaySelection.restored(Data("{\"version\":2,\"hidden\":[]}".utf8)) == .init(), "Unknown preference version resets")
let peripheral = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
let old = DeviceDisplaySelection.pairedKey(id: peripheral, hardwareID: nil)
selection = .init(hidden: [old], focused: old)
selection.resolveIdentity(id: peripheral, hardwareID: "i53_ac276ed300ac")
check(selection.hidden.contains(ids[2]) && !selection.hidden.contains(old), "Hardware identity preserves hidden paired selection")
check(selection.focused == ids[2], "Hardware identity preserves focused paired selection")
check(DeviceDisplaySelection.pairedKey(id: UUID(), hardwareID: "i53_ac276ed300ac") == ids[2], "Same hardware key across BLE identifiers")
check(DeviceDisplaySelection().selected([old]) == [old], "Another account starts with own defaults")

let now = Date(timeIntervalSince1970: 1_790_000_000)
let point: [String: Any] = ["time_ms": now.addingTimeInterval(-50).timeIntervalSince1970 * 1000,
    "state": "air", "gas_response_log10": NSNull(), "gas_comparable_log10_ohm": 6.5, "gas_comparable_steps": [0,4,5], "received_records": 3]
func device(_ id: String, _ number: String, points: [[String: Any]] = [point]) -> [String: Any] {
    ["device_id": id, "number": number, "suffix": "IGNORED", "activity_timeline": ["points": points],
     "latest_pair": ["average": 13.4, "captured_ms": now.addingTimeInterval(-86400).timeIntervalSince1970 * 1000],
     "latest_capture_ms": now.addingTimeInterval(-50).timeIntervalSince1970 * 1000]
}
func catalog(_ rows: [[String: Any]], owner: String = "alice") throws -> StatisticsDeviceCatalog {
    try .decode(JSONSerialization.data(withJSONObject: ["source": "Hermes PostgreSQL", "generated_at_ms": now.timeIntervalSince1970 * 1000,
        "devices": rows]), viewerID: owner, receivedAt: now)
}
let third = device("i53_ac276ed300ac", "03")
let first = device("i53_ac276ed2f714", "01")
let c = try catalog([third, first])
check(c.devices.map(\.number) == ["01", "03"], "Catalog is sorted by server numbering")
check(c.devices.last?.suffix == "00AC", "Suffix comes from full hardware identity")
check(c.viewerID == "alice" && c.devices.allSatisfy { $0.trend.owner == "alice" }, "All projected data belongs to requesting account")
check(c.devices.last?.trend.matches(owner: "bob", deviceID: "i53_ac276ed300ac") == false, "Old-account trend cannot match new account")
check(c.devices.last?.trend.deviceID == "i53_ac276ed300ac", "03 keeps own curve identity")
check(c.devices.last?.temperature == 13.4, "Old temperature remains available with its original time")
check(c.devices.last?.temperatureAt == now.addingTimeInterval(-86400), "Old sample is not presented with a new timestamp")
let decoded = try JSONSerialization.jsonObject(with: c.devices.last!.trend.points) as! [[String: Any]]
check(decoded[0]["gas_response_log10"] is NSNull, "Null response is retained")
check(decoded[0]["gas_comparable_log10_ohm"] as? Double == 6.5, "No-air-reference comparable resistance remains")
check(decoded[0]["received_records"] as? Int == 3, "Incomplete samples remain")
check(c.devices.last?.status(at: now) == "日常监测", "Latest state projected")
check(c.devices.last?.status(at: now.addingTimeInterval(3600)) == "上次 · 日常监测", "Historical status is marked, not discarded")
var partial = third; partial.removeValue(forKey: "activity_timeline")
let partialCatalog = try catalog([partial])
check(partialCatalog.devices.count == 1 && partialCatalog.devices[0].trend.points == Data("[]".utf8), "No gas history does not drop available device or temperature")
let duplicate = try catalog([third, third]), invalid = try catalog([third, device("synthetic", "04")])
let future = try catalog([third, device("i53_ac276ed300aa", "04")]), empty = try catalog([])
check(duplicate.devices.count == 1, "Duplicate device does not create duplicate rows")
check(invalid.devices.count == 1, "Invalid hardware cannot impersonate another device")
check(future.devices.map(\.number) == ["03", "04"], "New approved 04 requires no hardcoded app update")
check(empty.devices.isEmpty, "Successful empty response removes old authorization")
var confirmed = third
confirmed["current_activity"] = ["activity": ["decant":"confirmed", "decantSource":"user", "decantAt":now.addingTimeInterval(-7200).timeIntervalSince1970]]
let active = try catalog([confirmed]).devices[0]
check(active.status(at: now.addingTimeInterval(7200)) == "醒酒中", "Confirmed observation is not stopped by missing samples")
var live = confirmed
live["current_temperature"] = ["values":[18,20,25],"sampled_at_ms":now.timeIntervalSince1970*1000]
live["comparison_role"] = "ambient_reference"
let liveDevice = try catalog([live]).devices[0]
check(liveDevice.temperature == 19 && liveDevice.temperatureAt == now, "Live readout overrides historical chart temperature")
check(liveDevice.status(at: now) == "环境对照", "Reference role retains old confirmation without presenting another wine")
live["current_temperature"] = ["values":[NSNull(),20,25],"sampled_at_ms":now.timeIntervalSince1970*1000]
let invalidLive = try catalog([live]).devices[0]
check(invalidLive.temperature == nil, "Invalid latest probe does not resurrect historical temperature")
do { _ = try StatisticsDeviceCatalog.decode(Data("{\"devices\":[]}".utf8), viewerID: "alice"); fatalError("Invalid response accepted") }
catch { checks += 1 }
print("Device selection: \(checks) checks PASS")

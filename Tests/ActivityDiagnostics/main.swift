import Foundation

var count = 0
func check(_ value: Bool, _ message: String) { count += 1; precondition(value, message) }
let root = FileManager.default.temporaryDirectory.appendingPathComponent("vinlumis-log-tests-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = ActivityDiagnosticStore(directory: root, writer: "first", chunkLimit: 256, totalLimit: 700, fileLimit: 3)
for i in 0..<40 { try store.append(["event": "update", "seq": i, "value": String(repeating: "x", count: 40)]) }
let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
check(files.count <= 3, "file count bounded")
check(try files.reduce(0) { $0 + (try Data(contentsOf: $1)).count } <= 700, "disk bytes bounded")
var entries: [[String: Any]] = []
for file in files {
    let data = try Data(contentsOf: file)
    check(data.count <= 256, "individual chunk bounded")
    for line in data.split(separator: 10) { entries.append(try JSONSerialization.jsonObject(with: Data(line)) as! [String: Any]) }
}
check(entries.contains { $0["seq"] as? Int == 39 }, "latest record retained")
let restart = ActivityDiagnosticStore(directory: root, writer: "second", chunkLimit: 256, totalLimit: 700, fileLimit: 3)
try restart.append(["event": "restart", "seq": 0])
let after = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
check(after.count <= 3, "bounded across process restart")
check(try after.contains { String(decoding: try Data(contentsOf: $0), as: UTF8.self).contains("restart") }, "new process persists")
do { try restart.append(["oversize": String(repeating: "x", count: 500)]); fatalError("oversize should fail") }
catch { check(true, "oversize rejected") }
let blocker = root.appendingPathComponent("not-a-directory")
try Data().write(to: blocker)
do { try ActivityDiagnosticStore(directory: blocker).append(["event": "write"]); fatalError("write should fail") }
catch { check(true, "I/O error exposed to nonfatal logger boundary") }

let now = Date(timeIntervalSince1970: 1000)
var row = FleetActivityDevice(id: "02", name: "驭酒仪 02", code: "02", temperature: 13,
    arrow: "→", confirmedAt: now, fresh: true, monitoring: true, target: 13,
    decantEnd: now.addingTimeInterval(450 * 60), finished: false)
let originalEnd = row.decantEnd
var probe = ActivityDataProbe()
check(probe.changes([row], at: now).first?["transition"] as? String == "initial", "initial known")
row.temperature = 13.1
check(probe.changes([row], at: now.addingTimeInterval(5)).isEmpty, "normal temperature noise suppressed")
check(probe.changes([row], at: now.addingTimeInterval(90)).first?["transition"] as? String == "lost", "widget stale boundary recorded")
check(probe.changes([row], at: now.addingTimeInterval(100)).isEmpty, "no repeated loss spam")
row.confirmedAt = now.addingTimeInterval(120)
check(probe.changes([row], at: now.addingTimeInterval(120)).first?["transition"] as? String == "recovered", "constant-temperature health recovers")
row.fresh = false
check(probe.changes([row], at: now.addingTimeInterval(121)).first?["transition"] as? String == "lost", "disconnect records loss immediately")
row.fresh = true; row.temperature = nil
check(probe.changes([row], at: now.addingTimeInterval(122)).isEmpty, "invalid temperature does not falsely recover")
row.temperature = 12.9
check(probe.changes([row], at: now.addingTimeInterval(123)).first?["transition"] as? String == "recovered", "valid packet recovers")
check(probe.changes([], at: now.addingTimeInterval(124)).first?["transition"] as? String == "removed", "removal recorded")
check(row.decantEnd == originalEnd, "diagnostics never reset countdown")
print("Activity diagnostics: \(count) checks PASS")

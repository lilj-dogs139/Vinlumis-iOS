import Foundation

func require(_ ok: Bool, _ message: String) {
    if !ok { fatalError(message) }
}
func rejected(_ action: () throws -> Void) {
    do { try action(); fatalError("Unexpected acceptance") } catch {}
}
let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let archive = try ResearchArchive(bytes)
require(archive.recordBytes == 1200, "Cross-end fixture length")
require(archive.deviceID == "i53_ac276ed2f714", "Device isolation")
var broken = bytes; broken[201] ^= 1
rejected { _ = try ResearchArchive(broken) }
rejected { _ = try ResearchArchive(bytes.dropLast()) }
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = try ResearchBackupStore(root: root, perDevice: 10000, total: 10000)
let file = try store.persist(archive)
require(try Data(contentsOf: file) == bytes, "Durable readback")
_ = try store.persist(archive)
require(try store.files().count == 1, "Idempotent backup")
let reopened = try ResearchBackupStore(root: root)
require(try reopened.files().count == 1, "Restart recovery")
rejected { try reopened.confirmed(file, sha256: String(repeating: "0", count: 64), bytes: 1200) }
require(FileManager.default.fileExists(atPath: file.path), "Bad cloud receipt must retain backup")
let tiny = try ResearchBackupStore(root: root.appendingPathComponent("tiny"), perDevice: 100, total: 100)
rejected { try tiny.persist(archive) }
require(try tiny.files().isEmpty, "Quota must fail before backup ACK")
try reopened.confirmed(file, sha256: archive.sha256, bytes: 1200)
require(try reopened.files().isEmpty, "Only verified cloud receipt frees backup")
var status = Data(repeating: 0, count: 40); status[0] = 1; status[4] = 44; status[5] = 1
let scheduled = try ResearchBatchStatus(status)
require(scheduled.network == 0 && scheduled.nextSeconds == 300, "Scheduled wait is not offline")
status.replaceSubrange(4..<8, with: [UInt8](repeating: 0xff, count: 4))
let suspended = try ResearchBatchStatus(status)
require(suspended.nextSeconds == UInt32.max && suspended.text == "缓存中，等待下次上传",
        "An indefinitely suspended upload must not overflow while formatting status")
status.replaceSubrange(4..<8, with: [UInt8](repeating: 0, count: 4))
status[1] = 2
require(try ResearchBatchStatus(status).network == 2, "Failed upload enables backup")
let request = ResearchBatchStatus.command(2, token: UInt32.max, value: 8000)
require(request.count == 9 && request.le32(1) == UInt32.max && request.le32(5) == 8000, "Token and offset framing")
print("Research backup: C fixture, CRC, digest, durable readback, restart, quota, ACK separation, scheduled waiting PASS")
var retry = ResearchRetry(); let now = Date()
require(retry.nextDue(for: [], at: now) == nil, "An empty backup store has no periodic wake")
require(retry.nextDue(for: ["newDevice"], at: now) == now, "Saving new work creates an immediate wake")
retry.failed("deviceA", at: now)
require(!retry.allowed("deviceA", at: now) && retry.allowed("deviceB", at: now), "One offline device must not starve another")
require(retry.nextDue(for: ["deviceA"], at: now) == now.addingTimeInterval(60), "One failure creates one real retry deadline")
require(retry.host("deviceA") == "aivo2.19.md", "Retry uses the configured fallback")
for i in 1...10 { retry.failed("deviceA", at: now.addingTimeInterval(Double(i))) }
require(retry.allowed("deviceA", at: now.addingTimeInterval(610)), "Backoff remains bounded")
print("Research retries: device isolation, fallback, bounded backoff PASS")

let backoff = now.addingTimeInterval(600)
var coordinator = ResearchPollCoordinator()
guard case .run(let firstToken) = coordinator.begin(at: now) else {
    fatalError("Initial poll must run")
}
require(coordinator.completed(token: firstToken, next: backoff, at: now) == backoff,
        "Device A backoff schedules its real deadline")
coordinator.saved()
guard case .run = coordinator.begin(at: now.addingTimeInterval(1)) else {
    fatalError("Saving device B must bypass device A's global deadline")
}

var inflight = ResearchPollCoordinator()
guard case .run(let oldToken) = inflight.begin(at: now) else {
    fatalError("Poll must start")
}
inflight.saved()
let wake = inflight.completed(token: oldToken, next: backoff,
                                at: now.addingTimeInterval(2))
require(wake == now.addingTimeInterval(2),
        "A save during an in-flight poll must get an immediate follow-up")
print("Research scheduling: A backoff cannot delay new B archive, including in-flight race PASS")

import Combine
import CryptoKit
import Foundation
import SQLite3
import UserNotifications

/// Only the device selected for measurement feeds this log.
final class Product1203MeasurementLog: ObservableObject {
    struct Point: Identifiable {
        let id: Int64
        var start: Date
        var end: Date
        let segment: Int64
        let values: [Double?]
        var average: Double? {
            guard let p1 = values[0], let p2 = values[1] else { return nil }
            return (p1 + p2) / 2
        }
    }

    @Published private(set) var points: [Point] = []
    @Published private(set) var deviceID: UUID?
    @Published private(set) var message = ""
    @Published private(set) var revision = 0
    private var previous: (date: Date, uptime: UInt32, drink: UInt8, target: Int32?, valid: Bool)?
    private var historyInterrupted = true
    private let directory: URL
    private let defaults: UserDefaults
    private let now: () -> Date
    static let retention: TimeInterval = 48 * 3600
    private(set) var scope = "local"
    private var database: HistoryDatabase?
    private var maintenance: Timer?
    private var notify: (String, UUID, Int32?) -> Void
    @Published private(set) var broadcastReminders: Set<UUID> = []
    private struct ArrivalSample {
        let tick: TimeInterval
        let uptime: UInt32
        let drink: UInt8
        let target: Int32
    }
    private var observed: [UUID: ArrivalSample] = [:]
    private var broadcastKey: String { "vinlumis.1203.broadcastReminders." + scope }

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init,
         notify: @escaping (String, UUID, Int32?) -> Void = Product1203MeasurementLog.deliver) {
        self.directory = directory
        self.defaults = defaults
        self.now = now
        self.notify = notify
        // iOS can suspend timers. Foreground, archive reads and every sample
        // also enforce the cutoff against wall time when execution resumes.
        maintenance = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.maintainHistory()
        }
    }

    deinit { maintenance?.invalidate() }

    func switchAccount(_ account: String?) {
        database = nil
        deviceID = nil
        points = []
        message = ""
        breakContinuity()
        scope = account.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() } ?? "local"
        observed.removeAll()
        broadcastReminders = Set((defaults.stringArray(forKey: broadcastKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func breakContinuity() { previous = nil; historyInterrupted = true }

    private func reminderKey(_ id: UUID) -> String { "vinlumis.1203.ready.\(scope).\(id)" }
    func remindersEnabled(for id: UUID) -> Bool { defaults.bool(forKey: reminderKey(id)) }
    func migrateBroadcastReminder(for id: UUID) {
        guard !broadcastReminders.contains(id), remindersEnabled(for: id) else { return }
        setReminders(true, for: id, broadcast: true)
    }
    func setReminders(_ enabled: Bool, for id: UUID, broadcast: Bool = false) {
        defaults.set(enabled, forKey: reminderKey(id))
        if enabled && broadcast {
            broadcastReminders.insert(id)
            defaults.set(broadcastReminders.map(\.uuidString), forKey: broadcastKey)
        } else if !enabled {
            observed.removeValue(forKey: id)
            if broadcastReminders.remove(id) != nil {
                defaults.set(broadcastReminders.map(\.uuidString), forKey: broadcastKey)
            }
        }
        revision += 1
    }

    func requestReminders(for id: UUID, broadcast: Bool = false, completion: @escaping () -> Void = {}) {
        let owner = scope
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async {
                guard self.scope == owner, broadcast || self.deviceID == id else { return }
                self.setReminders(allowed, for: id, broadcast: broadcast)
                self.message = allowed ? "" : "请在 iPhone 设置中允许 Vinlumis 发送通知"
                completion()
            }
        }
    }

    func resetObservedArrival(_ id: UUID) { observed.removeValue(forKey: id) }
    func resetObservedArrivals() { observed.removeAll() }

    // Broadcast-only clients consume real lamp transitions without creating a measurement log.
    func receivedBroadcastForReminder(id: UUID, name: String, tick: TimeInterval, uptime: UInt32,
                                      drink: UInt8, target: Int32?, probesValid: Bool, interleavedLampFrame: Bool = false) {
        guard broadcastReminders.contains(id), remindersEnabled(for: id),
              let target, probesValid, drink <= 2 else { observed.removeValue(forKey: id); return }
        let previous = observed[id]
        if let previous, uptime < previous.uptime {
            observed.removeValue(forKey: id)
            return
        }
        if previous?.uptime == uptime {
            // A settings write can invalidate readiness within the same sampling period.
            if previous?.target != target || previous?.drink != drink { observed.removeValue(forKey: id) }
            return
        }
        observed[id] = ArrivalSample(tick: tick, uptime: uptime, drink: drink, target: target)
        guard let previous, uptime > previous.uptime, uptime - previous.uptime <= 15,
              tick > previous.tick, tick - previous.tick <= 15,
              tick - previous.tick >= (interleavedLampFrame ? 1.0 : 0.0),
              abs((tick - previous.tick) - Double(uptime - previous.uptime)) <= (interleavedLampFrame ? 3.6 : 1.5),
              previous.target == target, previous.drink == 0, drink == 1 else { return }
        notify(name, id, target)
    }

    static func deliver(name: String, id: UUID, target: Int32?) {
        let content = UNMutableNotificationContent()
        content.title = name + " · 到温提醒"
        content.body = target.map { "蓝灯常亮，酒温已进入目标 " + TemperatureRange.format($0) + "°C 的适饮温区。" }
            ?? "蓝灯常亮，酒温已进入适饮温区。"
        content.userInfo = ["wineNotice": "ready"]
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "1203-ready-" + UUID().uuidString, content: content, trigger: nil))
    }

    private var cutoff: Int64 { Int64(now().timeIntervalSince1970 - Self.retention) }

    func load(_ id: UUID) {
        if deviceID != id {
            database = nil
            points = []
            deviceID = id
            breakContinuity()
        }
        do {
            if let database {
                try database.prune(before: cutoff)
                trimVisible(before: cutoff)
            } else {
                let store = try HistoryDatabase(path: databasePath(id), cutoff: cutoff)
                points = try store.read(before: cutoff)
                needsUnorderedTrim = zip(points, points.dropFirst()).contains { $0.end > $1.start }
                database = store
                historyInterrupted = true
            }
            message = ""
        } catch { message = "测温记录暂时无法保存" }
    }

    private func databasePath(_ id: UUID) -> String {
        directory.appendingPathComponent("1203-history-\(scope)-\(id).sqlite").path
    }

    // Only touch stores with the exact generated name. Maintenance never
    // publishes any row belonging to an inactive account or device.
    func maintainHistory() {
        let boundary = cutoff
        if let database {
            do { try database.prune(before: boundary) }
            catch { message = "测温记录暂时无法整理" }
        }
        trimVisible(before: boundary)
        let activePath = database == nil ? nil : deviceID.map(databasePath)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.path != activePath {
            let name = file.lastPathComponent
            guard name.range(of: #"^1203-history-(local|[0-9a-f]{64})-[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\.sqlite$"#,
                             options: .regularExpression) != nil else { continue }
            // Locked/protected stores are retried on the next pass.
            if let store = try? HistoryDatabase(path: file.path, cutoff: boundary, create: false) { try? store.prune(before: boundary) }
        }
    }

    func archivedPoints(for id: UUID) -> [Point] {
        if deviceID == id, database != nil {
            load(id)
            return points
        }
        let path = databasePath(id)
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        do { return try HistoryDatabase(path: path, cutoff: cutoff, create: false).read(before: cutoff) }
        catch { message = "无法读取测温记录"; return [] }
    }

    private func trimVisible(before seconds: Int64) {
        let date = Date(timeIntervalSince1970: Double(seconds))
        guard let first = points.first, first.start < date || needsUnorderedTrim else { return }
        if needsUnorderedTrim {
            points.removeAll { $0.end < date }
            for i in points.indices where points[i].start < date { points[i].start = date }
        } else {
            let count = points.prefix { $0.end < date }.count
            if count > 0 { points.removeFirst(count) }
            if let first = points.first, first.start < date { points[0].start = date }
        }
    }
    private var needsUnorderedTrim = false

    func accept(device: UUID, name: String, at: Date, uptime: UInt32, temperatures: [Int16?], targetMilli: Int32?, drink: UInt8,
                requiresTarget: Bool = false) {
        guard temperatures.count == 3 else { return }
        if deviceID != device || database == nil { load(device) }
        if let previous, uptime == previous.uptime { return }
        let elapsed = previous.map { at.timeIntervalSince($0.date) } ?? 0
        let continuous = previous.map { elapsed > 0 && elapsed <= 15 && uptime > $0.uptime && uptime - $0.uptime <= 15 } ?? false
        let valid = temperatures[0] != nil && temperatures[1] != nil
        let arrived = continuous && valid && previous?.valid == true && previous?.drink == 0 && drink == 1 && previous?.target == targetMilli
        previous = (at, uptime, drink, targetMilli, valid)
        if arrived && (!requiresTarget || targetMilli != nil) && remindersEnabled(for: device) { notify(name, device, targetMilli) }

        guard let database else { return }
        let boundary = cutoff
        let second = Int64(at.timeIntervalSince1970)
        let time = Date(timeIntervalSince1970: Double(second))
        guard second >= boundary else { historyInterrupted = true; return }
        let values = temperatures.map { $0.map { Double($0) / 10 } }
        let last = points.last
        let connected = continuous && !historyInterrupted && last.map { time >= $0.end } == true
        let extend = connected && last?.values == values
        let segment = (last?.segment ?? 0) + (connected ? 0 : 1)
        do {
            let id = try database.persist(second: second, segment: segment, temperatures: temperatures,
                                          extending: extend ? last?.id : nil, before: boundary)
            if extend {
                points[points.count - 1].end = time
            } else {
                if let last, time < last.end { needsUnorderedTrim = true }
                points.append(Point(id: id, start: time, end: time, segment: segment, values: values))
            }
            trimVisible(before: boundary)
            historyInterrupted = false
            if message == "测温记录暂时无法保存" { message = "" }
        } catch {
            historyInterrupted = true
            message = "测温记录暂时无法保存"
        }
    }
}

private final class HistoryDatabase {
    private let db: OpaquePointer
    private struct Failure: Error {}

    init(path: String, cutoff: Int64, create: Bool = true) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure()
        }
        db = handle
        sqlite3_busy_timeout(db, 500)
        try exec("PRAGMA secure_delete=ON")
        let version = try integer("PRAGMA user_version")
        guard version == 0 || version == 1 else { throw Failure() }
        if version == 0 { try migrate(before: cutoff) }
    }

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure() }
    }
    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw Failure() }
        defer { sqlite3_finalize(query) }
        return try body(query)
    }
    private func integer(_ sql: String) throws -> Int64 {
        try statement(sql) { q in
            guard sqlite3_step(q) == SQLITE_ROW else { throw Failure() }
            return sqlite3_column_int64(q, 0)
        }
    }
    private func transaction<T>(_ write: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try write()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func migrate(before cutoff: Int64) throws {
        let hadSamples = try transaction {
            let legacy = try integer("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='samples'") == 1
            try exec("""
                CREATE TABLE runs (id INTEGER PRIMARY KEY, start_s INTEGER NOT NULL, end_s INTEGER NOT NULL,
                  segment INTEGER NOT NULL, p1 INTEGER, p2 INTEGER, room INTEGER);
                CREATE INDEX runs_start ON runs(start_s);
                """)
            if legacy {
                // Compare the original timestamps before rounding. SQLite IS
                // matches two missing channels and distinguishes NULL from 0.
                try exec("""
                    WITH prior AS (
                      SELECT *, lag(time) OVER w AS t, lag(segment) OVER w AS seg,
                        lag(p1) OVER w AS a, lag(p2) OVER w AS b, lag(room) OVER w AS c
                      FROM samples WINDOW w AS (ORDER BY id)
                    ), marked AS (
                      SELECT *, (t IS NULL OR time <= t OR time - t > 15 OR segment IS NOT seg) AS gap,
                        (p1 IS NOT a OR p2 IS NOT b OR room IS NOT c) AS changed FROM prior
                    ), grouped AS (
                      SELECT *, sum(gap) OVER w AS session, sum(gap OR changed) OVER w AS run
                      FROM marked WINDOW w AS (ORDER BY id ROWS UNBOUNDED PRECEDING)
                    )
                    INSERT INTO runs(id,start_s,end_s,segment,p1,p2,room)
                      SELECT min(id),cast(min(time) AS INTEGER),cast(max(time) AS INTEGER),session,p1,p2,room
                      FROM grouped GROUP BY run;
                    DROP TABLE samples;
                    """)
                try trim(cutoff)
            }
            try exec("PRAGMA user_version=1")
            return legacy
        }
        // Crash/failure here leaves a committed, usable database. Reclaim the
        // old table's free pages once rather than vacuuming on every sample.
        if hadSamples { try? exec("VACUUM") }
    }

    private func trim(_ boundary: Int64) throws {
        // Both statements seek using runs_start. After the delete only a run
        // that straddles the cutoff can require an update.
        for sql in ["DELETE FROM runs WHERE start_s < ?1 AND end_s < ?1",
                    "UPDATE runs SET start_s=?1 WHERE start_s < ?1"] {
            try statement(sql) { q in
                sqlite3_bind_int64(q, 1, boundary)
                guard sqlite3_step(q) == SQLITE_DONE else { throw Failure() }
            }
        }
    }
    func prune(before boundary: Int64) throws { try transaction { try trim(boundary) } }

    func persist(second: Int64, segment: Int64, temperatures: [Int16?], extending id: Int64?, before boundary: Int64) throws -> Int64 {
        try transaction {
            let saved: Int64
            if let id {
                try statement("UPDATE runs SET end_s=?1 WHERE id=?2") { q in
                    sqlite3_bind_int64(q, 1, second)
                    sqlite3_bind_int64(q, 2, id)
                    guard sqlite3_step(q) == SQLITE_DONE && sqlite3_changes(db) == 1 else { throw Failure() }
                }
                saved = id
            } else {
                try statement("INSERT INTO runs(start_s,end_s,segment,p1,p2,room) VALUES(?1,?1,?2,?3,?4,?5)") { q in
                    sqlite3_bind_int64(q, 1, second)
                    sqlite3_bind_int64(q, 2, segment)
                    for (i, value) in temperatures.enumerated() {
                        if let value { sqlite3_bind_int(q, Int32(i + 3), Int32(value)) }
                        else { sqlite3_bind_null(q, Int32(i + 3)) }
                    }
                    guard sqlite3_step(q) == SQLITE_DONE else { throw Failure() }
                }
                saved = sqlite3_last_insert_rowid(db)
            }
            try trim(boundary)
            return saved
        }
    }

    func read(before boundary: Int64) throws -> [Product1203MeasurementLog.Point] {
        try prune(before: boundary)
        return try statement("SELECT id,start_s,end_s,segment,p1,p2,room FROM runs ORDER BY id") { q in
            var result: [Product1203MeasurementLog.Point] = []
            var step = sqlite3_step(q)
            while step == SQLITE_ROW {
                let values: [Double?] = (4...6).map { i in
                    sqlite3_column_type(q, i) == SQLITE_NULL ? nil : sqlite3_column_double(q, i) / 10
                }
                result.append(.init(id: sqlite3_column_int64(q, 0),
                                    start: Date(timeIntervalSince1970: sqlite3_column_double(q, 1)),
                                    end: Date(timeIntervalSince1970: sqlite3_column_double(q, 2)),
                                    segment: sqlite3_column_int64(q, 3), values: values))
                step = sqlite3_step(q)
            }
            guard step == SQLITE_DONE else { throw Failure() }
            return result
        }
    }
}

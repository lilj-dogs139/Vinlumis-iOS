import Foundation
import SQLite3

@main struct MeasurementChecks {
    static func main() throws {
        let suite = "1203-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let id = UUID(), other = UUID()
        var notices = 0
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let base = clock
        let log = Product1203MeasurementLog(directory: directory, defaults: defaults, now: { clock }) { _, device, target in
            precondition(device == id && target == 20000)
            notices += 1
        }
        log.switchAccount("A")
        log.setReminders(true, for: id)
        func sample(_ sec: UInt32, _ state: UInt8, _ raw: [Int16?] = [190, 210, 280]) {
            clock = base.addingTimeInterval(Double(sec))
            log.accept(device: id, name: "VIN01", at: clock, uptime: sec,
                       temperatures: raw, targetMilli: 20000, drink: state)
        }
        sample(1,1); sample(6,0); sample(11,1); sample(11,1); sample(16,1)
        precondition(notices == 1 && log.points.count == 1 && log.points.last?.average == 20)
        precondition(log.points[0].start == base.addingTimeInterval(1) && log.points[0].end == clock)
        let observer = Product1203MeasurementLog(directory: directory, defaults: defaults, now: { clock }) { _, device, target in
            precondition(device == other && target == 14000)
            notices += 1
        }
        observer.switchAccount("observer")
        defaults.set(true, forKey: "vinlumis.1203.ready.\(observer.scope).\(other)")
        observer.migrateBroadcastReminder(for: other)
        precondition(observer.broadcastReminders == [other])
        func radio(_ second: UInt32, _ drink: UInt8, _ target: Int32? = 14000, _ valid: Bool = true) {
            observer.receivedBroadcastForReminder(id: other, name: "VIN01", tick: Double(second),
                uptime: second, drink: drink, target: target, probesValid: valid)
        }
        radio(1, 1); radio(6, 0); radio(11, 1); radio(11, 1); radio(16, 1)
        precondition(notices == 2 && observer.points.isEmpty && observer.deviceID == nil)
        radio(21, 0); radio(26, 1, 15000); radio(31, 0); radio(36, 1, nil)
        radio(41, 0); radio(46, 1, 14000, false); radio(51, 0); radio(81, 1)
        radio(86, 0); observer.resetObservedArrivals(); radio(91, 1)
        radio(96, 0)
        observer.receivedBroadcastForReminder(id: other, name: "VIN01", tick: 96.01,
            uptime: 101, drink: 1, target: 14000, probesValid: true)
        for (start, finish, delivered) in [(3.30, 6.70, true), (1.65, 8.35, true), (3.30, 3.31, false)] {
            observer.resetObservedArrivals()
            let before = notices
            for (tick, sec, state) in [(start, 5, 0), (finish, 10, 1), (finish + 0.05, 10, 1)] {
                observer.receivedBroadcastForReminder(id: other, name: "VIN01", tick: tick, uptime: UInt32(sec),
                    drink: UInt8(state), target: 14000, probesValid: true, interleavedLampFrame: true)
            }
            precondition(notices == before + (delivered ? 1 : 0))
        }
        // A V3-only receiver sees blue immediately, but only notifies on confirmed entry.
        for (version, yellow) in [(40,207), (41,100)] {
            observer.resetObservedArrivals()
            let initialNotices = notices
            var frame = Data([255,255,86,76,3,0,1,UInt8(version),5,85,140,0,140,0,250,0,0,176,54,0,0,0,0,0,0])
            for (second, code, state) in [(0,yellow,0), (5,210,0), (10,210,0), (15,210,0),
                                          (20,201,1), (25,201,1)] {
                frame[8] = 5 | UInt8(state << 6)
                frame[16] = UInt8(code)
                frame[21] = UInt8(second)
                let sample = Broadcast(frame)!
                observer.receivedBroadcastForReminder(id: other, name: "VIN01", tick: Double(second),
                    uptime: sample.uptime, drink: sample.drink, target: sample.broadcastTarget,
                    probesValid: true, interleavedLampFrame: true)
                precondition(notices == initialNotices + (second >= 20 ? 1 : 0))
            }
        }
        notices = 2
        observer.switchAccount("other-account"); radio(96, 0); radio(101, 1)
        precondition(notices == 2 && observer.broadcastReminders.isEmpty)
        notices = 1
        sample(21,2); sample(26,1)
        precondition(notices == 1)
        sample(31,0); sample(61,1)
        precondition(notices == 1 && log.points.count == 2 && log.points[0].segment != log.points[1].segment)
        sample(66,0); sample(71,1,[190,nil,280])
        precondition(notices == 1 && log.points.last?.average == nil)
        sample(76,0); log.breakContinuity(); sample(81,1)
        precondition(notices == 1 && log.points.suffix(2).map(\.segment) == [2,3])
        sample(86,0); sample(91,1); precondition(notices == 2)
        log.setReminders(false, for: id); sample(96,0); sample(101,1)
        precondition(notices == 2)
        sample(106,1,[210,190,280]); sample(111,1,[210,190,nil]); sample(116,1,[210,190,nil])
        sample(121,1,[210,190,0]); sample(126,1,[nil,nil,280]); sample(131,1,[nil,nil,280])
        precondition(log.points.suffix(4).map(\.values) == [[21,19,28],[21,19,nil],[21,19,0],[nil,nil,28]])
        precondition(log.points.last?.start == base.addingTimeInterval(126) && log.points.last?.end == clock)
        let total = log.points.count
        log.load(other); precondition(log.points.isEmpty && !log.remindersEnabled(for: other))
        precondition(log.archivedPoints(for: id).count == total && log.deviceID == other)
        log.load(id); precondition(log.points.count == total && log.points.last?.values[2] == 28)
        log.switchAccount("B"); log.load(id); precondition(log.points.isEmpty)
        precondition(log.archivedPoints(for: id).isEmpty)
        let reopened = Product1203MeasurementLog(directory: directory, defaults: defaults, now: { clock }) { _,_,_ in }
        reopened.switchAccount("A"); reopened.load(id)
        precondition(reopened.points.count == total)
        try migration(directory: directory, defaults: defaults, base: base)
        print("1203 SQLite migration, rollback, reopen, 48h cutoff, all-channel changes, missing probes, disconnects, reminders and account isolation passed.")
    }

    static func sql(_ path: URL, _ query: String) {
        var db: OpaquePointer?
        precondition(sqlite3_open(path.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK)
    }
    static func scalar(_ path: URL, _ sql: String) -> Int64 {
        var db: OpaquePointer?, q: OpaquePointer?
        precondition(sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_finalize(q); sqlite3_close(db) }
        precondition(sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK && sqlite3_step(q) == SQLITE_ROW)
        return sqlite3_column_int64(q, 0)
    }
    static func migration(directory: URL, defaults: UserDefaults, base: Date) throws {
        var clock = base
        let store = Product1203MeasurementLog(directory: directory, defaults: defaults, now: { clock }) { _,_,_ in
            preconditionFailure("Migration and maintenance must never replay a reminder")
        }
        let id = UUID(), inactive = UUID(), bad = UUID()
        func path(_ id: UUID) -> URL { directory.appendingPathComponent("1203-history-local-\(id).sqlite") }
        let cut = Int64(clock.timeIntervalSince1970 - Product1203MeasurementLog.retention)
        let schema = """
            CREATE TABLE samples(id INTEGER PRIMARY KEY, time REAL, segment INTEGER, p1 INTEGER, p2 INTEGER, room INTEGER);
            CREATE TRIGGER trim_samples AFTER INSERT ON samples BEGIN DELETE FROM samples WHERE id=NEW.id-6000; END;
            """
        let fixture = """
            INSERT INTO samples(time,segment,p1,p2,room) VALUES
            (\(cut-50),8,100,110,300),(\(cut-45),8,100,110,300),
            (\(cut-2),9,150,150,NULL),(\(cut+3),9,150,150,NULL),
            (\(cut+8),9,149,151,NULL),(\(cut+13),9,149,151,0),
            (\(cut+18),10,149,151,0),(\(cut+34),10,149,151,0);
            """
        sql(path(id),schema + fixture)
        sql(path(inactive),schema + fixture)
        store.load(id)
        precondition(store.points.count == 5 && store.message.isEmpty)
        precondition(store.points[0].start.timeIntervalSince1970 == Double(cut) &&
                     store.points[0].end.timeIntervalSince1970 == Double(cut+3))
        precondition(store.points.map(\.segment) == [2,2,2,3,4])
        precondition(store.points[0].values == [15,15,nil] && store.points[1].values == [14.9,15.1,nil])
        precondition(scalar(path(id),"SELECT count(*) FROM sqlite_master WHERE name IN ('samples','trim_samples')") == 0)
        store.maintainHistory()
        precondition(store.deviceID == id && scalar(path(inactive),"SELECT count(*) FROM runs") == 5)
        clock = clock.addingTimeInterval(4)
        store.load(id)
        precondition(store.points.count == 4 && store.archivedPoints(for: inactive).count == 4)
        clock = clock.addingTimeInterval(40)
        store.maintainHistory()
        precondition(store.points.isEmpty && scalar(path(inactive),"SELECT count(*) FROM runs") == 0)

        // The v96 limit of 6000 samples must no longer discard valid hours.
        let second = Int64(clock.timeIntervalSince1970) - 40_000
        sql(path(id), """
             WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<6500)
             INSERT INTO runs(start_s,end_s,segment,p1,p2,room)
             SELECT \(second)+5*i,\(second)+5*i,8,200+(i%2),200,300 FROM n;
             """)
        let reopened = Product1203MeasurementLog(directory: directory, defaults: defaults, now: { clock })
        reopened.load(id)
        precondition(reopened.points.count == 6501)
        // A short disk write error cannot make a later stable reading bridge
        // the sample that could not be saved, or replay an arrival.
        let next = clock
        func fresh(_ delta: UInt32) {
            clock = next.addingTimeInterval(Double(delta))
            reopened.accept(device: id, name: "VIN01", at: clock, uptime: delta,
                            temperatures: [202,200,300], targetMilli: nil, drink: 0)
        }
        fresh(1)
        sql(path(id), "CREATE TRIGGER fault BEFORE UPDATE OF end_s ON runs BEGIN SELECT RAISE(ABORT,'test'); END;")
        fresh(6)
        precondition(!reopened.message.isEmpty && reopened.points.count == 6502)
        sql(path(id), "DROP TRIGGER fault")
        fresh(11)
        precondition(reopened.message.isEmpty && reopened.points.count == 6503 &&
                     reopened.points[6501].segment != reopened.points[6502].segment)

        // An unreadable old schema fails atomically, preserving the original.
        sql(path(bad),"CREATE TABLE samples(id INTEGER PRIMARY KEY,time REAL); INSERT INTO samples VALUES(1,100);")
        reopened.load(bad)
        precondition(!reopened.message.isEmpty && scalar(path(bad),"SELECT count(*) FROM samples") == 1)
        precondition(scalar(path(bad),"SELECT count(*) FROM sqlite_master WHERE name='runs'") == 0)
        precondition(scalar(path(bad),"PRAGMA user_version") == 0)

        let expired = UUID()
        sql(path(expired), schema + """
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<6000)
            INSERT INTO samples(time,segment,p1,p2,room) SELECT \(cut)-40000+5*i,1,200+(i%2),201,300 FROM n;
            """)
        let oldBytes = try path(expired).resourceValues(forKeys: [.fileSizeKey]).fileSize!
        reopened.load(expired)
        let newBytes = try path(expired).resourceValues(forKeys: [.fileSizeKey]).fileSize!
        precondition(reopened.message.isEmpty && reopened.points.isEmpty && newBytes < oldBytes / 2)
        precondition(scalar(path(expired),"PRAGMA freelist_count") == 0)
    }
}

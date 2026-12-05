import Foundation
import Darwin

/// A later APNs delivery is not necessarily a newer measurement.
enum LocalTemperatureCache {
    static let suite = "group.com.vinlumis.ios.temperature"
    static var available: Bool { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite) != nil }
    struct Entry: Codable {
        var row: FleetActivityDevice
        var presentUntil: Date?
        var latestBluetoothAt: Date?
        var remoteRow: FleetActivityDevice? = nil
        var bluetoothUnavailable: Bool? = nil
    }
    // Both the app and Widget may learn a newer remote measurement. A short
    // cross-process lock keeps their read/modify/write from losing each other's
    // purpose, presence or remote watermark. This is a disposable display cache.
    private static let fileName = "temperature-cache-v2.json"
    private static let generationFile = "fleet-generation"
    static func setFleetGeneration(_ generation: String) {
        guard let directory = directory(create: true) else { return }
        let file = directory.appendingPathComponent(generationFile)
        let old = try? String(contentsOf: file, encoding: .utf8)
        guard old != generation else { return }
        if old != nil { clear() }
        try? Data(generation.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func isCurrentFleet(_ generation: String) -> Bool {
        guard let directory = directory(create: false) else { return false }
        return (try? String(contentsOf: directory.appendingPathComponent(generationFile), encoding: .utf8)) == generation
    }
    private static func report(_ operation: String, _ code: Int = 0) {
        #if os(iOS)
        ActivityDiagnosticLog.shared.record("shared_temperature_cache", ["operation": operation, "code": code],
            throttleKey: "temp-cache:" + operation, interval: 30)
        #endif
    }
    private static func directory(create: Bool) -> URL? {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite) else {
            report("group_unavailable"); return nil
        }
        let directory = group.appendingPathComponent("Library/Application Support/Vinlumis", isDirectory: true)
        if create {
            do {
                #if os(iOS)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                #else
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                #endif
            } catch { report("directory_failed", (error as NSError).code); return nil }
        }
        return directory
    }
    private static func access<T>(write: Bool, _ body: (inout [String: Entry]) -> T) -> T? {
        guard let directory = directory(create: write) else { return nil }
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite)
        let legacy = group.flatMap { try? Data(contentsOf: $0.appendingPathComponent(fileName)) }
            ?? UserDefaults(suiteName: suite)?.data(forKey: "localTemperatureRows")
        return withEntries(in: directory, legacy: legacy, write: write, body)
    }
    static func withEntries<T>(in directory: URL, legacy: Data? = nil, write: Bool,
                               _ body: (inout [String: Entry]) -> T) -> T? {
        let file = directory.appendingPathComponent(fileName)
        if !write {
            guard let data = (try? Data(contentsOf: file)) ?? legacy,
                  var entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return nil }
            return body(&entries)
        }
        let lockURL = directory.appendingPathComponent("temperature-cache.lock")
        let lock = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { report("open_lock_failed", Int(errno)); return nil }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { report("lock_failed", Int(errno)); return nil }
        defer { flock(lock, LOCK_UN) }
        let original = try? Data(contentsOf: file)
        var entries = (original ?? legacy).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let result = body(&entries)
        do {
            let data = try JSONEncoder().encode(entries)
            if data != original {
                try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                report("committed")
            }
        } catch {
            report("commit_failed", (error as NSError).code); return nil
        }
        return result
    }
    static func read() -> [String: Entry] {
        access(write: false) { $0 } ?? [:]
    }
    static func save(_ rows: [FleetActivityDevice], connected: Set<String>, bluetoothUnavailable: Set<String> = [], at now: Date) -> [FleetActivityDevice] {
        access(write: true) { entries in
            var next: [String: Entry] = [:]
            let saved = rows.map { incoming in
                var row = incoming
                row.lastLocalReading = retainedReading(for: incoming, prior: entries[incoming.id]?.row, at: now)
                var latest = entries[row.id]?.latestBluetoothAt
                if row.dataSource == "bluetooth", let at = row.confirmedAt { latest = max(latest ?? .distantPast, at) }
                let remote = row.dataSource == "hermes" ? newestRemote(row, previous: entries[row.id]?.remoteRow, at: now) : entries[row.id]?.remoteRow
                next[row.id] = Entry(row: row, presentUntil: connected.contains(row.id) ? now.addingTimeInterval(90) : nil,
                                     latestBluetoothAt: latest, remoteRow: remote, bluetoothUnavailable: bluetoothUnavailable.contains(row.id))
                return row
            }
            entries = next
            return saved
        } ?? rows
    }
    static func retainedReading(for row: FleetActivityDevice, prior: FleetActivityDevice?, at now: Date) -> FleetActivityDevice.LocalReading? {
        let previous = (prior?.id == row.id ? prior?.localReading : nil).flatMap { $0.sampledAt <= now ? $0 : nil }
        guard let candidate = row.localReading, candidate.sampledAt <= now else { return previous }
        if let previous, previous.sampledAt > candidate.sampledAt { return previous }
        return candidate
    }
    static func clear() {
        access(write: true) { $0 = [:] }
        UserDefaults(suiteName: suite)?.removeObject(forKey: "localTemperatureRows")
    }
    static func newestRemote(_ incoming: FleetActivityDevice, previous: FleetActivityDevice?, at now: Date) -> FleetActivityDevice {
        guard incoming.dataSource == "hermes", let previous, incoming.id == previous.id, previous.dataSource == "hermes",
              let oldAt = previous.confirmedAt, oldAt <= now,
              let newAt = incoming.confirmedAt, newAt <= oldAt else { return incoming }
        var result = incoming
        if newAt < oldAt {
            result.temperature = previous.temperature; result.confirmedAt = oldAt
            result.validUntil = previous.validUntil; result.fresh = previous.fresh
            result.arrow = previous.arrow; result.dataSource = previous.dataSource
        } else if let oldUntil = previous.validUntil, let newUntil = incoming.validUntil {
            result.validUntil = min(oldUntil, newUntil)
        }
        return result
    }
    static func merge(_ remote: FleetActivityDevice, local: Entry?, at now: Date) -> FleetActivityDevice {
        guard let local else { return remote }
        let previous = local.remoteRow ?? (local.row.dataSource == "hermes" ? local.row : nil)
        var result = newestRemote(remote, previous: previous, at: now)
        if remote.dataSource == "bluetooth", local.bluetoothUnavailable == true {
            // An old server fallback is not a new Bluetooth packet. Explicitly
            // powering off the radio also withdraws that source in the Widget.
            if let previous {
                result.temperature = previous.temperature; result.confirmedAt = previous.confirmedAt
                result.validUntil = previous.validUntil; result.fresh = previous.fresh
                result.arrow = previous.arrow; result.dataSource = previous.dataSource
            }
            else { result.temperature = nil; result.fresh = false; result.arrow = "—" }
        }
        // Remote ActivityKit payloads describe shared sensor state, not the
        // user's account-scoped purpose selection. Preserve it after BLE expiry.
        result.manualUseMode = local.row.manualUseMode
        result.reminderTarget = local.row.reminderTarget
        if local.bluetoothUnavailable != true, local.row.dataSource == "bluetooth", local.row.currentTemperature(at: now) != nil {
            result.temperature = local.row.temperature; result.confirmedAt = local.row.confirmedAt
            result.validUntil = local.row.validUntil; result.fresh = true
            result.arrow = local.row.arrow; result.dataSource = "bluetooth"
            result.target = local.row.target; result.monitoring = local.row.monitoring; result.decantTarget = local.row.decantTarget
            return result // Preserve current cloud analysis and sharing state.
        }
        if local.presentUntil.map({ $0 > now }) == true {
            result.temperature = nil; result.fresh = false; result.arrow = "—"
        }
        return result
    }
    static func merge(_ rows: [FleetActivityDevice], at now: Date) -> [FleetActivityDevice] {
        // A render host needs only a read handle to an atomic, app-authored
        // roster. Never let an inability to create/flock a file erase that view.
        guard let directory = directory(create: false) else { return [] }
        guard let visible = withEntries(in: directory, write: false, { entries in
            mergeAndRemember(rows, entries: &entries, at: now)
        }) else { report("read_failed"); return [] }
        if rows.contains(where: { $0.dataSource == "hermes" }) {
            // Best effort; late remote packets must not erase a newer watermark.
            return withEntries(in: directory, write: true) { mergeAndRemember(rows, entries: &$0, at: now) } ?? visible
        }
        report("read_succeeded")
        return visible
    }
    static func mergeAndRemember(_ rows: [FleetActivityDevice], entries: inout [String: Entry], at now: Date) -> [FleetActivityDevice] {
        // Cloud activity updates only contain server-backed devices. Local measurement
        // membership comes from the current account's app-owned cache even when
        // an earlier activity revision still contains a stopped measurement.
        let incomingIDs = Set(rows.filter { !$0.isProduct1203 }.map(\.id))
        let localMeasurements = entries.values.map(\.row).filter { $0.isProduct1203 || !incomingIDs.contains($0.id) }
        let merged = rows.filter { !$0.isProduct1203 }.compactMap { row -> FleetActivityDevice? in
            guard var entry = entries[row.id] else { return nil }
            if row.dataSource == "hermes" {
                entry.remoteRow = newestRemote(row, previous: entry.remoteRow ?? (entry.row.dataSource == "hermes" ? entry.row : nil), at: now)
                entries[row.id] = entry
            }
            var result = merge(row, local: entry, at: now)
            // A server-side Bluetooth fallback is not proof that this phone
            // saw that measurement. Only the app-owned entry can establish it.
            result.lastLocalReading = entry.row.localReading
            if result.dataSource == "bluetooth" {
                result.temperature = result.lastLocalReading?.temperature
                result.confirmedAt = result.lastLocalReading?.sampledAt
                result.validUntil = entry.row.validUntil
                result.fresh = entry.bluetoothUnavailable != true && entry.row.dataSource == "bluetooth" &&
                    entry.row.confirmedAt == result.confirmedAt && entry.row.currentTemperature(at: now) != nil
            }
            return result
        }
        return FleetActivityDevice.visibleRows(localMeasurements + merged, at: now)
    }
}

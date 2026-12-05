import Foundation
import OSLog

/// One writer per process. Files are bounded across launches and extension hosts.
/// Only the dedicated utility queue calls append; never blocks BLE or SwiftUI.
final class ActivityDiagnosticStore {
    enum Failure: Error { case recordTooLarge }
    let directory: URL
    private let writer: String
    private let chunkLimit: Int
    private let totalLimit: Int
    private let fileLimit: Int
    private var chunk = 0

    init(directory: URL, writer: String = UUID().uuidString, chunkLimit: Int = 2 * 1024 * 1024,
         totalLimit: Int = 16 * 1024 * 1024, fileLimit: Int = 16) {
        self.directory = directory; self.writer = writer
        self.chunkLimit = chunkLimit; self.totalLimit = totalLimit; self.fileLimit = fileLimit
    }
    func append(_ entry: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) + Data([10])
        guard data.count <= chunkLimit else { throw Failure.recordTooLarge }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory.appendingPathComponent("events-\(writer)-\(chunk).jsonl")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size + data.count > chunkLimit {
            chunk += 1; url = directory.appendingPathComponent("events-\(writer)-\(chunk).jsonl")
        }
        if !fm.fileExists(atPath: url.path) {
            #if os(iOS)
            try Data().write(to: url, options: [.completeFileProtectionUntilFirstUserAuthentication])
            #else
            try Data().write(to: url)
            #endif
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd(); try file.write(contentsOf: data)
        // Other widget processes own different files. A concurrent cleanup may
        // remove an idle file, so missing files are harmless here.
        var files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
            .filter { $0.lastPathComponent.hasPrefix("events-") && $0.pathExtension == "jsonl" }
            .map { path -> (URL, Int, Date) in
                let values = try? path.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return (path, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
            }.sorted { $0.2 < $1.2 }
        var total = files.reduce(0) { $0 + $1.1 }
        while files.count > fileLimit || total > totalLimit {
            guard let index = files.firstIndex(where: { $0.0 != url }) else { break }
            let removed = files.remove(at: index)
            try? fm.removeItem(at: removed.0); total -= removed.1
        }
    }
}

final class ActivityDiagnosticLog {
    static let shared = ActivityDiagnosticLog()
    private let queue = DispatchQueue(label: "com.vinlumis.activity-diagnostics", qos: .utility)
    private let run = UUID().uuidString
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    private let process = ProcessInfo.processInfo.processIdentifier
    private let os = Logger(subsystem: "com.vinlumis.activity", category: "diagnostics")
    private let store: ActivityDiagnosticStore
    private var throttled: [String: Date] = [:]
    private var sequence = 0
    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("activity-diagnostics", isDirectory: true)
        store = ActivityDiagnosticStore(directory: directory)
    }
    func record(_ event: String, _ fields: [String: Any] = [:], throttleKey: String? = nil, interval: TimeInterval = 60) {
        let at = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            if let key = throttleKey {
                if let previous = throttled[key], at.timeIntervalSince(previous) < interval { return }
                if throttled.count > 128 { throttled.removeAll(keepingCapacity: true) }
                throttled[key] = at
            }
            sequence += 1
            let entry: [String: Any] = ["schema": 1, "at": at.timeIntervalSince1970, "uptime": uptime,
                "run": run, "seq": sequence, "pid": process, "build": build,
                "bundle": Bundle.main.bundleIdentifier ?? "unknown", "event": event, "fields": fields]
            do { try store.append(entry) }
            catch {
                let error = error as NSError
                os.error("activity_log_write_failed domain=\(error.domain, privacy: .public) code=\(error.code)")
            }
        }
    }
}

/// Logs transitions, not normal sample noise. Snapshot temperature is optional.
struct ActivityDataProbe {
    private var validity: [String: Bool] = [:]
    mutating func changes(_ rows: [FleetActivityDevice], at now: Date) -> [[String: Any]] {
        let ids = Set(rows.map(\.id))
        var result: [[String: Any]] = []
        for id in Array(validity.keys) where !ids.contains(id) {
            validity.removeValue(forKey: id)
            result.append(["device": id, "transition": "removed"])
        }
        for row in rows {
            let valid = row.currentTemperature(at: now) != nil
            let old = validity.updateValue(valid, forKey: row.id)
            if old == nil || old != valid {
                result.append(["device": row.id, "code": row.code, "valid": valid,
                    "transition": old == nil ? "initial" : valid ? "recovered" : "lost",
                    "confirmedAt": row.confirmedAt.map { $0.timeIntervalSince1970 as Any } ?? NSNull()])
            }
        }
        return result
    }
}

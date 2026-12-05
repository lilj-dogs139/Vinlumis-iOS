import Foundation
import Combine

final class ResearchBackup: ObservableObject {
    static let shared = ResearchBackup()
    @Published var message = "手机备份待命"
    private(set) var store: ResearchBackupStore?
    private var busy = false
    private var pollCoordinator = ResearchPollCoordinator()
    private var retryWork: DispatchWorkItem?
    private var retry = ResearchRetry()
    private let session: URLSession
    // Never restore cached permission: each launch requires current device readback.
    private var permissions: [String: Date] = [:]
    private var decantDevices: Set<String> = []
    private var blockedDevices: Set<String> = []
    private func permitted(_ device: String) -> Bool { (permissions[device] ?? .distantPast) > Date() && !blockedDevices.contains(device) }
    private func archivePermitted(_ file: URL, device: String) -> Bool {
        !blockedDevices.contains(device) && (permitted(device) || FileManager.default.fileExists(atPath: file.appendingPathExtension("relay").path))
    }
    private func permitArchive(_ file: URL) throws {
        let marker = file.appendingPathExtension("relay")
        try Data("confirmed-decant-backlog-v1".utf8).write(to: marker, options: .atomic)
        let handle = try FileHandle(forWritingTo: marker); defer { try? handle.close() }
        try handle.synchronize()
    }
    @discardableResult func revokeBacklog(device: String) -> Bool {
        blockedDevices.insert(device); permissions[device] = nil; decantDevices.remove(device)
        uploads[device]?.cancel()
        do {
            guard let store else { return false }
            for file in try store.files() where file.lastPathComponent.hasPrefix(device + "-") {
                let marker = file.appendingPathExtension("relay")
                if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: marker) }
            }
            return true
        } catch { message = "本地上传设置未保存，请重试"; return false }
    }
    private var uploads: [String: Task<(Data, URLResponse), Error>] = [:]
    func setAllowed(_ allowed: Bool, device: String, decant: Bool = false, revoke: Bool = true) {
        if allowed {
            let newlyAllowed = !permitted(device)
            blockedDevices.remove(device); permissions[device] = Date().addingTimeInterval(5)
            if decant {
                decantDevices.insert(device)
                // Bind permission to these exact existing files, never to unknown future data.
                if let files = try? store?.files() {
                    for file in files where file.lastPathComponent.hasPrefix(device + "-") { try? permitArchive(file) }
                }
            } else { decantDevices.remove(device) }
            if newlyAllowed { pollCoordinator.saved(); poll() }
        } else {
            permissions[device] = nil; decantDevices.remove(device); uploads[device]?.cancel()
            if revoke { _ = revokeBacklog(device: device) }
        }
    }
    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            store = try ResearchBackupStore(root: root.appendingPathComponent("ResearchBackup", isDirectory: true))
        } catch { message = "手机备份存储不可用" }
    }
    func save(_ data: Data) throws {
        guard let store else { throw ResearchError.durability }
        let archive = try ResearchArchive(data)
        try store.persist(archive)
        if decantDevices.contains(archive.deviceID) {
            try permitArchive(store.root.appendingPathComponent(archive.key + ".vla"))
        }
        message = "已保存手机备份，等待服务器确认"
        retryWork?.cancel(); retryWork = nil
        pollCoordinator.saved()
        poll()
    }
    func poll() {
        retryWork?.cancel(); retryWork = nil
        guard !busy, let store else { return }
        let token: UInt64
        switch pollCoordinator.begin(at: Date()) {
        case .wait(let deadline): schedulePoll(at: deadline); return
        case .run(let generation): token = generation
        }
        busy = true
        Task { @MainActor in
            var nextPoll: Date?
            defer {
                busy = false
                if let deadline = pollCoordinator.completed(
                    token: token, next: nextPoll, at: Date()) {
                    schedulePoll(at: deadline)
                }
            }
            do {
                let files = try store.files()
                guard !files.isEmpty else { return }
                let grouped = Dictionary(grouping: files) { $0.lastPathComponent.components(separatedBy: "-")[0] }
                var anyFailure = false, successes = 0
                for device in grouped.keys.sorted() where retry.allowed(device, at: Date()) {
                  do {
                   var deviceSuccesses = 0
                   let eligible = grouped[device]!.filter { archivePermitted($0, device: device) }
                   for file in eligible.prefix(4) {
                    guard archivePermitted(file, device: device) else { continue }
                    let bytes = try Data(contentsOf: file)
                    _ = try ResearchArchive(bytes)
                    var request = URLRequest(url: URL(string: "https://\(retry.host(device))/vinlumis/api/v1/research/archives")!)
                    request.httpMethod = "POST"
                    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                    request.setValue("phone", forHTTPHeaderField: "X-Vinlumis-Source")
                    request.setValue("I53", forHTTPHeaderField: "User-Agent")
                    let upload = Task { try await session.upload(for: request, from: bytes) }
                    uploads[device] = upload
                    let (body, response) = try await upload.value
                    uploads[device] = nil
                    guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                          let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                          json["durable"] as? Bool == true, let sha = json["sha256"] as? String,
                          let length = json["byte_len"] as? Int else { throw ResearchError.invalid }
                    try store.confirmed(file, sha256: sha, bytes: length)
                    try? FileManager.default.removeItem(at: file.appendingPathExtension("relay"))
                    successes += 1
                    deviceSuccesses += 1
                   }
                   if deviceSuccesses > 0 { retry.succeeded(device, at: Date()) }
                  } catch {
                    uploads[device] = nil
                    retry.failed(device, at: Date()); anyFailure = true
                  }
                }
                if anyFailure { message = "未确认的备份已保留，按设备分别重试" }
                else if successes > 0 { message = "服务器已确认本批手机备份" }
                let remaining = try store.files()
                let devices = Set(remaining.filter {
                    archivePermitted($0, device: $0.lastPathComponent.components(separatedBy: "-")[0])
                }.map {
                    $0.lastPathComponent.components(separatedBy: "-")[0]
                })
                nextPoll = retry.nextDue(for: devices, at: Date())
            } catch {
                nextPoll = Date().addingTimeInterval(60)
                message = "手机备份存储暂不可读，已有文件保留"
            }
        }
    }
    private func schedulePoll(at deadline: Date) {
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.poll() }
        retryWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0.05, deadline.timeIntervalSinceNow),
            execute: work)
    }
}

import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#endif

enum ResearchError: Error { case invalid, quota, durability }
struct ResearchArchive {
    let bytes: Data
    let deviceID: String
    let generation: UInt64
    let sha256: String
    var recordBytes: Int { bytes.count - 128 }
    var key: String { "\(deviceID)-\(String(generation, radix: 16))-\(sha256)" }
    init(_ data: Data) throws {
        guard data.count >= 208, data.count <= 8128 else { throw ResearchError.invalid }
        let b = [UInt8](data)
        guard Array(b[0..<5]) == [86,76,65,49,1], b[5..<8].allSatisfy({$0 == 0}),
              b[21..<24].allSatisfy({$0 == 0}), b[124..<128].allSatisfy({$0 == 0}),
              b[20] > 4, b[20] <= 30, b[(24+Int(b[20]))..<56].allSatisfy({$0 == 0}),
              data.le32(16) == data.count - 128, (data.count - 128) % 80 == 0,
              data.le32(120) == Self.crc(data.prefix(120)) else { throw ResearchError.invalid }
        let id = String(decoding: b[24..<(24+Int(b[20]))], as: UTF8.self)
        guard id.hasPrefix("i53_"), id.dropFirst(4).allSatisfy({"0123456789abcdef".contains($0)}) else { throw ResearchError.invalid }
        let hash = Data(SHA256.hash(data: data.dropFirst(128)))
        guard hash == data.subdata(in: 56..<88), data.le64(8) > 0, data.le64(8) <= UInt64(Int64.max) else { throw ResearchError.invalid }
        var sequences: [String: UInt64] = [:]
        for offset in stride(from: 128, to: data.count, by: 80) {
            let frame = data.subdata(in: offset..<(offset+80))
            guard frame.prefix(5) == Data([86,76,82,49,1]), (1...6).contains(frame[5]), frame[6] == 0, frame[7] == 0,
                  frame.le32(76) == 0x434f4d54, frame.le32(72) == Self.crc(frame.prefix(72)),
                  frame.le64(8) > 0, frame.le64(8) <= UInt64(Int64.max), frame.le64(16) > 0,
                  frame.le64(16) <= UInt64(Int64.max), frame.le64(24) <= UInt64(Int64.max) else { throw ResearchError.invalid }
            let key = "\(frame.le64(8)):\(frame[5] == 5)"
            guard frame.le64(16) > sequences[key, default: 0] else { throw ResearchError.invalid }
            sequences[key] = frame.le64(16)
        }
        bytes = data; deviceID = id; generation = data.le64(8)
        sha256 = hash.map { String(format: "%02x", $0) }.joined()
    }
    static func crc<T: DataProtocol>(_ bytes: T) -> UInt32 {
        var result: UInt32 = 0xffffffff
        for b in bytes { result ^= UInt32(b); for _ in 0..<8 { result = (result >> 1) ^ (result & 1 == 1 ? 0xedb88320 : 0) } }
        return ~result
    }
}
extension Data {
    func le32(_ at: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + at + $1]) << ($1 * 8) } }
    func le64(_ at: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 | UInt64(self[startIndex + at + $1]) << ($1 * 8) } }
}

struct ResearchBatchStatus {
    let network: UInt8, transfer: UInt8
    let lowBattery: Bool
    let storageError: Bool
    let nextSeconds: UInt32, token: UInt32, length: UInt32, offset: UInt32
    let error: Int32
    init(_ data: Data) throws {
        guard data.count == 40, data[0] == 1, data[1] <= 3, data[20] <= 3 else { throw ResearchError.invalid }
        network = data[1]; lowBattery = data[2] != 0; storageError = data[3] != 0; nextSeconds = data.le32(4)
        transfer = data[20]; token = data.le32(24); length = data.le32(28)
        error = Int32(bitPattern: data.le32(32)); offset = data.le32(36)
        guard length <= 8128, offset <= length else { throw ResearchError.invalid }
    }
    var text: String {
        if storageError { return "设备缓存写入异常，部分采样可能缺失" }
        switch network {
        case 0:
            if nextSeconds == UInt32.max { return "缓存中，等待下次上传" }
            let minutes = (UInt64(nextSeconds) + 59) / 60
            return "缓存中，约\(minutes)分钟后上传"
        case 1: return "设备正在批量上传"
        case 2: return "上传未成功，等待重试；手机可备份"
        default: return "设备上传配置或服务器响应需处理，自动联网已暂停"
        }
    }
    static func command(_ op: UInt8, token: UInt32, value: UInt32 = 0) -> Data {
        var result = Data([op]); for n in [token, value] { for i in 0..<4 { result.append(UInt8(truncatingIfNeeded: n >> (i*8))) } }; return result
    }
}

final class ResearchBackupStore {
    let root: URL
    private let lock = NSLock()
    let perDevice: Int, total: Int
    init(root: URL, perDevice: Int = 64*1024*1024, total: Int = 256*1024*1024) throws {
        self.root = root; self.perDevice = perDevice; self.total = total
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var resource = URLResourceValues(); resource.isExcludedFromBackup = true
        var directory = root; try directory.setResourceValues(resource)
    }
    func files() throws -> [URL] { try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey]).filter { $0.pathExtension == "vla" }.sorted { $0.lastPathComponent < $1.lastPathComponent } }
    @discardableResult func persist(_ archive: ResearchArchive) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let destination = root.appendingPathComponent(archive.key + ".vla")
        if FileManager.default.fileExists(atPath: destination.path) {
            guard try Data(contentsOf: destination) == archive.bytes else { throw ResearchError.invalid }
        } else {
        var all = 0, device = 0
        for file in try files() {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            all += size; if file.lastPathComponent.hasPrefix(archive.deviceID + "-") { device += size }
        }
        guard all + archive.bytes.count <= total, device + archive.bytes.count <= perDevice else { throw ResearchError.quota }
        try archive.bytes.write(to: destination, options: .atomic)
        }
#if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
#endif
        let handle = try FileHandle(forWritingTo: destination); defer { try? handle.close() }
        try handle.synchronize()
#if canImport(Darwin)
        let fd = open(root.path, O_RDONLY); guard fd >= 0 else { throw ResearchError.durability }
        defer { close(fd) }; guard fsync(fd) == 0 else { throw ResearchError.durability }
#endif
        guard try Data(contentsOf: destination) == archive.bytes else { throw ResearchError.durability }
        return destination
    }
    func confirmed(_ file: URL, sha256: String, bytes: Int) throws {
        lock.lock(); defer { lock.unlock() }
        guard file.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { throw ResearchError.invalid }
        let archive = try ResearchArchive(Data(contentsOf: file))
        guard archive.sha256 == sha256, archive.recordBytes == bytes else { throw ResearchError.invalid }
        try FileManager.default.removeItem(at: file)
    }
}

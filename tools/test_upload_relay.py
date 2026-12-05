"""Exercise production ResearchBackup scheduling/cancellation with an inert URLProtocol.

Only the initializer and archive/disk collaborators are substituted in a temporary
test copy. No request reaches a network and no production setter is introduced.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / 'Sources/App/ResearchBackup.swift').read_text()
needle = '    private init() {'
production = production.replace(needle, '''    init(testSession: URLSession, testStore: ResearchBackupStore) {
        session = testSession; store = testStore
    }
''' + needle)
support = r'''
import Foundation
enum ResearchError: Error { case durability, invalid }
struct ResearchArchive { let deviceID="i53_aaaa",key="i53_aaaa-one"; init(_ bytes: Data) throws {} }
final class ResearchBackupStore {
    let root: URL
    var pending: [URL] = []; var acks = 0
    init(root: URL) throws { self.root=root }
    func files() throws -> [URL] { pending }
    func persist(_ archive: ResearchArchive) throws {}
    func confirmed(_ file: URL, sha256: String, bytes: Int) throws { acks += 1; pending.removeAll { $0 == file } }
}
final class Network: URLProtocol {
    static let lock = NSLock()
    static var starts = 0, stops = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.lock(); Self.starts += 1; Self.lock.unlock() }
    override func stopLoading() { Self.lock.lock(); Self.stops += 1; Self.lock.unlock() }
    static func counts() -> (Int, Int) { lock.lock(); defer { lock.unlock() }; return (starts, stops) }
}
@main struct RelayTests {
    @MainActor static func main() async throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let a = dir.appendingPathComponent("i53_aaaa-one.bin")
        let b = dir.appendingPathComponent("i53_bbbb-two.bin")
        try Data([1]).write(to:a); try Data([2]).write(to:b)
        let store = try ResearchBackupStore(root: dir); store.pending = [a,b]
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [Network.self]
        let session = URLSession(configuration: config)
        let relay = ResearchBackup(testSession: session, testStore: store)
        relay.poll(); try await Task.sleep(for:.milliseconds(50))
        precondition(Network.counts().0 == 0, "launch sent unconfirmed cached data")
        relay.setAllowed(true, device:"i53_aaaa") // Existing queue wakes on fresh readback, without save/poll.
        for _ in 0..<50 { if Network.counts().0 == 1 { break }; try await Task.sleep(for:.milliseconds(20)) }
        precondition(Network.counts().0 == 1, "per-device permit failed")
        relay.setAllowed(false, device:"i53_aaaa")
        for _ in 0..<50 { if Network.counts().1 == 1 { break }; try await Task.sleep(for:.milliseconds(20)) }
        precondition(Network.counts().1 == 1, "OFF did not cancel URLSession request")
        relay.poll(); try await Task.sleep(for:.milliseconds(50))
        precondition(Network.counts().0 == 1 && store.pending.count == 2 && store.acks == 0,
                     "OFF retried or removed unconfirmed data")
        relay.setAllowed(true, device:"i53_bbbb"); relay.poll()
        for _ in 0..<50 { if Network.counts().0 == 2 { break }; try await Task.sleep(for:.milliseconds(20)) }
        precondition(Network.counts().0 == 2, "another device was blocked")
        relay.setAllowed(false, device:"i53_bbbb")
        let decant = ResearchBackup(testSession: session, testStore: store)
        decant.setAllowed(true, device:"i53_aaaa", decant:true)
        decant.setAllowed(false, device:"i53_aaaa", revoke:false)
        precondition(FileManager.default.fileExists(atPath:a.appendingPathExtension("relay").path), "decant evidence lost on disconnect")
        let restarted = ResearchBackup(testSession: session, testStore: store)
        restarted.poll()
        for _ in 0..<50 { if Network.counts().0 >= 3 { break }; try await Task.sleep(for:.milliseconds(20)) }
        precondition(Network.counts().0 >= 3, "confirmed decant backlog cannot relay after restart/disconnect")
        precondition(restarted.revokeBacklog(device:"i53_aaaa"))
        precondition(!FileManager.default.fileExists(atPath:a.appendingPathExtension("relay").path), "OFF retained decant permit")
        session.invalidateAndCancel()
        print("Production phone relay: default denial, fresh readback wake, per-device cancellation, queue preservation, decant restart, explicit revocation PASS")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='vinlumis-relay-test-') as name:
    out = Path(name)
    (out / 'test.swift').write_text(production + support)
    subprocess.run(['swiftc', '-parse-as-library', '-module-cache-path', str(root/'build/ModuleCache'),
                    str(root/'Sources/Core/ResearchRetry.swift'), str(root/'Sources/Core/ResearchPollCoordinator.swift'),
                    str(out/'test.swift'), '-o', str(out/'test')], check=True)
    subprocess.run([str(out/'test'), name], check=True)

import Foundation
import Combine

final class ResearchBackup: ObservableObject {
    static let shared = ResearchBackup()
    @Published var message = "手机备份待命"
    private(set) var store: ResearchBackupStore?
    private init() {
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            store = try ResearchBackupStore(root: root.appendingPathComponent("ResearchBackup", isDirectory: true))
        } catch { message = "手机备份存储不可用" }
    }
    func save(_ data: Data) throws {
        guard let store else { throw ResearchError.durability }
        let archive = try ResearchArchive(data)
        try store.persist(archive)
        message = "已保存到本机"
    }
}

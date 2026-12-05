import Foundation

final class LinkDiagnostics {
    private let url: URL
    private var events: DiagnosticEvents
    init(device: UUID) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("diagnostics-" + device.uuidString + ".json")
        events = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DiagnosticEvents.self, from: $0) } ?? DiagnosticEvents()
        record("app_start build=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")")
    }
    // Only fixed labels and numeric protocol diagnostics; no credentials or payload bytes.
    func record(_ event: String) {
        events.append(event)
        if let data = try? JSONEncoder().encode(events) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

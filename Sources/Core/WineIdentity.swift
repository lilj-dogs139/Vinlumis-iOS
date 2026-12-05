import Foundation

struct WineLabelRecognitionError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

struct WineIdentity: Codable, Equatable {
    var producer = ""
    var wineName = ""
    var vintage = ""
    var appellation = ""
    var region = ""
    var country = ""
    var source = "manual"
    var observedStart: Date?
    var detectorSegmentID: String?

    var isEmpty: Bool {
        [producer, wineName, vintage, appellation, region, country]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    var title: String {
        [producer, wineName, vintage].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
    func cleaned() -> WineIdentity {
        var value = self
        value.producer = Self.clean(producer)
        value.wineName = Self.clean(wineName)
        value.vintage = Self.clean(vintage)
        value.appellation = Self.clean(appellation)
        value.region = Self.clean(region)
        value.country = Self.clean(country)
        return value
    }
    private static func clean(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(160).description
    }
}

struct WineLabelCandidate: Codable, Equatable {
    var producer: String?
    var wineName: String?
    var vintage: String?
    var appellation: String?
    var region: String?
    var country: String?
    var labelVisible: Bool
    var confidence: String
    var uncertainFields: [String]
    var source: String

    func editable(observedStart: Date?, detectorSegmentID: String?) -> WineIdentity {
        WineIdentity(producer: producer ?? "", wineName: wineName ?? "", vintage: vintage ?? "",
                     appellation: appellation ?? "", region: region ?? "", country: country ?? "",
                     source: source, observedStart: observedStart, detectorSegmentID: detectorSegmentID)
    }
}

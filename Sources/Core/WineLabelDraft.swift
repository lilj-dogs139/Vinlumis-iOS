import Foundation

// Temporary forms are scoped to the account, device and record they were opened for.
struct WineLabelDraftContext: Equatable {
    var deviceID: UUID
    var hardwareID: String?
    var accountID: String?
    var recordID: String?
    var revision: Int?
    var owner: String?
    var endedAt: Date?
}

struct WineLabelDraft: Equatable {
    var wine: WineIdentity
    var context: WineLabelDraftContext
    func canSave(in current: WineLabelDraftContext) -> Bool {
        context == current && (!wine.cleaned().producer.isEmpty || !wine.cleaned().wineName.isEmpty)
    }
    static func reusable(_ wine: WineIdentity) -> WineIdentity {
        var value = wine.cleaned()
        value.observedStart = nil; value.detectorSegmentID = nil; value.source = "manual"
        return value
    }
    static func recent(_ wines: [WineIdentity], limit: Int = 3) -> [WineIdentity] {
        guard limit > 0 else { return [] }
        var result: [WineIdentity] = []
        for wine in wines.reversed() {
            let value = reusable(wine)
            guard !value.producer.isEmpty || !value.wineName.isEmpty, !result.contains(value) else { continue }
            result.append(value)
            if result.count >= limit { break }
        }
        return result
    }
}

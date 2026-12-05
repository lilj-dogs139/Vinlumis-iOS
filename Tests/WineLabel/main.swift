import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fatalError(name) }; checks += 1
}
let original = WineLabelDraftContext(deviceID: UUID(), hardwareID: "i53_test", accountID: "alice",
    recordID: "bottle-a", revision: 3, owner: "alice", endedAt: nil)
let wine = WineIdentity(producer: " Domaine A ", wineName: "Pinot Noir", vintage: "2023",
    source: "label-ai", observedStart: Date(timeIntervalSince1970: 100), detectorSegmentID: "old-segment")
let draft = WineLabelDraft(wine: wine, context: original)
check(draft.canSave(in: original), "the current recognized wine can be confirmed")
var changed = original; changed.accountID = "bob"
check(!draft.canSave(in: changed), "an account switch rejects a delayed result")
changed = original; changed.recordID = "bottle-b"
check(!draft.canSave(in: changed), "a new bottle rejects the old result")
changed = original; changed.revision = 4
check(!draft.canSave(in: changed), "a remotely edited bottle rejects an older form")
changed = original; changed.owner = "bob"
check(!draft.canSave(in: changed), "an ownership change rejects an older form")
changed = original; changed.endedAt = Date()
check(!draft.canSave(in: changed), "ending a bottle rejects its unfinished form")
changed = original; changed.deviceID = UUID()
check(!draft.canSave(in: changed), "a different local device rejects the old form")
changed = original; changed.hardwareID = "i53_other"
check(!draft.canSave(in: changed), "a changed hardware identity rejects the old form")
check(!WineLabelDraft(wine: WineIdentity(vintage: "2023"), context: original).canSave(in: original), "a year alone is not a wine")
check(WineLabelDraft(wine: WineIdentity(wineName: "Only name"), context: original).canSave(in: original), "unknown producer may stay empty")
var edited = draft; edited.wine.vintage = "2022"
check(edited.canSave(in: original) && edited.wine.vintage == "2022", "an optional manual edit can be confirmed")
check(draft.wine.vintage == "2023", "editing a copy does not overwrite the original candidate")
let reused = WineLabelDraft.reusable(wine)
check(reused.observedStart == nil && reused.detectorSegmentID == nil, "reusing a wine never inherits previous observation boundaries")
check(reused.producer == "Domaine A" && reused.source == "manual", "recent wine is cleaned and explicitly selected")
var duplicate = wine; duplicate.observedStart = Date(); duplicate.detectorSegmentID = "other"
check(WineLabelDraft.recent([wine, duplicate]).count == 1, "recent wine deduplicates independent observations")
check(WineLabelDraft.recent([WineIdentity(), WineIdentity(vintage: "2020"), wine]).count == 1, "empty and year-only histories stay hidden")
check(WineLabelDraft.recent([wine], limit: 0).isEmpty, "a zero history limit stays empty")
let other = WineIdentity(producer: "B", wineName: "Chardonnay")
check(WineLabelDraft.recent([wine, other], limit: 1).first?.producer == "B", "recent wine sorts newest first")
print("PASS: \(checks) wine label flow checks")

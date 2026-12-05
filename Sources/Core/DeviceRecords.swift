import Foundation

struct DeviceRecordsPage: Codable {
    struct Item: Codable, Identifiable {
        var id: String
        var kind: String
        var title: String
        var value: String
        var capturedAt: Date?
        var receivedAt: Date
        var boot: String
        var note: String
        var raw: String
    }
    var userID: String
    var deviceID: String
    var observationID: String
    var revision: Int
    var kind: String
    var items: [Item]
    var nextCursor: String?
    var queriedAt: Date
    func matches(_ record: ClientWineRecord, owner: String) -> Bool {
        userID == owner && record.owner == owner && deviceID == record.deviceID &&
        observationID == record.recordID && revision == record.revision
    }
}

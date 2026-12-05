import Foundation

struct DecantActivityDevice: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var code: String
    var temperature: Double?
    var arrow: String
    var confirmedAt: Date?
    var fresh: Bool
    var end: Date
    var finished: Bool
    var decantTarget: Double? = nil
    var validUntil: Date? = nil
    var gas: GasTrend? = nil

    func isFinished(at now: Date) -> Bool { finished || end <= now }
    func currentTemperature(at now: Date) -> Double? {
        guard fresh, let confirmedAt, confirmedAt <= now,
              now < (validUntil ?? confirmedAt.addingTimeInterval(90)) else { return nil }
        return temperature
    }
    static func ordered(_ devices: [Self]) -> [Self] {
        devices.sorted { $0.end == $1.end ? $0.id < $1.id : $0.end < $1.end }
    }
    static func nextRefresh(_ devices: [Self], at now: Date) -> Date? {
        devices.flatMap { row -> [Date] in
            var dates = [row.end]
            if row.fresh, let confirmed = row.confirmedAt { dates.append(row.validUntil ?? confirmed.addingTimeInterval(90)) }
            return dates
        }.filter { $0 > now }.min()
    }
}

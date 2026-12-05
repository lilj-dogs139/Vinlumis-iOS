import Foundation

let now = Date(timeIntervalSince1970: 1_800_000_000)
var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    precondition(condition(), name)
    checks += 1
}
func curve(_ values: [Double], spacing: TimeInterval = 300, breaks: Set<Int> = []) -> GasTrend {
    GasTrend(points: values.enumerated().map { index, value in
        .init(at: now.addingTimeInterval(Double(index - values.count) * spacing), value: value,
              breakBefore: breaks.contains(index) ? true : nil)
    }, status: "fragment", validUntil: now.addingTimeInterval(660))
}

for (values, expected) in [
    ([0.0, 4, 8], "缓慢上升"), ([8, 4, 0], "逐步回落"),
    ([1, 1, 1], "基本平稳"), ([0, 2, 1, 3], "基本平稳"),
    ([0, 8, 0, 8, 0], "上下波动"), ([0, 2, 4, 2, 0], "上下波动"),
    ([0, 4, 3, 8], "缓慢上升"), ([8, 4, 5, 0], "逐步回落"),
    ([], "趋势待形成"), ([10], "趋势待形成"), ([0, 10], "趋势待形成")
] {
    check(curve(values).presentationLabel(at: now, observing: true) == expected, "curve \(values): \(expected)")
}

var isolated = curve([0, 4, 8, 30], breaks: [3])
isolated.status = "rising"
check(isolated.presentationLabel(at: now, observing: true) == "趋势待形成", "new isolated point cannot inherit a rising status")
check(isolated.historicalPoints(at: now).count == 4 && isolated.historicalPoints(at: now).last?.breakBefore == true,
      "fragments and isolated observations remain visible")
check(curve([0, 4, 8, 30, 35], breaks: [3]).curveDescription(at: now) == "趋势待形成", "two new points remain insufficient")
check(curve([0, 4, 8, 30, 29, 30], breaks: [3]).curveDescription(at: now) == "基本平稳", "latest fragment alone is steady")
check(curve([0, 4, 8, 30, 25, 20], breaks: [3]).curveDescription(at: now) == "逐步回落", "latest fragment can fall after earlier rise")
check(curve([0, 4, 8], spacing: 361).curveDescription(at: now) == "趋势待形成", "unmarked time gaps split the summary")
check(curve([0, 4, 8], spacing: 360).curveDescription(at: now) == "缓慢上升", "six-minute continuity boundary is inclusive")
check(curve([0, 4, 8], spacing: 361).historicalPoints(at: now).dropFirst().allSatisfy { $0.breakBefore == true },
      "the plotted line uses the same time-gap boundary")

var old = curve([1, 2, 1])
old.validUntil = now
check(old.presentationLabel(at: now, observing: true) == "上次：基本平稳", "exact expiry uses past-tense wording")
check(old.sampleDate == now.addingTimeInterval(-300) && old.historicalPoints(at: now).count == 3,
      "old data retains its actual timestamp and curve")
check(old.label(at: now) == "待更新" && old.visiblePoints(at: now).isEmpty, "non-observation expiry stays unchanged")
old.status = "stale"; old.validUntil = now.addingTimeInterval(660)
check(old.presentationLabel(at: now, observing: true) == "上次：基本平稳", "server stale flag cannot become a current trend")
check(GasTrend(points: [], status: "collecting", validUntil: nil).presentationLabel(at: now, observing: true) == "趋势待形成",
      "no historic line has no misleading last-trend prefix")

let invalid = curve([0, .nan, 8, 12])
check(invalid.curveDescription(at: now) == "趋势待形成", "discarded invalid point cannot bridge fragments")
check(invalid.historicalPoints(at: now).count == 3 && invalid.historicalPoints(at: now)[1].breakBefore == true,
      "invalid value also splits the drawn line")
check(curve([0, 4, 8, .infinity]).curveDescription(at: now) == "趋势待形成", "invalid latest point does not reuse an older trend")
var duplicate = curve([0, 4, 8]); duplicate.points[1].at = duplicate.points[0].at
check(duplicate.curveDescription(at: now) == "趋势待形成", "duplicate timestamps cannot supply three distinct observations")
var future = curve([0, 4, 8]); future.points[2].at = now.addingTimeInterval(1)
check(future.curveDescription(at: now) == "趋势待形成" && future.historicalPoints(at: now).count == 2,
      "future point supplies neither a plotted value nor trend evidence")
var unordered = curve([8, 4, 0]); unordered.points.reverse()
check(unordered.curveDescription(at: now) == "逐步回落" && unordered.historicalPoints(at: now).first?.value == 8,
      "arrival order cannot reverse time or the trend")
check(curve([0, 4, 8, 12, 12, 12, 12, 12, 12]).curveDescription(at: now) == "基本平稳", "older rise outside the six-point window does not dominate")

let air = GasTrend(points: [], status: "air", validUntil: now.addingTimeInterval(660))
check(air.presentationLabel(at: now, observing: false) == "空气监测", "air state remains independent of confirmed observation")
let encoded = curve([0, 4, 8], breaks: [0])
let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
let decoded = try decoder.decode(GasTrend.self, from: encoder.encode(encoded))
check(decoded == encoded, "existing server and ActivityKit payload stays compatible")
print("Gas trend summary: \(checks) checks PASS")

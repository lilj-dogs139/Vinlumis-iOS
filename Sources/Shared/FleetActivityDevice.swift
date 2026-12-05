import Foundation

/// Personal app use, separate from confirmed wine events and experiment roles.
enum DeviceUseMode: String, Codable, CaseIterable, Identifiable {
    case decant, temperature, environment
    var id: String { rawValue }
    var label: String {
        switch self { case .decant: return "醒酒"; case .temperature: return "测温"; case .environment: return "环境对比" }
    }
}

struct FleetActivityDevice: Codable, Hashable, Identifiable {
    static let product1203Prefix = "1203:"
    enum Mode: String, Codable { case cooling, decant, idle }
    var id: String
    var name: String
    var code: String
    var temperature: Double?
    var arrow: String
    var confirmedAt: Date?
    var fresh: Bool
    var monitoring: Bool
    var target: Double
    var decantTarget: Double? = nil
    var decantEnd: Date?
    var finished: Bool
    var prefersDecantPresentation: Bool? = nil
    var validUntil: Date? = nil
    var dataSource: String? = nil
    var gas: GasTrend? = nil
    var activity: SensorActivity? = nil
    var comparisonRole: String? = nil
    var manualUseMode: DeviceUseMode? = nil
    var reminderTarget: Double? = nil
    var deviceTarget: Double? = nil
    struct LocalReading: Codable, Hashable {
        let temperature: Double
        let sampledAt: Date
        var lastDisplay: Date { sampledAt.addingTimeInterval(600) }
        var dismissal: Date { Date(timeIntervalSinceReferenceDate: lastDisplay.timeIntervalSinceReferenceDate.nextUp) }
        func isVisible(at now: Date) -> Bool { sampledAt <= now && now <= lastDisplay && temperature.isFinite }
    }
    var lastLocalReading: LocalReading? = nil
    var localTemperaturePresentation: Bool? = nil
    var localReading: LocalReading? {
        guard dataSource == "bluetooth", fresh, let temperature, temperature.isFinite, let confirmedAt else {
            return lastLocalReading
        }
        if let lastLocalReading, lastLocalReading.sampledAt > confirmedAt { return lastLocalReading }
        return LocalReading(temperature: temperature, sampledAt: confirmedAt)
    }
    func displayedTemperature(at now: Date) -> Double? {
        if dataSource == "bluetooth", let sample = localReading {
            return sample.isVisible(at: now) ? sample.temperature : nil
        }
        guard let at = confirmedAt, now <= at.addingTimeInterval(600) else { return nil }
        return currentTemperature(at: now)
    }
    var isProduct1203: Bool { id.hasPrefix(Self.product1203Prefix) }
    var isEnvironmentReference: Bool { manualUseMode.map { $0 == .environment } ?? (comparisonRole == "ambient_reference") }

    func useMode(at now: Date) -> DeviceUseMode {
        if let manualUseMode { return manualUseMode }
        if isEnvironmentReference { return .environment }
        return mode(at: now) == .decant ? .decant : .temperature
    }

    var mode: Mode { mode(at: Date()) }
    func mode(at now: Date) -> Mode {
        if let manualUseMode { return manualUseMode == .decant ? .decant : .idle }
        if isEnvironmentReference { return .idle }
        if activity?.hasConfirmedObservation(at: now) == true { return .decant }
        guard currentTemperature(at: now) != nil || gas?.isFresh(at: now) == true else { return .idle }
        return activity?.isDecanting(at: now) == true ? .decant : activity?.isCooling(at: now) == true ? .cooling : .idle
    }
    var modeLabel: String { label(at: Date()) }
    func label(at now: Date) -> String {
        if let manualUseMode { return manualUseMode.label }
        if isEnvironmentReference { return DeviceUseMode.environment.label }
        return (activity ?? SensorActivity()).label(at: now, temperatureFresh: currentTemperature(at: now) != nil, gasFresh: gas?.isFresh(at: now) == true)
    }
    var displayedTarget: Double? { displayedTarget(at: Date()) }
    func displayedTarget(at now: Date) -> Double? {
        if isProduct1203 { return deviceTarget }
        if let reminderTarget, (9...16).contains(reminderTarget) { return reminderTarget }
        guard manualUseMode == nil else { return nil }
        return mode(at: now) == .decant ? decantTarget : mode(at: now) == .cooling && monitoring ? target : nil
    }
    func currentTemperature(at now: Date) -> Double? {
        guard fresh, let confirmedAt, confirmedAt <= now,
              now < (validUntil ?? confirmedAt.addingTimeInterval(90)) else { return nil }
        return temperature
    }
    var decantDevice: DecantActivityDevice? {
        guard let end = decantEnd else { return nil }
        return DecantActivityDevice(id: id, name: name, code: code, temperature: temperature,
            arrow: arrow, confirmedAt: confirmedAt, fresh: fresh, end: end, finished: finished,
            decantTarget: decantTarget, validUntil: validUntil, gas: gas)
    }
    static func visibleRows(_ devices: [Self], at now: Date) -> [Self] {
        let localSession = devices.contains { row in
            row.localTemperaturePresentation == true || (row.isProduct1203 && row.monitoring) ||
            (row.localReading?.isVisible(at: now) == true &&
                (row.dataSource != "hermes" || row.useMode(at: now) == .temperature)) ||
            (row.monitoring && row.manualUseMode == .temperature && row.localReading != nil)
        }
        return devices.compactMap { row -> Self? in
            if localSession {
                guard let sample = row.localReading, sample.isVisible(at: now) else { return nil }
                var shown = row
                shown.fresh = row.dataSource == "bluetooth" && row.confirmedAt == sample.sampledAt &&
                    row.currentTemperature(at: now) != nil
                shown.dataSource = "bluetooth"
                shown.temperature = sample.temperature
                shown.confirmedAt = sample.sampledAt
                shown.lastLocalReading = sample
                // Keep deadline-only reevaluations within this temperature
                // presentation, even after its last eligible row expires.
                shown.localTemperaturePresentation = true
                return shown
            }
            if row.isProduct1203 { return nil }
            // A device explicitly used as a local thermometer exits after its
            // last sample, without blocking independent rows from other devices.
            if row.manualUseMode == .temperature, row.lastLocalReading != nil { return nil }
            let independent = row.decantEnd.map { $0 > now } == true ||
                row.activity?.hasConfirmedObservation(at: now) == true || row.gas?.isFresh(at: now) == true
            return row.displayedTemperature(at: now) != nil || independent ? row : nil
        }.sorted {
            let lhsLive = $0.currentTemperature(at: now) != nil
            let rhsLive = $1.currentTemperature(at: now) != nil
            if lhsLive != rhsLive { return lhsLive }
            if $0.isProduct1203 != $1.isProduct1203 { return $0.isProduct1203 }
            let left = $0.decantEnd ?? .distantFuture
            let right = $1.decantEnd ?? .distantFuture
            if left != right { return left < right }
            if $0.code != $1.code { return $0.code < $1.code }
            return $0.id < $1.id
        }
    }
    /// Finite island space is reserved for current readings before any mode,
    /// countdown, target, gas indicator, or device-count label.
    static func temperatureRows(_ devices: [Self], at now: Date) -> [Self] {
        visibleRows(devices, at: now).filter { $0.displayedTemperature(at: now) != nil }
    }
    static func refreshDates(_ devices: [Self], at now: Date) -> [Date] {
        devices.flatMap { row -> [Date] in
            var dates = row.decantEnd.map { [$0] } ?? []
            if row.fresh, let confirmed = row.confirmedAt { dates.append(row.validUntil ?? confirmed.addingTimeInterval(90)) }
            if let sample = row.localReading { dates.append(sample.dismissal) }
            else if let at = row.confirmedAt { dates.append(LocalReading(temperature: 0, sampledAt: at).dismissal) }
            if let expiry = row.gas?.validUntil { dates.append(expiry) }
            if let expiry = row.activity?.coolingUntil { dates.append(expiry) }
            if let expiry = row.activity?.decantUntil { dates.append(expiry) }
            return dates
        }.filter { $0 > now }.sorted()
    }
    static func nextRefresh(_ devices: [Self], at now: Date) -> Date? { refreshDates(devices, at: now).first }
}

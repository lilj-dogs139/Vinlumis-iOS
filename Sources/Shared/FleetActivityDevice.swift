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
    struct LampReading: Codable, Hashable {
        let code: UInt8
        let sampledAt: Date
        var expiresAt: Date { sampledAt.addingTimeInterval(15) }
    }
    var lampReading: LampReading? = nil
    func currentLamp(at now: Date) -> ProbeLamp? {
        guard isProduct1203, dataSource == "bluetooth", currentTemperature(at: now) != nil,
              let lampReading, lampReading.sampledAt <= now, now < lampReading.expiresAt else { return nil }
        return ProbeLamp(reportedCode: lampReading.code)
    }
    var localTemperaturePresentation: Bool? = nil
    var localReading: LocalReading? {
        guard dataSource == "bluetooth", fresh, let temperature, temperature.isFinite, let confirmedAt else {
            return lastLocalReading
        }
        if let lastLocalReading, lastLocalReading.sampledAt > confirmedAt { return lastLocalReading }
        return LocalReading(temperature: temperature, sampledAt: confirmedAt)
    }
    func displayedTemperature(at now: Date) -> Double? {
        isOnline(at: now) ? temperature : nil
    }
    func isOnline(at now: Date) -> Bool {
        dataSource == "bluetooth" && currentTemperature(at: now)?.isFinite == true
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
        devices.filter { $0.isOnline(at: now) }.map { row in
            var shown = row
            shown.localTemperaturePresentation = true
            return shown
        }.sorted {
            if $0.isProduct1203 != $1.isProduct1203 { return $0.isProduct1203 }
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
            guard row.isOnline(at: now), let at = row.confirmedAt else { return [] }
            var dates = [row.validUntil ?? at.addingTimeInterval(90)]
            if let lamp = row.lampReading, row.currentLamp(at: now) != nil { dates.append(lamp.expiresAt) }
            return dates
        }.filter { $0 > now }.sorted()
    }
    static func nextRefresh(_ devices: [Self], at now: Date) -> Date? { refreshDates(devices, at: now).first }
}

import Foundation

struct WinePoint: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let p1: Double?, p2: Double?, room: Double?
    let segment: UUID
    var average: Double? { guard let p1, let p2 else { return nil }; return (p1+p2)/2 }
}
enum WineNotice: String, Codable { case cooling, ready, cold, warm }
struct WineSession: Codable {
    var id = UUID()
    var target = 13.0
    // Kept separate from the cooling target so an existing decant session does
    // not silently inherit a hardware cooling target after an app upgrade.
    var decantTarget: Double?
    var monitoring = false
    // Optional fields preserve old saved sessions. The App opts into automatic
    // status after decoding; preferences and timers remain intact.
    var automaticStatus: Bool?
    var recognizedActivity: SensorActivity?
    var reminderTarget: Double?
    var remindersEnabled: Bool?
    private var arrival: TemperatureArrival?
    var reminderID: String?
    private(set) var arrivalEventID: String?
    private(set) var arrivalEventAt: Date?
    var arrivalDelivered: Bool { arrival?.hasDelivered == true }
    mutating func acknowledgeArrival(_ id: String?) {
        guard let id, id == reminderID else { return }
        if arrival == nil { arrival = TemperatureArrival() }
        arrival?.acknowledge()
    }
    mutating func acknowledgeArrival(configurationID: String, eventID: String, at date: Date, now: Date) {
        guard configurationID == reminderID, date <= now,
              ArrivalEventIdentity.make(configurationID: configurationID, at: date) == eventID.uppercased() else { return }
        if arrival == nil { arrival = TemperatureArrival() }
        arrival?.acknowledge(at: date)
        if arrivalEventAt.map({ date > $0 }) ?? true {
            arrivalEventID = eventID.uppercased(); arrivalEventAt = date
        }
    }
    private mutating func observeArrival(_ value: Double, target: Double, at date: Date, continuous: Bool) -> Bool {
        guard let configurationID = reminderID,
              let eventID = ArrivalEventIdentity.make(configurationID: configurationID, at: date) else { return false }
        if arrival == nil { arrival = TemperatureArrival() }
        guard arrival!.observe(value, target: target, at: date, continuous: continuous) else { return false }
        arrivalEventID = eventID; arrivalEventAt = date
        return true
    }
    var coolingStarted: Date?
    var decantStarted: Date?
    var decantMinutes = 30
    var wine: WineIdentity?
    var points: [WinePoint] = []
    private var segment = UUID()
    private var candidateAt: Date?
    private var zoneAt: Date?
    private var zone = ""
    private var enteredReady = false
    private var sent: [String: Date] = [:]
    private var latched: Set<String> = []
    private var releaseAt: [String: Date] = [:]
    private var suppressAutomatic = false

    var decantEnd: Date? { decantStarted?.addingTimeInterval(Double(decantMinutes)*60) }
    var usesDecantTemperature: Bool { automaticStatus == true ? recognizedActivity?.isDecanting(at: Date()) == true : decantStarted != nil && decantTarget != nil }
    var temperatureRemindersEnabled: Bool { remindersEnabled ?? (monitoring || decantTarget != nil) }
    func temperatureTarget(at now: Date) -> Double? {
        if remindersEnabled == true { return TemperatureArrival.validTarget(reminderTarget) }
        if automaticStatus == true {
            guard temperatureRemindersEnabled else { return nil }
            if recognizedActivity?.isDecanting(at: now) == true { return reminderTarget ?? decantTarget }
            if recognizedActivity?.isCooling(at: now) == true { return reminderTarget ?? (monitoring ? target : nil) }
            return nil
        }
        return usesDecantTemperature ? decantTarget : monitoring ? target : nil
    }
    var activeTemperatureTarget: Double? { temperatureTarget(at: Date()) }
    mutating func configureReminder(target: Double?, enabled: Bool) {
        reminderTarget = target; remindersEnabled = enabled && TemperatureArrival.validTarget(target) != nil
        arrival = TemperatureArrival(); reminderID = UUID().uuidString
        arrivalEventID = nil; arrivalEventAt = nil; resetTemperatureRules()
    }
    mutating func observeRemoteTemperature(_ value: Double, at date: Date, now: Date) -> Bool {
        guard remindersEnabled == true, let target = TemperatureArrival.validTarget(reminderTarget),
              date <= now, now.timeIntervalSince(date) < 90 else { return false }
        return observeArrival(value, target: target, at: date, continuous: true)
    }
    mutating func start(at date: Date, cooling: Bool = false) {
        monitoring = true; suppressAutomatic = false
        if cooling { coolingStarted = date }
    }
    mutating func end() {
        remindersEnabled = false
        monitoring = false; coolingStarted = nil; decantStarted = nil; suppressAutomatic = true
        enteredReady = false; sent.removeAll(); latched.removeAll(); breakContinuity()
    }
    mutating func endCooling() {
        let decant = decantStarted
        end()
        decantStarted = decant
    }
    mutating func cancelCooling() { coolingStarted = nil; suppressAutomatic = true; candidateAt = nil }
    mutating func setTarget(_ value: Double) {
        guard value != target else { return }; target = value; resetTemperatureRules()
    }
    mutating func beginDecant(at date: Date, minutes: Int, temperatureTarget: Double) {
        decantStarted = date; decantMinutes = minutes; decantTarget = temperatureTarget
        resetTemperatureRules()
    }
    mutating func stopDecant() { decantStarted = nil; resetTemperatureRules() }
    @discardableResult
    mutating func extendDecant(by minutes: Int, at now: Date) -> Bool {
        guard minutes > 0, minutes.isMultiple(of: 30), let end = decantEnd else { return false }
        if end > now {
            let (total, overflow) = decantMinutes.addingReportingOverflow(minutes)
            guard !overflow else { return false }
            decantMinutes = total
        } else {
            // The tasting timer can restart; the confirmed observation is independent.
            decantStarted = now; decantMinutes = minutes
        }
        return true
    }
    mutating func setDecantTarget(_ value: Double?) {
        guard value != decantTarget else { return }
        decantTarget = value; resetTemperatureRules()
    }
    private mutating func resetTemperatureRules() {
        zoneAt = nil; zone = ""; enteredReady = false
        sent.removeAll(); latched.removeAll(); releaseAt.removeAll()
    }
    mutating func breakContinuity() {
        segment = UUID(); candidateAt = nil; zoneAt = nil; zone = ""; releaseAt.removeAll()
        // A maintenance interval is a real evidence boundary. Keep the
        // delivery watermark, but never compare its first post-maintenance
        // sample with a pre-maintenance value or near-target dwell.
        arrival?.breakContinuity()
    }
    func status(average: Double?) -> String {
        guard let average else { return "探针读数不可用" }
        if average > target + 1 { return "温度偏高" }
        if average < target - 1 { return "温度偏低" }
        return "温度适宜"
    }
    mutating func observe(_ values: [Double?], at date: Date, continuous: Bool,
                          suppressAlerts: Bool = false) -> [WineNotice] {
        let previous = continuous ? points.last : nil
        if !continuous { breakContinuity() }
        let point = WinePoint(date: date, p1: values[0], p2: values[1], room: values[2], segment: segment)
        points.append(point)
        points.removeAll { date.timeIntervalSince($0.date) > 8*3600 }
        if points.count > 6000 { points.removeFirst(points.count - 6000) }
        if suppressAlerts {
            arrival?.breakContinuity()
            breakContinuity()
            return []
        }
        guard let t = point.average else { breakContinuity(); return [] }
        var notices: [WineNotice] = []
        let window = points.filter { $0.segment == segment && date.timeIntervalSince($0.date) <= 90 }
        if let base = window.first(where: { date.timeIntervalSince($0.date) >= 60 }),
           let b1 = base.p1, let b2 = base.p2, let br = base.room,
           let p1 = point.p1, let p2 = point.p2, let room = point.room {
            let bt = (b1+b2)/2
            let cooling = b1 > p1 && b2 > p2 && bt-t >= 0.4-0.0001 && room-t >= 1.5 &&
                (room-t)-(br-bt) >= 0.3-0.0001 && abs(room-br) <= 0.3+0.0001 && abs(p1-p2) <= 3
            if automaticStatus != true && cooling && decantStarted == nil && !suppressAutomatic && coolingStarted == nil {
                if candidateAt == nil { candidateAt = date }
                if date.timeIntervalSince(candidateAt!) >= 30 {
                    coolingStarted = candidateAt; monitoring = true; notices.append(.cooling)
                }
            } else { candidateAt = nil }
            if abs(bt-t) <= 0.1 && abs(br-room) <= 0.1 { suppressAutomatic = false }
        } else { candidateAt = nil }
        guard let temperatureTarget = temperatureTarget(at: date) else { resetTemperatureRules(); return notices }
        if remindersEnabled == true {
            return observeArrival(t, target: temperatureTarget, at: date, continuous: continuous) ? [.ready] : []
        }
        let next = t < temperatureTarget-1 ? "cold" : t > temperatureTarget+1 ? "warm" : "ready"
        if next != zone { zone = next; zoneAt = date }
        if zoneAt == nil { zoneAt = date }
        // Re-arm only after a sustained hysteresis exit; color still uses ±1°C.
        for key in Array(latched) {
            let outside = key == "ready" ? abs(t-temperatureTarget) > 1.3 : key == "cold" ? t >= temperatureTarget-0.7 : t <= temperatureTarget+0.7
            if outside {
                if releaseAt[key] == nil { releaseAt[key] = date }
                if date.timeIntervalSince(releaseAt[key]!) >= 60 { latched.remove(key); releaseAt[key] = nil }
            } else { releaseAt[key] = nil }
        }
        let duration: Double = next == "warm" ? 60 : 30
        // A confirmed descending crossing must not be lost between health packets,
        // or when the probes pass right through the suitable range.
        if let previous, previous.segment == segment, let before = previous.average,
           date.timeIntervalSince(previous.date) > 0, date.timeIntervalSince(previous.date) <= 90,
           before > temperatureTarget, t <= temperatureTarget, !latched.contains("ready"),
           sent["ready"].map({ date.timeIntervalSince($0) >= 300 }) ?? true {
            notices.append(.ready); sent["ready"] = date; latched.insert("ready"); enteredReady = true
        }
        if !notices.contains(.ready), date.timeIntervalSince(zoneAt!) >= duration,
           (next != "warm" || enteredReady || usesDecantTemperature), !latched.contains(next),
           sent[next].map({ date.timeIntervalSince($0) >= 300 }) ?? true {
            let notice = WineNotice(rawValue: next)!
            notices.append(notice); sent[next] = date; latched.insert(next)
            if next == "ready" { enteredReady = true }
        }
        return notices
    }
}

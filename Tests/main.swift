import Foundation

var checks = 0
func check(_ condition: Bool, _ label: String) {
    checks += 1; if !condition { fatalError("FAIL: \(label)") }
}
func temp(_ event: UInt32, _ ms: UInt32, _ values: [Int16] = [130,134,240], mask: UInt8 = 7, generation: UInt32 = 4) -> Data {
    var b: [UInt8] = [1,mask] + bytes32(generation) + bytes32(event) + bytes32(ms)
    for n in values { b += [UInt8(truncatingIfNeeded:n),UInt8(truncatingIfNeeded:UInt16(bitPattern:n) >> 8)] }
    return Data(b)
}
func health(_ event: UInt32, _ count: UInt32, _ ms: UInt32, healthy: Bool = true,
            calibrationActive: Bool = false) throws -> HealthPacket {
    try HealthPacket(Data([1,healthy ? 1:0] + bytes32(4) + bytes32(event) + bytes32(ms) + bytes32(count) + [7,calibrationActive ? 1:0]))
}
let date = Date(timeIntervalSince1970: 1000)
let packet = try TemperaturePacket(temp(1,5000))
check(packet.average == 13.2, "average excludes room")
check(packet.acknowledgement == Data(bytes32(4)+bytes32(1)), "ack identity")
check((try? TemperaturePacket(Data([1,7]))) == nil,"reject truncation")
check((try? TemperaturePacket(temp(1,5000,[130,134,32000]))) == nil,"reject impossible valid temperature")
let invalid = try TemperaturePacket(temp(1,5000,mask:6)); check(invalid.average == nil,"one invalid probe")
var receiver = StreamReceiver()
check(receiver.temperature(packet),"first sample")
check(!receiver.fresh(at:date),"initial snapshot needs health")
check(receiver.health(try health(1,1,5000),at:date),"health confirms")
check(try health(1,2,5000,calibrationActive:true).calibrationSessionActive,
      "health propagates calibration maintenance without polling")
check((try? HealthPacket(Data([1,1] + bytes32(4) + bytes32(1) + bytes32(5000) + bytes32(2) + [7,2]))) == nil,
      "health rejects unknown maintenance flags")
check(receiver.fresh(at:date.addingTimeInterval(90)),"fresh boundary")
check(!receiver.fresh(at:date.addingTimeInterval(91)),"stale boundary")
check(!receiver.temperature(packet),"duplicate is not evidence")
check(!receiver.health(try health(1,1,5000),at:date.addingTimeInterval(90)),"repeated health not fresh")
check(receiver.health(try health(1,7,35000),at:date.addingTimeInterval(30)),"constant temperature remains healthy")
check(receiver.continuity,"continuous healthy samples")
check(receiver.temperature(try TemperaturePacket(temp(3,40000))),"gap accepted as snapshot")
check(!receiver.fresh(at:date.addingTimeInterval(30)),"gap breaks evidence")
receiver.disconnect(); check(receiver.latest == nil,"disconnect isolates state")
var wine = WineSession(); wine.start(at:date)
check(wine.observe([13,13,24],at:date,continuous:false).isEmpty,"no immediate ready")
check(wine.observe([13,13,24],at:date.addingTimeInterval(30),continuous:true) == [.ready],"sustained ready")
check(wine.observe([13,13,24],at:date.addingTimeInterval(60),continuous:true).isEmpty,"no duplicate alert")
check(wine.observe([10,10,24],at:date.addingTimeInterval(90),continuous:true).isEmpty,"cold debounce")
check(wine.observe([10,10,24],at:date.addingTimeInterval(120),continuous:true).contains(.cold),"cold notice")
wine.breakContinuity()
check(wine.observe([16,16,24],at:date.addingTimeInterval(200),continuous:false).isEmpty,"reconnect resets duration")
wine.setTarget(16); check(wine.target == 16,"target applies")
var auto = WineSession(); var notices: [WineNotice] = []
for second in stride(from:0,through:120,by:30) {
    let t = 22.0-Double(second)/60*0.6
    notices += auto.observe([t,t,24],at:date.addingTimeInterval(Double(second)),continuous:second != 0)
}
check(notices.contains(.cooling),"automatic cooling")
auto.cancelCooling(); check(auto.coolingStarted == nil,"undo automatic cooling")
var roomChange = WineSession(); var roomNotices: [WineNotice] = []
for second in stride(from:0,through:150,by:30) {
    let d = Double(second)/60
    roomNotices += roomChange.observe([22-d,22-d,24-d],at:date.addingTimeInterval(Double(second)),continuous:second != 0)
}
check(!roomNotices.contains(.cooling),"moving to cold room not cooling")
let encoded = try JSONEncoder().encode(wine)
check(try JSONDecoder().decode(WineSession.self,from:encoded).id == wine.id,"session round trip")
let candidate = WineLabelCandidate(producer: " Domaine  Test ", wineName: "Les Cailloux", vintage: "2023",
    appellation: "Premier Cru", region: "Bourgogne", country: "France", labelVisible: true,
    confidence: "medium", uncertainFields: ["appellation"], source: "label_photo_model_candidate")
let identified = candidate.editable(observedStart: date, detectorSegmentID: "auto-example").cleaned()
check(identified.title == "Domaine Test · Les Cailloux · 2023", "recognized label remains editable and normalized")
check(identified.observedStart == date && identified.detectorSegmentID == "auto-example", "wine identity binds to detected decant segment")
var wineRecord = WineSession(); wineRecord.wine = identified
check(try JSONDecoder().decode(WineSession.self, from: JSONEncoder().encode(wineRecord)).wine == identified,
      "wine identity persists with local session")
var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WineSession())) as! [String: Any]
legacyObject.removeValue(forKey: "wine")
legacyObject.removeValue(forKey: "decantTarget")
let legacySession = try JSONSerialization.data(withJSONObject: legacyObject)
let migratedSession = try? JSONDecoder().decode(WineSession.self, from: legacySession)
check(migratedSession?.wine == nil && migratedSession?.decantTarget == nil,
      "older saved session migrates without wine or decant temperature fields")
if CommandLine.arguments.count > 1 {
    let fixture = try TemperaturePacket(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
    check(fixture.generation == 0x01020304 && fixture.event == 1,"C encoder to Swift decoder identity")
    check(fixture.values == [13,13.4,24] && fixture.average == 13.2,"C encoder to Swift decoder values")
}
wine.end(); wine.start(at:date.addingTimeInterval(300)); wine.setTarget(13)
_ = wine.observe([13,13,24],at:date.addingTimeInterval(300),continuous:false)
check(wine.observe([13,13,24],at:date.addingTimeInterval(330),continuous:true).contains(.ready),"new session re-arms ready")
var fault = WineSession(); fault.start(at:date)
_ = fault.observe([13,13,24],at:date,continuous:false)
_ = fault.observe([nil,13,24],at:date.addingTimeInterval(20),continuous:true)
check(fault.observe([13,13,24],at:date.addingTimeInterval(35),continuous:true).isEmpty,"fault breaks sustained proof")
// Replay the actual missed cooling pass; old dwell-only logic lost this event.
var rapid = WineSession(); rapid.start(at: date)
_ = rapid.observe([22.7,22.1,39.2], at: date, continuous: false)
check(rapid.observe([13.5,10.7,39.2], at: date.addingTimeInterval(30), continuous: true).contains(.ready), "actual USB cooling crossing alerts without dwell")
check(rapid.observe([13,10,39.2], at: date.addingTimeInterval(35), continuous: true).isEmpty, "crossing does not duplicate")
var overshoot = WineSession(); overshoot.start(at: date)
_ = overshoot.observe([15.3,16.5,37.2], at: date, continuous: false)
check(overshoot.observe([9.7,10.1,37], at: date.addingTimeInterval(5), continuous: true) == [.ready], "fast overshoot still alerts once")
var gap = WineSession(); gap.start(at: date)
_ = gap.observe([16,16,24], at: date, continuous: false)
check(gap.observe([12.5,12.5,24], at: date.addingTimeInterval(5), continuous: false).isEmpty, "reconnection is not proof of crossing")
var unmonitored = WineSession()
_ = unmonitored.observe([16,16,24], at: date, continuous: false)
check(unmonitored.observe([12,12,24], at: date.addingTimeInterval(5), continuous: true).isEmpty, "stopped monitoring stays quiet")
var decantTemperature = WineSession()
decantTemperature.beginDecant(at: date, minutes: 120, temperatureTarget: 16)
_ = decantTemperature.observe([18,18,24], at: date, continuous: false)
check(decantTemperature.observe([18,18,24], at: date.addingTimeInterval(30), continuous: true).isEmpty,
      "decant warm reminder waits sixty seconds")
check(decantTemperature.observe([18,18,24], at: date.addingTimeInterval(60), continuous: true) == [.warm],
      "decant temperature warns while cooling monitor is off")
check(decantTemperature.observe([16,16,24], at: date.addingTimeInterval(65), continuous: true) == [.ready],
      "decant descending arrival is immediate")
decantTemperature.stopDecant()
check(decantTemperature.activeTemperatureTarget == nil &&
      decantTemperature.observe([13,13,24], at: date.addingTimeInterval(95), continuous: true).isEmpty,
      "stopping decant disables standalone temperature alerts")
var fiveSecond = WineSession(); fiveSecond.start(at: date)
_ = fiveSecond.observe([13.2,13.2,24], at: date, continuous: false)
check(fiveSecond.observe([13,13,24], at: date.addingTimeInterval(5), continuous: true) == [.ready], "temperature event hits exact target immediately")
print("Vinlumis core: \(checks) checks PASS")
let wifiCommand = DeviceWiFiCommand.credentials(ssid: "Test", password: "12345678", open: false)!
check(Array(wifiCommand.prefix(8)) == [1,1,0,4,8,0,0,0], "wifi command firmware header")
check(DeviceWiFiCommand.credentials(ssid: String(repeating:"酒",count:11), password:"12345678", open:false) == nil, "SSID limit is UTF8 bytes")
check(DeviceWiFiCommand.credentials(ssid:"a\0b",password:"12345678",open:false) == nil, "reject firmware NUL truncation")
check(DeviceWiFiCommand.credentials(ssid:"Test",password:"short",open:false) == nil, "reject short password")
check(DeviceWiFiCommand.credentials(ssid:"Test",password:"ignored",open:true) == Data([1,1,1,4,0,0,0,0]+Array("Test".utf8)), "open network has no password payload")
var wifiBytes = [UInt8](repeating:0,count:145)
wifiBytes[0]=1; wifiBytes[1]=0x33; wifiBytes[12]=4; wifiBytes[13]=7
wifiBytes.replaceSubrange(32..<36,with:Array("Test".utf8)); wifiBytes.replaceSubrange(65..<72,with:Array("1.2.3.4".utf8))
let wifiState = try DeviceWiFiStatus(Data(wifiBytes))
check(wifiState.connected && wifiState.ssid == "Test", "decode device connected and IPv4")
wifiBytes[1]=0x13
check(try !DeviceWiFiStatus(Data(wifiBytes)).connected, "association alone is not IP ready")
wifiBytes[12]=34
check((try? DeviceWiFiStatus(Data(wifiBytes))) == nil, "reject malformed status length")
check((try? DeviceWiFiStatus(Data([1,2]))) == nil, "reject truncated wifi status")
print("Vinlumis including Wi-Fi: \(checks) checks PASS")
var scanBytes = [UInt8](repeating:0,count:440)
scanBytes[0]=1; scanBytes[2]=1; scanBytes[4]=9
scanBytes[8]=4; scanBytes[9]=UInt8(bitPattern:-45); scanBytes[10]=1; scanBytes[11]=6
scanBytes.replaceSubrange(12..<16,with:Array("Test".utf8))
let scanResult = try WiFiScanSnapshot(Data(scanBytes))
check(scanResult.generation == 9 && scanResult.networks.first?.ssid == "Test" && scanResult.networks.first?.open == false, "scan wire matches firmware fixed row")
scanBytes[1]=1
check(try WiFiScanSnapshot(Data(scanBytes)).active, "partial scan is active")
scanBytes[8]=33
check((try? WiFiScanSnapshot(Data(scanBytes))) == nil, "reject scan SSID overflow")
check((try? WiFiScanSnapshot(Data([1,0]))) == nil, "reject short scan snapshot")
print("Vinlumis total: \(checks) checks PASS")
var roster = DeviceRoster()
let ids = (0..<5).map { _ in UUID() }
for index in 0..<4 { check(roster.add(RegisteredDevice(id: ids[index], name: "Device \(index)")), "admit device \(index+1)") }
check(!roster.add(RegisteredDevice(id: ids[4], name: "fifth")), "reject fifth before connection")
check(!roster.add(RegisteredDevice(id: ids[0], name: "duplicate")), "reject duplicate device")
let rosterRoundTrip = try DeviceRoster.validated(JSONEncoder().encode(roster))
check(rosterRoundTrip.devices.map(\.id) == Array(ids.prefix(4)), "preserve four device identities across restart")
roster.remove(ids[1]); check(roster.add(RegisteredDevice(id: ids[4], name: "replacement")), "removed slot can be reused")
check(roster.devices.contains { $0.id == ids[0] }, "remove leaves other devices registered")
var sessions = (0..<4).map { _ in WineSession() }
var streams = (0..<4).map { _ in StreamReceiver() }
for index in 0..<4 {
    sessions[index].setTarget(Double(10+index)); sessions[index].start(at: date)
    _ = sessions[index].observe([20,20,24],at:date,continuous:false)
    _ = streams[index].temperature(try TemperaturePacket(temp(1,5000,[Int16(100+index*10),Int16(100+index*10),240])))
    _ = streams[index].health(try health(1,1,5000),at:date)
}
check(Set(sessions.map(\.id)).count == 4, "independent notification and activity sessions")
check(streams.map { $0.latest!.average! } == [10,11,12,13], "same wire event numbers stay in separate receivers")
streams[0].disconnect()
check(streams.dropFirst().allSatisfy { $0.fresh(at:date) }, "one disconnect preserves other receivers")
let n = sessions[2].observe([12,12,24],at:date.addingTimeInterval(5),continuous:true)
check(n == [.ready] && sessions[0].target == 10 && sessions[3].points.count == 1, "one arrival only updates its own session")
let badRoster = Data("{\"devices\":[{\"id\":\"\(ids[0])\",\"name\":\"a\"},{\"id\":\"\(ids[0])\",\"name\":\"b\"}]}".utf8)
check((try? DeviceRoster.validated(badRoster)) == nil, "reject duplicate stored identities")
print("Vinlumis four-device total: \(checks) checks PASS")
var parallelWork = WineSession(); parallelWork.start(at:date); parallelWork.decantStarted = date
parallelWork.endCooling()
check(!parallelWork.monitoring && parallelWork.decantStarted == date, "stop cooling preserves decant timer")
parallelWork.start(at:date); parallelWork.decantStarted = nil
check(parallelWork.monitoring, "stop decant leaves cooling enabled")
print("Vinlumis separate-work total: \(checks) checks PASS")

var extended = WineSession()
check(!extended.extendDecant(by: 30, at: date), "extension does not start a cancelled or absent timer")
extended.beginDecant(at: date, minutes: 120, temperatureTarget: 16)
extended.automaticStatus = true
extended.recognizedActivity = SensorActivity(decant: "confirmed", decantAt: date, decantSource: "user")
extended.wine = identified
extended.target = 13
let observationID = extended.id
let oldDeadline = extended.decantEnd!
check(extended.extendDecant(by: 30, at: date.addingTimeInterval(3600)) && extended.decantEnd == oldDeadline.addingTimeInterval(1800),
      "extension adds thirty minutes to the existing remaining time")
check(extended.decantStarted == date && extended.id == observationID && extended.wine == identified && extended.decantTarget == 16 && extended.target == 13,
      "extension preserves start, bottle identity and independent temperature targets")
check(extended.recognizedActivity?.hasConfirmedObservation(at: date) == true,
      "extension leaves the confirmed observation intact")
for _ in 0..<20 { _ = extended.extendDecant(by: 60, at: date.addingTimeInterval(3600)) }
check(extended.decantMinutes == 1350 && extended.decantEnd == oldDeadline.addingTimeInterval(21*3600-1800),
      "repeated extension has no eight hour limit")
let savedExtended = try JSONDecoder().decode(WineSession.self, from: JSONEncoder().encode(extended))
check(savedExtended.decantEnd == extended.decantEnd && savedExtended.id == observationID,
      "extended deadline survives saving and reopening")
let finishedAt = extended.decantEnd!.addingTimeInterval(7500)
check(extended.extendDecant(by: 30, at: finishedAt) && extended.decantEnd == finishedAt.addingTimeInterval(1800),
      "an overdue trial reminder continues for the full requested time from now")
check(extended.id == observationID && extended.recognizedActivity?.decantAt == date,
      "continuing after a reminder does not restart the bottle observation")
let beforeRejected = extended.decantEnd
check(!extended.extendDecant(by: -30, at: date) && !extended.extendDecant(by: 35, at: date) && extended.decantEnd == beforeRejected,
      "invalid increments do not shorten or alter the timer")
var otherDevice = WineSession(); otherDevice.beginDecant(at: date, minutes: 60, temperatureTarget: 15)
let otherDeadline = otherDevice.decantEnd
_ = extended.extendDecant(by: 30, at: finishedAt)
check(otherDevice.decantEnd == otherDeadline, "extension affects only the selected device")
extended.decantMinutes = Int.max-10
check(!extended.extendDecant(by: 30, at: date) && extended.decantMinutes == Int.max-10,
      "unrepresentable extension is rejected without integer overflow")
print("Vinlumis decant extension total: \(checks) checks PASS")

let identityWire = Data([1,2,0xac,0x27,0x6e,0xd3,0,0x60,4,3,2,1,0xa0,0x0f,1,0])
let identityPacket = try DeviceIdentityPacket(identityWire)
check(identityPacket.identity.name == "驭酒仪 02" && identityPacket.identity.hardwareID == "AC276ED30060", "firmware identity packet maps to stable device label")
check(identityPacket.remainingMS == 4000 && identityPacket.applied, "identify screen confirmation parsed")
let identifyRequest = IdentifyRequest(id: 0x01020304, hardwareID: "AC276ED30060")
check(identifyRequest.command == Data([1,4,3,2,1]), "identify command wire format")
check(identifyRequest.confirmed(by: identityPacket), "matching device and request confirms rendered screen")
check(!IdentifyRequest(id: 7, hardwareID: "AC276ED30060").confirmed(by: identityPacket), "old request cannot confirm new identify")
check(!IdentifyRequest(id: 0x01020304, hardwareID: "AC276ED2F714").confirmed(by: identityPacket), "other device cannot confirm identify")
var pendingIdentity = identityWire; pendingIdentity[14] = 0
check(!identifyRequest.confirmed(by: try DeviceIdentityPacket(pendingIdentity)), "write acceptance is not display confirmation")
var expiredIdentity = identityWire; expiredIdentity[12] = 0; expiredIdentity[13] = 0
check(!identifyRequest.confirmed(by: try DeviceIdentityPacket(expiredIdentity)), "expired display is not active")
for index in [0,1,14,15] {
    var invalidIdentity = identityWire; invalidIdentity[index] = 255
    check((try? DeviceIdentityPacket(invalidIdentity)) == nil, "reject invalid identity field \(index)")
}
check((try? DeviceIdentityPacket(identityWire.dropLast())) == nil, "reject truncated identity")
check(DeviceIdentity.fallbackName("V016ED2F714") == "驭酒仪 01", "discovery shows assigned number")
check(DeviceIdentity.fallbackName("V026ED30060") == "驭酒仪 02", "second discovery shows assigned number")
check(DeviceIdentity.fallbackName("I536ED2F714") == "驭酒仪 · F714", "legacy hardware name remains recognizable")
check(DeviceIdentity.fallbackName("设备 · ABCDEF") == "驭酒仪 · 待识别", "phone UUID suffix is not hardware identity")
check(!DeviceIdentity.validAdvertisement("V006ED30060") && !DeviceIdentity.validAdvertisement("V016ED2F714-extra"), "strict discovery identity format")
var numberedRoster = DeviceRoster()
_ = numberedRoster.add(RegisteredDevice(id: ids[0], name: "I536ED2F714"))
_ = numberedRoster.add(RegisteredDevice(id: ids[1], name: "I536ED30060"))
let firstIdentity = DeviceIdentity(number: 1, hardwareID: "AC276ED2F714")
check(numberedRoster.updateIdentity(firstIdentity, for: ids[0]), "persist encrypted identity for first device")
check(numberedRoster.updateIdentity(identityPacket.identity, for: ids[1]), "persist second device independently")
check(!numberedRoster.updateIdentity(identityPacket.identity, for: ids[0]), "cannot replace another hardware identity")
let restoredRoster = try DeviceRoster.validated(JSONEncoder().encode(numberedRoster))
check(restoredRoster.devices.map { $0.identity?.number } == [1,2], "numbers survive app restart")
let oldRoster = Data("{\"devices\":[{\"id\":\"\(ids[0])\",\"name\":\"设备 · ABCDEF\"}]}".utf8)
check(try DeviceRoster.validated(oldRoster).devices[0].identity == nil, "old roster migrates without deleting history")
check(numberedRoster.updateInstance(UUID().uuidString.lowercased(), for: "i53_ac276ed2f714"), "store per-account join instance with verified hardware identity")
let scopeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("vinlumis-scope-" + UUID().uuidString)
try FileManager.default.createDirectory(at: scopeDirectory, withIntermediateDirectories: true)
let scopeDefaults = UserDefaults(suiteName: "vinlumis-test-" + UUID().uuidString)!
let localScope = DeviceAccountStorage(directory: scopeDirectory, account: nil)
try JSONEncoder().encode(numberedRoster).write(to: localScope.rosterURL)
try Data("private wine".utf8).write(to: localScope.sessionURL(ids[0]))
let firstScope = DeviceAccountStorage(directory: scopeDirectory, account: "usr_alice")
let secondScope = DeviceAccountStorage(directory: scopeDirectory, account: "usr_bob")
try firstScope.importLegacyIfNeeded(defaults: scopeDefaults)
check(try DeviceRoster.validated(Data(contentsOf: firstScope.rosterURL)).devices.count == 2,
      "first account imports old local roster once")
check(try Data(contentsOf: firstScope.sessionURL(ids[0])) == Data("private wine".utf8),
      "first account retains its private wine session")
try secondScope.importLegacyIfNeeded(defaults: scopeDefaults)
check(!FileManager.default.fileExists(atPath: secondScope.rosterURL.path),
      "second account never inherits another account's local records")
let outbox = PendingDeviceRemovals(directory: scopeDirectory)
let queued = PendingDeviceRemoval(accountID: "usr_alice", hardwareID: "i53_ac276ed2f714", instanceID: UUID().uuidString.lowercased())
try outbox.add(queued)
check(PendingDeviceRemovals(directory: scopeDirectory).contains(accountID: "usr_alice", hardwareID: queued.hardwareID),
      "offline instance-scoped removal survives restart")
try outbox.remove(queued)
check(!outbox.contains(accountID: "usr_alice", hardwareID: queued.hardwareID),
      "acknowledged removal leaves no queued operation")
let unresolved = PendingDeviceRemoval(accountID: "usr_alice", hardwareID: queued.hardwareID,
                                      instanceID: nil, deletedAt: 1_000)
try outbox.add(unresolved)
check(PendingDeviceRemovals(directory: scopeDirectory).contains(accountID: "usr_alice", hardwareID: queued.hardwareID),
      "offline deletion remains hidden even before cloud instance is known")
check(unresolved.eligibleInstance(currentID: "old-instance", joinedAt: 900) == "old-instance" &&
      unresolved.eligibleInstance(currentID: "new-instance", joinedAt: 1_001) == nil &&
      unresolved.eligibleInstance(currentID: "unknown", joinedAt: nil) == nil,
      "unresolved deletion only retires enrollment predating the local delete")
try outbox.remove(unresolved)
try FileManager.default.removeItem(at: scopeDirectory)
print("Vinlumis identity total: \(checks) checks PASS")

let linkStart = Date(timeIntervalSince1970: 1000)
var monitoringIntent = BluetoothMonitoringIntent()
check(!monitoringIntent.requested, "new unverified device has no automatic subscription")
check(monitoringIntent.update(true) && monitoringIntent.requested, "verified local daily temperature requests a subscription")
check(!monitoringIntent.update(true) && monitoringIntent.requested, "routine cloud and timer refresh retains daily subscription")
monitoringIntent.disconnect()
for _ in 0..<30 { _ = monitoringIntent.update(true) }
check(!monitoringIntent.requested, "automatic refresh cannot undo explicit or identity-mismatch disconnect")
check(!monitoringIntent.update(false), "inactive refresh does not release disconnect suppression")
check(!monitoringIntent.update(true) && !monitoringIntent.requested, "later enabled refresh still respects disconnect")
check(monitoringIntent.requestConnection(userInitiated: true), "user reconnect clears intentional disconnect")
check(monitoringIntent.update(true) && monitoringIntent.requested, "explicit reconnect permits daily subscription again")
check(monitoringIntent.update(false) && !monitoringIntent.requested, "retired local model releases monitoring")
check(monitoringIntent.update(true) && monitoringIntent.requested, "ordinary monitoring toggle is distinct from explicit disconnect")
var incompleteSetupIntent = BluetoothMonitoringIntent()
check(incompleteSetupIntent.requestConnection(userInitiated: false), "first automatic identity setup may connect")
incompleteSetupIntent.disconnect()
var setupPollReconnected = false
for _ in 0..<30 {
    setupPollReconnected = incompleteSetupIntent.requestConnection(userInitiated: false) || setupPollReconnected
    _ = incompleteSetupIntent.update(true)
}
check(!setupPollReconnected && !incompleteSetupIntent.requested, "repeated cloud setup polls cannot reconnect after identity-mismatch disconnect")
check(!incompleteSetupIntent.allowsAutomaticConnection, "suspended setup row is excluded so other local devices can connect")
check(incompleteSetupIntent.requestConnection(userInitiated: true) && incompleteSetupIntent.allowsAutomaticConnection,
      "explicit setup retry restores eligibility for subsequent automatic recovery")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(59), readyAt: linkStart, confirmedAt: nil) == .none, "initial health grace")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(60), readyAt: linkStart, confirmedAt: nil) == .snapshot, "missing initial health requests snapshot")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(120), readyAt: linkStart, confirmedAt: nil) == .reconnect, "silent connection eventually reconnects")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(121), readyAt: linkStart, confirmedAt: nil) == .reconnect, "one-second-late wake still reconnects")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(300), readyAt: linkStart, confirmedAt: nil) == .reconnect, "long suspended wake does not lose reconnect")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(120), readyAt: linkStart, confirmedAt: linkStart.addingTimeInterval(100)) == .none, "unchanged temperature with fresh health stays connected")
check(LinkRecovery.action(now: linkStart.addingTimeInterval(120), readyAt: nil, confirmedAt: nil) == .none, "disconnected device not treated as stale stream")
let prior03 = linkStart.addingTimeInterval(-660)
var restored03 = StreamReceiver()
check(restored03.temperature(try TemperaturePacket(temp(1, 5000))), "03 received its old temperature packet")
check(restored03.health(try health(1, 1, 5000), at: prior03), "03 confirmed its old sample before disconnection")
restored03.transportDisconnected()
check(restored03.confirmedAt == prior03 && !restored03.fresh(at: linkStart), "03's previous timestamp survives a long disconnection as history")
let firstWatch = linkStart.addingTimeInterval(60)
let stalledWatch = linkStart.addingTimeInterval(120)
for seconds in [0.0, 1.32, 2, 4, 59.99] {
    let tick = linkStart.addingTimeInterval(seconds)
    check(LinkRecovery.action(now: tick, readyAt: linkStart, confirmedAt: restored03.confirmedAt) == .none &&
          LinkRecovery.nextCheck(now: tick, readyAt: linkStart, confirmedAt: restored03.confirmedAt, lastProbe: .distantPast) == firstWatch,
          "03's retained sample cannot cancel or busy-poll its new subscription")
}
check(LinkRecovery.action(now: firstWatch, readyAt: linkStart, confirmedAt: prior03) == .snapshot &&
      LinkRecovery.nextCheck(now: firstWatch, readyAt: linkStart, confirmedAt: prior03, lastProbe: firstWatch) == firstWatch.addingTimeInterval(20),
      "03's silent fresh subscription requests a snapshot at 60 seconds, then waits 20 seconds")
check(LinkRecovery.action(now: stalledWatch, readyAt: linkStart, confirmedAt: prior03) == .reconnect &&
      LinkRecovery.nextCheck(now: stalledWatch, readyAt: linkStart, confirmedAt: prior03, lastProbe: firstWatch) == stalledWatch,
      "03 still reconnects when the current subscription itself is silent for 120 seconds")
let next03 = linkStart.addingTimeInterval(3)
check(!restored03.health(try health(1, 1, 5000), at: next03) && restored03.confirmedAt == prior03,
      "a repeated health packet on reconnect cannot invent a fresh 03 sample")
check(restored03.health(try health(1, 2, 10000), at: next03) && restored03.confirmedAt == next03 && !restored03.continuity,
      "03 can accept fresh health even when its temperature is unchanged")
check(LinkRecovery.nextCheck(now: next03, readyAt: linkStart, confirmedAt: restored03.confirmedAt, lastProbe: .distantPast) == next03.addingTimeInterval(60) &&
      LinkRecovery.action(now: stalledWatch, readyAt: linkStart, confirmedAt: restored03.confirmedAt) == .snapshot,
      "a fresh post-reconnect 03 sample becomes the watchdog baseline")
check([0,1,2,3,4,50].map { LinkRecovery.delay(attempt: $0) } == [2,4,8,16,30,30], "retry backoff is bounded")
var diagnosticEvents = DiagnosticEvents()
for i in 0..<300 { diagnosticEvents.append("event=\(i)", at: linkStart) }
check(diagnosticEvents.entries.count == 240 && diagnosticEvents.entries.first?.event == "event=60", "diagnostic ring bounded")
check(try JSONDecoder().decode(DiagnosticEvents.self, from: JSONEncoder().encode(diagnosticEvents)).entries.count == 240, "diagnostics persist across launch")
print("Vinlumis recovery total: \(checks) checks PASS")

let decantNow = Date(timeIntervalSince1970: 10_000)
let decant01 = DecantActivityDevice(id: "01", name: "驭酒仪 01", code: "01", temperature: 16.2,
    arrow: "→", confirmedAt: decantNow, fresh: true, end: decantNow.addingTimeInterval(7200), finished: false,
    decantTarget: 16)
var decant02 = decant01
decant02.id = "02"; decant02.code = "02"; decant02.end = decantNow.addingTimeInterval(3600)
check(DecantActivityDevice.ordered([decant01, decant02]).map(\.id) == ["02", "01"], "earliest decant first")
check(decant01.currentTemperature(at: decantNow.addingTimeInterval(89)) == 16.2, "confirmed wine temperature shown")
check(decant01.decantTarget == 16, "decant activity keeps its independent temperature target")
check(decant01.currentTemperature(at: decantNow.addingTimeInterval(90)) == nil, "expired temperature hidden")
decant02.fresh = false
check(decant02.currentTemperature(at: decantNow) == nil && decant01.currentTemperature(at: decantNow) == 16.2, "one disconnected device does not hide the other")
check(!decant02.isFinished(at: decantNow), "disconnect leaves decant countdown running")
check(decant02.isFinished(at: decant02.end), "deadline switches to tasting suggestion")
check(DecantActivityDevice.nextRefresh([decant01, decant02], at: decantNow) == decantNow.addingTimeInterval(90), "temperature expiry is next stale deadline")
check(DecantActivityDevice.nextRefresh([decant02], at: decantNow) == decant02.end, "offline countdown retains deadline")
check(DecantActivityDevice.nextRefresh([], at: decantNow) == nil, "no removed timers left to refresh")
check(try JSONDecoder().decode([DecantActivityDevice].self, from: JSONEncoder().encode([decant01, decant02])) == [decant01, decant02], "fleet activity state round trip")
var longDecant = decant01; longDecant.end = decantNow.addingTimeInterval(72 * 3600)
check(!longDecant.isFinished(at: decantNow.addingTimeInterval(9 * 3600)), "countdown model has no eight hour limit")
print("Vinlumis decant activity total: \(checks) checks PASS")

var fleetCooling = FleetActivityDevice(id: "02", name: "驭酒仪 02", code: "02", temperature: 18.5,
    arrow: "↓", confirmedAt: decantNow, fresh: true, monitoring: true, target: 13, decantEnd: nil, finished: false)
fleetCooling.dataSource = "bluetooth"
var fleetDecant = fleetCooling
fleetDecant.id = "01"; fleetDecant.code = "01"; fleetDecant.decantEnd = decantNow.addingTimeInterval(4 * 3600)
check(fleetDecant.mode(at: decantNow) == .idle && fleetDecant.displayedTarget(at: decantNow) == nil, "timer and monitoring never establish work")
fleetCooling.activity = SensorActivity(cooling: "confirmed", coolingAt: decantNow, coolingUntil: decantNow.addingTimeInterval(90), decant: "none")
fleetDecant.activity = SensorActivity(cooling: "none", decant: "confirmed", decantAt: decantNow, decantUntil: decantNow.addingTimeInterval(960))
fleetDecant.decantTarget = 16
check(fleetDecant.displayedTarget(at: decantNow) == 16, "confirmed decant shows independent temperature target")
check(fleetCooling.mode(at: decantNow) == .idle && fleetCooling.displayedTarget(at: decantNow) == nil, "temperature descent alone never enables work or target")
check(fleetCooling.activity?.label(at: decantNow, temperatureFresh: true, gasFresh: true) == "日常监测 · 温度下降", "air cooling remains a quiet monitoring trend")
var fleetIdle = fleetCooling; fleetIdle.id = "03"; fleetIdle.code = "03"; fleetIdle.monitoring = false
var fleetOffline = fleetCooling; fleetOffline.id = "04"; fleetOffline.code = "04"; fleetOffline.fresh = false
let fleetRows = FleetActivityDevice.visibleRows([fleetOffline, fleetCooling, fleetIdle, fleetDecant], at: decantNow)
check(fleetRows.map(\.id) == ["01", "02", "03"], "inactive roster entries do not occupy a live activity")
check(FleetActivityDevice.visibleRows([fleetIdle], at: decantNow).count == 1, "live idle collection remains visible")
check(FleetActivityDevice.visibleRows([fleetCooling, fleetIdle], at: decantNow).count == 2, "stop one timer keeps other device visible")
check(fleetOffline.currentTemperature(at: decantNow) == nil && fleetDecant.currentTemperature(at: decantNow) == 18.5, "shared card independently hides offline temperature")
check(fleetDecant.decantDevice?.end == fleetDecant.decantEnd, "shared card preserves original countdown end")
check(FleetActivityDevice.nextRefresh(fleetRows, at: decantNow) == decantNow.addingTimeInterval(90), "mixed card tracks earliest data expiry")
check(try JSONDecoder().decode([FleetActivityDevice].self, from: JSONEncoder().encode(fleetRows)) == fleetRows, "mixed activity state round trip")
check(try JSONEncoder().encode(fleetRows).count < 3500, "four device payload leaves room in ActivityKit state")
fleetDecant.decantEnd = nil
check(fleetDecant.mode(at: decantNow) == .decant, "canceling timer does not end sensor observation")
print("Vinlumis unified activity total: \(checks) checks PASS")
fleetDecant.prefersDecantPresentation = true
check(fleetDecant.mode(at: decantNow.addingTimeInterval(961)) == .idle, "expired evidence hides working status regardless of preference")
fleetIdle.prefersDecantPresentation = true
check(FleetActivityDevice.visibleRows([fleetIdle], at: decantNow).count == 1, "legacy presentation preference cannot hide daily monitoring")
print("Vinlumis presentation total: \(checks) checks PASS")

let cloudDate = Date(timeIntervalSince1970: 1_800_000_000)
var cloudDevice = HermesSnapshot.Device(deviceID: "i53_ac276ed2f714", code: "01", values: [15, 17, 25],
    confirmedAt: cloudDate.addingTimeInterval(-300), validUntil: cloudDate.addingTimeInterval(660), arrow: "↓", gas: nil)
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: true, bleFresh: true, bleSampledAt: cloudDate.addingTimeInterval(-10), at: cloudDate) == .bluetooth, "newer BLE wins over older cloud within upload validity")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: false, bleFresh: true, bleSampledAt: cloudDate, at: cloudDate) == .bluetooth, "unreachable Hermes falls back to BLE")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: true, bleFresh: true, bleSampledAt: cloudDate.addingTimeInterval(660), at: cloudDate.addingTimeInterval(660)) == .bluetooth, "expired cloud falls back at exact expiry")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: false, bleFresh: false, bleSampledAt: nil, at: cloudDate) == .hermes, "temporary network failure retains the authorized cloud sample within its original deadline")
check(DataSourcePolicy.select(cloud: nil, reachable: false, bleFresh: false, bleSampledAt: nil, at: cloudDate) == .unavailable, "cleared or revoked cloud cannot be retained")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: false, bleFresh: false, bleSampledAt: nil, at: cloudDate.addingTimeInterval(660)) == .unavailable, "cached cloud expires without extending its original capture time")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: true, bleFresh: true, bleSampledAt: cloudDate.addingTimeInterval(1), at: cloudDate) == .hermes, "future BLE timestamp cannot override cloud")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: true, bleFresh: true, bleSampledAt: cloudDate.addingTimeInterval(-90), at: cloudDate) == .hermes, "expired BLE cannot override cloud")
var newerCloud = cloudDevice
newerCloud.confirmedAt = cloudDate.addingTimeInterval(-5); newerCloud.validUntil = cloudDate.addingTimeInterval(955)
check(DataSourcePolicy.select(cloud: newerCloud, reachable: true, bleFresh: true, bleSampledAt: cloudDate.addingTimeInterval(-10), at: cloudDate) == .bluetooth, "valid BLE always owns nearby temperature")
check(!DataSourcePolicy.prefersReceiver(receiverAt: cloudDate.addingTimeInterval(-30), receiverFresh: true, broadcastAt: cloudDate, broadcastFresh: true), "newer broadcast wins over a still fresh connection sample")
check(DataSourcePolicy.prefersReceiver(receiverAt: cloudDate, receiverFresh: true, broadcastAt: cloudDate.addingTimeInterval(-10), broadcastFresh: true), "newer connection sample wins over broadcast")
check(DataSourcePolicy.maintainsRemoteActivity(hasPushToken: true, deviceCount: 2), "continuous observation remains subscribed without countdown or reminder")
check(!DataSourcePolicy.maintainsRemoteActivity(hasPushToken: false, deviceCount: 2), "ended activity stops remote subscription")
check(!DataSourcePolicy.maintainsRemoteActivity(hasPushToken: true, deviceCount: 0), "empty roster stops remote subscription")
cloudDevice.values[0] = nil
check(!cloudDevice.fresh(at: cloudDate), "invalid cloud probe cannot take priority")
cloudDevice.values[0] = 15; cloudDevice.confirmedAt = cloudDate.addingTimeInterval(1)
check(!cloudDevice.fresh(at: cloudDate), "future server measurement rejected")
cloudDevice.confirmedAt = cloudDate.addingTimeInterval(-300)
cloudDevice.validUntil = cloudDate.addingTimeInterval(7200)
check(!cloudDevice.fresh(at: cloudDate), "server cannot extend stale samples indefinitely")
var cloudRow = fleetDecant
cloudRow.confirmedAt = cloudDate.addingTimeInterval(-300); cloudRow.validUntil = cloudDate.addingTimeInterval(660)
check(cloudRow.currentTemperature(at: cloudDate) != nil, "cloud batch not mistaken for expired 90 second BLE reading")
check(cloudRow.currentTemperature(at: cloudDate.addingTimeInterval(660)) == nil, "cloud UI expires by original capture time")
let gas = GasTrend(points: [.init(at: cloudDate.addingTimeInterval(-900), value: 0), .init(at: cloudDate.addingTimeInterval(-600), value: 8), .init(at: cloudDate.addingTimeInterval(-300), value: 15)], status: "rising", validUntil: cloudDate.addingTimeInterval(660))
check(gas.visiblePoints(at: cloudDate).count == 3 && gas.label(at: cloudDate) == "缓慢上升", "decant trend uses measured sensor response")
check(gas.visiblePoints(at: cloudDate.addingTimeInterval(660)).isEmpty && gas.label(at: cloudDate.addingTimeInterval(660)) == "待更新", "expired gas line is hidden while timer continues")
cloudRow.gas = gas
cloudRow.decantEnd = cloudDate.addingTimeInterval(3600)
check(cloudRow.decantDevice?.gas == gas, "single device layout retains gas trend")
check(try JSONDecoder().decode(FleetActivityDevice.self, from: JSONEncoder().encode(cloudRow)) == cloudRow, "extended push content Codable round trip")
var referenceRow = cloudRow
referenceRow.comparisonRole = "ambient_reference"
check(referenceRow.mode(at: cloudDate) == .idle && referenceRow.label(at: cloudDate) == "环境对比", "legacy environment role provides the initial purpose")
check(referenceRow.displayedTarget(at: cloudDate) == nil && referenceRow.decantDevice?.end == referenceRow.decantEnd, "environment preserves an existing explicit tasting reminder")
check(referenceRow.currentTemperature(at: cloudDate) == cloudRow.currentTemperature(at: cloudDate), "environment retains current temperature")
check(referenceRow.activity == cloudRow.activity, "role presentation preserves original observation evidence")
print("Vinlumis Hermes and gas trend total: \(checks) checks PASS")
let airGas = GasTrend(points: [], status: "air", validUntil: cloudDate.addingTimeInterval(960))
check(airGas.label(at: cloudDate) == "空气监测" && airGas.visiblePoints(at: cloudDate).isEmpty, "capped air retains fresh sensor activity without invented quantitative aroma trend")
check(airGas.label(at: cloudDate.addingTimeInterval(961)) == "待更新", "air evidence expires independently")

struct ActivityFixture: Decodable {
    struct Point: Decodable { var at: Double; var values: [Double?]; var segment: String }
    var name: String; var expected: String; var points: [Point]; var now: Double
}
let activityFixtures = try JSONDecoder().decode([ActivityFixture].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
for fixture in activityFixtures {
    let points = fixture.points.map { SensorActivity.Point(at: Date(timeIntervalSince1970: $0.at), values: $0.values, segment: $0.segment) }
    let detected = SensorActivity.coolingEvidence(points, at: Date(timeIntervalSince1970: fixture.now), lifetime: 960)
    check(detected.cooling == fixture.expected, "shared cooling fixture: \(fixture.name)")
}
var evidence = SensorActivity(cooling: "none", decant: "none", decantUntil: cloudDate.addingTimeInterval(960))
check(evidence.label(at: cloudDate, temperatureFresh: true, gasFresh: true) == "日常监测", "idle is sampling, not an unstarted mode")
evidence.decant = "identifying"
check(evidence.label(at: cloudDate, temperatureFresh: true, gasFresh: true) == "正在识别状态", "provisional evidence is not confirmed work")
evidence.decant = "confirmed"; evidence.decantAt = cloudDate.addingTimeInterval(-1800)
evidence.cooling = "confirmed"; evidence.coolingAt = cloudDate.addingTimeInterval(-180); evidence.coolingUntil = cloudDate.addingTimeInterval(90)
check(evidence.label(at: cloudDate, temperatureFresh: true, gasFresh: true) == "醒酒观察中 · 正在降温", "independent activities can overlap")
check(evidence.label(at: cloudDate.addingTimeInterval(961), temperatureFresh: true, gasFresh: false) == "状态待确认", "fresh temperature does not renew decant evidence")
check(evidence.label(at: cloudDate.addingTimeInterval(961), temperatureFresh: false, gasFresh: false) == "数据待更新", "offline is not physical completion")
var automaticSession = WineSession()
automaticSession.automaticStatus = true; automaticSession.monitoring = true
automaticSession.decantStarted = cloudDate.addingTimeInterval(-7200)
automaticSession.configureReminder(target: 16, enabled: true)
automaticSession.recognizedActivity = evidence
check(automaticSession.temperatureTarget(at: cloudDate) == 16, "target remains enabled after reminder timer ends while observing")
automaticSession.recognizedActivity = SensorActivity(cooling: "none", decant: "none")
check(automaticSession.temperatureTarget(at: cloudDate) == 16, "explicit reminder works without aroma classification")
automaticSession.recognizedActivity = evidence
automaticSession.configureReminder(target: 16, enabled: false)
check(automaticSession.temperatureTarget(at: cloudDate) == nil, "notification opt out leaves detection independent")
let unknownEvidence = try JSONDecoder().decode(SensorActivity.self, from: Data("{}".utf8))
check(!unknownEvidence.isDecanting(at: cloudDate), "missing server fields never establish activity")
print("Vinlumis automatic activity total: \(checks) checks PASS")

var userState = evidence
userState.decantSource = "user"
let later = cloudDate.addingTimeInterval(86400)
check(userState.label(at: later, temperatureFresh: false, gasFresh: false) == "醒酒中", "user work persists without fresh sensor evidence")
cloudRow.activity = userState; cloudRow.fresh = false
check(cloudRow.mode(at: later) == .decant && cloudRow.currentTemperature(at: later) == nil, "offline widget keeps decant mode without fabricating temperature")
check(!userState.isCooling(at: later), "stale temperature cannot establish current cooling")
check(gas.presentationLabel(at: later, observing: true) == "上次：缓慢上升" && gas.historicalPoints(at: later).count == 3, "historical response retained with past-tense label")
check(gas.sampleDate == cloudDate.addingTimeInterval(-300), "historical chart uses actual sample time")
check(try JSONDecoder().decode(SensorActivity.self, from: JSONEncoder().encode(userState)).hasConfirmedObservation(at: later), "confirmed state survives persisted and APNs coding")

var reviewed = ClientWineRecord(deviceID: "i53_test", wine: WineIdentity(producer: "Test"),
    source: "label_photo_model_candidate", onset: date, owner: "alice")
check(reviewed.pending && reviewed.confirmedAt == nil, "OCR review queues wine but cannot start decanting")
let restoredReview = try JSONDecoder().decode(ClientWineRecord.self, from: JSONEncoder().encode(reviewed))
check(restoredReview == reviewed && restoredReview.pending, "unsent wine survives restart")
reviewed.confirm(at: date.addingTimeInterval(20))
check(ClientWineRecord.applying([reviewed], to: SensorActivity(), deviceID: "i53_test", userID: "alice", at: later).isDecanting(at: later), "persisted confirmation restores offline work")
check(!ClientWineRecord.applying([reviewed], to: SensorActivity(), deviceID: "i53_test", userID: "bob", at: later).isDecanting(at: later), "other account confirmation excluded")
check(!ClientWineRecord.applying([reviewed], to: SensorActivity(), deviceID: "another_device", userID: "alice", at: later).isDecanting(at: later), "other device confirmation excluded")
var endedReview = reviewed; endedReview.end(at: later.addingTimeInterval(-1))
check(!ClientWineRecord.applying([endedReview], to: userState, deviceID: "i53_test", userID: "alice", at: later).isDecanting(at: later), "explicit end overrides cached active state")
check(reviewed.onset == date.addingTimeInterval(20) && reviewed.revision == 2, "field confirmation records actual confirmation time")
reviewed.acknowledge(revision: 1, userID: "alice")
check(reviewed.pending, "old in-flight ack cannot clear a new revision")
reviewed.acknowledge(revision: 2, userID: "bob")
check(reviewed.pending, "another account cannot acknowledge pending wine")
reviewed.acknowledge(revision: 2, userID: "alice")
check(!reviewed.pending, "matching server ack settles outbox")
reviewed.end(at: date.addingTimeInterval(30))
reviewed.confirm(at: date.addingTimeInterval(40))
check(reviewed.revision == 3 && reviewed.endedAt == date.addingTimeInterval(30), "ended bottle cannot be reopened by retry")
let mobileRecordJSON = """
{"queriedAt":1800000000,"remotePushConfigured":true,"userID":"alice","devices":[{"deviceID":"i53_test","code":"01","values":[13,13,25],"arrow":"→","wineRecords":[{"recordID":"example","revision":1,"deviceID":"i53_test","source":"manual","onset":1799999000,"wine":{"producer":"Test","wineName":"Wine","vintage":"2023","appellation":"","region":"","country":"","source":"manual"}}]}]}
"""
let wireDecoder = JSONDecoder(); wireDecoder.dateDecodingStrategy = .secondsSince1970
let wireSnapshot = try wireDecoder.decode(HermesSnapshot.self, from: Data(mobileRecordJSON.utf8))
check(wireSnapshot.devices[0].wineRecords?.first?.wine.producer == "Test", "cloud reviewed-wine wire contract")
print("Vinlumis wine sync total: \(checks) checks PASS")

// Bottle history uses its own canonical gas metric and actual capture bounds.
let historyRecord = ClientWineRecord(recordID: "history-1", deviceID: "device-1", wine: WineIdentity(), source: "manual", onset: date, owner: "alice")
func hp(_ start: Double, _ end: Double, _ value: Double, _ segment: String = "reference-a:1") -> ObservationHistory.Point {
    .init(start: date.addingTimeInterval(start), at: date.addingTimeInterval(end), value: value, segment: segment, isolated: false)
}
let history = ObservationHistory(userID: "alice", deviceID: "device-1", observationID: "history-1", revision: 1,
    onset: date, queriedAt: date.addingTimeInterval(2000), metric: ObservationHistory.supportedMetric,
    referenceID: "reference-a", status: "available", points: [hp(300,590,3),hp(0,290,1),hp(1200,1490,9,"reference-a:2"),hp(0,290,1)],
    gaps: [.init(start: date.addingTimeInterval(590), end: date.addingTimeInterval(1200))],
    sourceWindowHours: 72, truncated: false)
check(history.matches(historyRecord, userID: "alice"), "history scope matches owner device and bottle")
check(!history.matches(historyRecord, userID: "bob"), "history cache hides another account")
check(history.validPoints.count == 3 && history.validPoints[0].value == 1, "late uploads sorted and duplicate capture removed")
check(history.point(at: date.addingTimeInterval(900)) == nil, "gap selection does not snap to a distant sample")
check(history.point(at: date.addingTimeInterval(150))?.value == 1, "capture interval selects measured response")
check(history.smoothed.map(\.value) == [1,2,9], "smoothing never crosses a segment or missing interval")
var wrongMetric = history; wrongMetric.metric = "temperature_c"
check(wrongMetric.validPoints.isEmpty, "temperature can never enter the main gas chart")
var revised = history; revised.revision = 2; revised.queriedAt = date.addingTimeInterval(2500)
revised.points = [hp(1200,1490,8,"reference-b:2"),hp(1500,1790,10,"reference-b:2")]
let mergedHistory = history.merging(revised)
check(mergedHistory.validPoints.count == 4, "retains earlier fragments when current window advances")
check(mergedHistory.validPoints[2].value == 8, "recomputed response replaces same capture instead of duplicating it")
check(mergedHistory.validPoints[1].segment != mergedHistory.validPoints[2].segment, "reference change remains disconnected")
var unavailable = revised; unavailable.points = []; unavailable.status = "pending"
check(history.merging(unavailable).validPoints.count == 3, "analysis delay retains received fragments")
var anotherBottle = revised; anotherBottle.observationID = "history-2"
check(history.merging(anotherBottle) == history, "new bottle response cannot contaminate cached history")
var anotherAccount = revised; anotherAccount.userID = "bob"
check(history.merging(anotherAccount) == history, "late account response rejected")
check(revised.merging(history) == revised, "older revision cannot roll history back")
check(try JSONDecoder().decode(ObservationHistory.self, from: JSONEncoder().encode(history)) == history,
      "history survives offline persistence")
print("Vinlumis observation history total: \(checks) checks PASS")
var editedObservation = historyRecord
editedObservation.confirm(at: date)
let confirmedRecord = editedObservation
editedObservation.updateWine(WineIdentity(producer: "New label", observedStart: date.addingTimeInterval(999)))
check(editedObservation.recordID == confirmedRecord.recordID && editedObservation.onset == date && editedObservation.confirmedAt == date,
      "label edit preserves the confirmed bottle identity and start")
check(editedObservation.wine.observedStart == date && editedObservation.revision == confirmedRecord.revision+1,
      "late photo only updates metadata revision")
editedObservation.end(at: date.addingTimeInterval(3600))
let endedRecord = editedObservation
editedObservation.updateWine(WineIdentity(producer: "Another bottle"))
check(editedObservation == endedRecord, "finished bottle cannot be silently replaced by label edit")
print("Vinlumis redesigned detail total: \(checks) checks PASS")
var simultaneous = history
simultaneous.points.append(hp(0,290,8,"independent-step-reference"))
check(simultaneous.validPoints.count == history.validPoints.count+1, "same timestamp from another reference must not disappear")
let rawPage = DeviceRecordsPage(userID: historyRecord.owner!, deviceID: historyRecord.deviceID,
    observationID: historyRecord.recordID, revision: historyRecord.revision, kind: "samples", items: [], nextCursor: "next", queriedAt: date)
check(rawPage.matches(historyRecord, owner: historyRecord.owner!), "device log matches the authorized record")
check(!rawPage.matches(historyRecord, owner: "different-owner"), "device log rejects stale account responses")
print("Vinlumis retained records total: \(checks) checks PASS")

// The mobile chart must receive the very same timeline, including incomplete data,
// that the website uses; account/device projection is the only selection here.
let webInput = Data("""
{"source":"Hermes PostgreSQL","generated_at_ms":1789280000000,"devices":[
 {"device_id":"device-1","number":"01","activity_timeline":{"points":[
  {"start_ms":1,"end_ms":2,"response":0.56,"identity":["boot",45]},
  {"start_ms":10,"end_ms":11,"response":null,"blocked":true},
  {"start_ms":20,"end_ms":21,"response":0.59,"identity":["boot",46]}]}},
 {"device_id":"device-2","number":"02","activity_timeline":{"points":[{"secret":"other-device"}]}}
]}
""".utf8)
let webTrend = try WebTrendSnapshot.project(webInput, owner: "alice", deviceID: "device-1")
let projectedPoints = try JSONSerialization.jsonObject(with: webTrend.points) as! [[String: Any]]
check(projectedPoints.count == 3 && projectedPoints[1]["response"] is NSNull,
      "web timeline preserves null points and separated boot fragments without extra filtering")
check(webTrend.generatedAt == 1789280000000 && webTrend.number == "01",
      "web chart uses server time in milliseconds and matching device number")
check(!String(decoding: webTrend.points, as: UTF8.self).contains("other-device"),
      "selected chart cache excludes other devices")
check(webTrend.matches(owner: "alice", deviceID: "device-1") && !webTrend.matches(owner: "bob", deviceID: "device-1") && !webTrend.matches(owner: "alice", deviceID: "device-2"),
      "web trend cache remains account and device isolated")
check(try JSONDecoder().decode(WebTrendSnapshot.self, from: JSONEncoder().encode(webTrend)) == webTrend,
      "full web timeline survives offline cache roundtrip")
check((try? WebTrendSnapshot.project(webInput, owner: "alice", deviceID: "missing")) == nil,
      "absent device cannot silently select another chart")
let wrongWebSource = Data(String(decoding: webInput, as: UTF8.self).replacingOccurrences(of: "Hermes PostgreSQL", with: "simulator").utf8)
check((try? WebTrendSnapshot.project(wrongWebSource, owner: "alice", deviceID: "device-1")) == nil,
      "unknown snapshot source cannot replace authenticated history")
check(WebTrendSnapshot.hours == [2,4,6,8,10,12,24], "phone range choices match website two through twenty-four hours")
print("Vinlumis web trend total: \(checks) checks PASS")

let shareID = "30000000-0000-0000-0000-000000000046"
let sharedInput = Data("""
{"viewerID":"bob","observation":{"id":"30000000-0000-0000-0000-000000000046","revision":1,
"ownerName":"Alice","title":"示例酒款","deviceName":"驭酒仪 01","onset":100,"endedAt":null,
"status":"decanting","permissions":{"readOnly":true,"allowDownload":false,"allowControl":false},
"ownershipNotice":"数据归所有者所有 · 仅供观察 · 不可下载"},
"generatedAt":1000000,"leaseSeconds":20,"lastSampleAt":999,
"points":[{"start_ms":100000,"time_ms":150000,"end_ms":200000,"gas_response_log10":0.5},
{"start_ms":300000,"time_ms":350000,"end_ms":400000,"gas_response_log10":null}]}
""".utf8)
let shared = try SharedObservationDetail.decode(sharedInput, viewerID: "bob", shareID: shareID, receivedAt: date)
check(shared.observation.ownerName == "Alice" && shared.observation.statusLabel == "醒酒中", "sharing attributes data to its owner")
check(shared.observation.permissions.observationOnly, "shared views cannot acquire download or control permission")
check(shared.isVisible(viewerID: "bob", at: date.addingTimeInterval(19)), "shared data visible within permission lease")
check(!shared.isVisible(viewerID: "bob", at: date.addingTimeInterval(20)), "shared cached data hides when permission lease expires")
check(!shared.isVisible(viewerID: "alice", at: date), "account change clears shared view even if new account is owner")
check((try? SharedObservationDetail.decode(sharedInput, viewerID: "alice", shareID: shareID)) == nil, "late previous-account responses are rejected")
check((try? SharedObservationDetail.decode(sharedInput, viewerID: "bob", shareID: UUID().uuidString)) == nil, "wrong shared process cannot replace a chart")
let withExport = Data(String(decoding: sharedInput, as: UTF8.self).replacingOccurrences(of: "\"allowDownload\":false", with: "\"allowDownload\":true").utf8)
check((try? SharedObservationDetail.decode(withExport, viewerID: "bob", shareID: shareID)) == nil, "download-capable payload fails read-only contract")
let longLease = Data(String(decoding: sharedInput, as: UTF8.self).replacingOccurrences(of: "\"leaseSeconds\":20", with: "\"leaseSeconds\":200").utf8)
check((try? SharedObservationDetail.decode(longLease, viewerID: "bob", shareID: shareID)) == nil, "server cannot leave shared view open beyond local lease maximum")
let sharedPoints = try JSONSerialization.jsonObject(with: shared.trend.points) as! [[String: Any]]
check(sharedPoints.count == 2 && sharedPoints[1]["gas_response_log10"] is NSNull, "shared fragments and null markers survive chart projection")
check(shared.trend.deviceID == shareID && shared.trend.owner == "bob", "shared chart identity is grant scoped not a private device ID")
print("Vinlumis sharing total: \(checks) checks PASS")

let deviceInput = Data("""
{"viewerID":"bob","device":{"id":"30000000-0000-0000-0000-000000000048","revision":1,
"ownerName":"Alice","deviceName":"驭酒仪 01","available":true,"selected":true,"isOwner":false,
"stateLabel":"控温中","temperature":13.2,"confirmedAt":900,"observationStarted":null,
"permissions":{"readOnly":true,"allowDownload":false,"allowControl":false},"ownershipNotice":"不可下载"},
"generatedAt":1000000,"leaseSeconds":20,"lastSampleAt":999,"periods":[
{"id":"period-1","start":100,"end":200,"label":"日常观察"},
{"id":"period-2","start":200,"end":null,"label":"醒酒观察","title":"第二瓶"}],
"points":[{"time_ms":150000,"state":"air","gas_response_log10":0.5},
{"time_ms":250000,"state":"cooling","gas_response_log10":null},
{"time_ms":350000,"state":"decant","gas_response_log10":0.6}]}
""".utf8)
let sharedDeviceID = "30000000-0000-0000-0000-000000000048"
let sharedDevice = try SharedDeviceDetail.decode(deviceInput, viewerID: "bob", shareID: sharedDeviceID, receivedAt: date)
check(sharedDevice.device.stateLabel == "控温中" && sharedDevice.device.observationStarted == nil, "whole device sharing needs no decant confirmation")
let devicePoints = try JSONSerialization.jsonObject(with: sharedDevice.trend.points) as! [[String:Any]]
check(devicePoints.count == 3 && devicePoints[1]["gas_response_log10"] is NSNull, "all device states and partial points remain visible")
check(sharedDevice.periods.count == 2 && sharedDevice.periods[1].end == nil, "multiple past and ongoing observations survive decoding")
check(sharedDevice.isVisible(viewerID: "bob", at: date.addingTimeInterval(19)) && !sharedDevice.isVisible(viewerID: "bob", at: date.addingTimeInterval(20)), "device sharing expires at the permission lease boundary")
check(!sharedDevice.isVisible(viewerID: "alice", at: date), "shared device view cannot survive account switch")
check((try? SharedDeviceDetail.decode(deviceInput, viewerID: "alice", shareID: sharedDeviceID)) == nil, "late shared device response rejected for another viewer")
check((try? SharedDeviceDetail.decode(deviceInput, viewerID: "bob", shareID: shareID)) == nil, "device grant cannot replace another device")
let illegalDevice = Data(String(decoding: deviceInput, as: UTF8.self).replacingOccurrences(of: "\"allowControl\":false", with: "\"allowControl\":true").utf8)
check((try? SharedDeviceDetail.decode(illegalDevice, viewerID: "bob", shareID: sharedDeviceID)) == nil, "viewer never accepts device control permission")
let hiddenDevice = sharedDevice.device.hidden()
check(hiddenDevice.selected && hiddenDevice.id == sharedDeviceID && hiddenDevice.ownerName.isEmpty && hiddenDevice.temperature == nil && hiddenDevice.observationStarted == nil, "offline placeholder keeps selection without cached private content")
var deviceObject = try JSONSerialization.jsonObject(with: deviceInput) as! [String:Any]
var deviceList: [String:Any] = ["viewerID":"bob", "devices":[deviceObject["device"]!], "leaseSeconds":20]
let deviceCatalog = try SharedDeviceCatalog.decode(JSONSerialization.data(withJSONObject: deviceList), viewerID: "bob", receivedAt: date)
check(deviceCatalog.devices.count == 1 && deviceCatalog.devices[0].selected, "account selection drives My Devices")
deviceList["devices"] = [deviceObject["device"]!, deviceObject["device"]!]
check((try? SharedDeviceCatalog.decode(JSONSerialization.data(withJSONObject: deviceList), viewerID: "bob")) == nil, "duplicate device grants cannot create duplicate list rows")
deviceList["devices"] = [deviceObject["device"]!]; deviceList["leaseSeconds"] = 21
check((try? SharedDeviceCatalog.decode(JSONSerialization.data(withJSONObject: deviceList), viewerID: "bob")) == nil, "catalog also bounds permission lease")
check(DeviceShortName.valid("01") && DeviceShortName.valid("A7b9C3d8"), "public and personal names accept 2-digit defaults and 8 ASCII letters or digits")
check(!DeviceShortName.valid("") && !DeviceShortName.valid("123456789") && !DeviceShortName.valid("酒01") && !DeviceShortName.valid("AB 12"), "short names reject empty, overlong, Unicode, and whitespace")
let namedCatalogData = try JSONSerialization.data(withJSONObject: [
    "source": "Hermes PostgreSQL", "generated_at_ms": 1_000_000.0,
    "devices": [["device_id": "i53_010203040506", "number": "01", "personal_name": "WineA"]]
])
let namedCatalog = try StatisticsDeviceCatalog.decode(namedCatalogData, viewerID: "alice", receivedAt: date)
check(namedCatalog.devices.first?.name == "驭酒仪 WineA", "account personal name appears on cloud-only iPhone device")
let badNameData = Data(String(decoding: namedCatalogData, as: UTF8.self)
    .replacingOccurrences(of: "WineA", with: "Wine A").utf8)
check(try StatisticsDeviceCatalog.decode(badNameData, viewerID: "alice").devices.first?.name == "驭酒仪 01",
      "invalid remote alias cannot enter the device selector")
let copiesData = try JSONSerialization.data(withJSONObject: [
    "source": "Hermes PostgreSQL", "generated_at_ms": 1_000_000.0,
    "devices": [
        ["device_id": "i53_010203040506", "number": "01"],
        ["device_id": "i53_010203040507", "number": "01"]
    ]
])
let copies = try StatisticsDeviceCatalog.decode(copiesData, viewerID: "alice")
check(copies.devices.map(\.name) == ["驭酒仪 01", "驭酒仪 01 · 副本2"],
      "duplicate default nicknames remain distinct without changing hardware name length")
let broadcastBytes = Data([0xff,0xff,5,1,1,2,3,4,5,6,0xdd,0xcc,0xbb,0xaa,
                           0x78,0x56,0x34,0x12,0xf0,0xff,0xff,0xff,0,0,0,0x80])
let broadcast = BroadcastFrame(broadcastBytes)
check(broadcast?.hardwareID == "010203040506" && broadcast?.bootID == 0xaabbccdd &&
      broadcast?.sequence == 0x12345678 &&
      broadcast?.sampledMS == 0xfffffff0 && broadcast?.valueA == 0 && broadcast?.valueB == nil,
      "broadcast preserves full identity and distinguishes zero from invalid probe")
check(BroadcastFrame(Data(broadcastBytes.dropLast())) == nil &&
      BroadcastFrame(Data([0xff,0xff,2] + Array(broadcastBytes.dropFirst(3)))) == nil,
      "truncated and legacy frames cannot masquerade as version 5 readings")
var broadcastReceiver = BroadcastReceiver()
check(broadcastReceiver.accept(broadcast!, at: date) && broadcastReceiver.average == nil &&
      broadcastReceiver.fresh(at: date.addingTimeInterval(1)),
      "one valid probe remains visible without fabricating wine temperature")
let bothProbes = BroadcastFrame(Data(Array(broadcastBytes.dropLast(2)) + [0xd2,0x04]))!
check(broadcastReceiver.accept(bothProbes, at: date) && abs((broadcastReceiver.average ?? 0) - 6.17) < 0.000001,
      "two matching probe values can form wine temperature, including zero")
check(!broadcastReceiver.accept(bothProbes, at: date.addingTimeInterval(80)) &&
      !broadcastReceiver.fresh(at: date.addingTimeInterval(91)),
      "repeated advertisement is not a new sample or a freshness extension")
let oldFrame = BroadcastFrame(Data([0xff,0xff,5,1,1,2,3,4,5,6,0xdd,0xcc,0xbb,0xaa,
                                    0x77,0x56,0x34,0x12] + Array(broadcastBytes[18...])))!
check(!broadcastReceiver.accept(oldFrame, at: date.addingTimeInterval(92)), "out of order sample cannot replace newest sequence")
let rebooted = BroadcastFrame(Data([0xff,0xff,5,1,1,2,3,4,5,6,0x31,0x41,0x59,0x26,
                                    1,0,0,0,0x20,0x03,0,0,0x10,0x27,0x20,0x27]))!
check(broadcastReceiver.accept(rebooted, at: date.addingTimeInterval(93)) &&
      broadcastReceiver.bootID == rebooted.bootID && broadcastReceiver.sequence == 1 &&
      !broadcastReceiver.accept(bothProbes, at: date.addingTimeInterval(94)),
      "new device boot accepts restarted sequence and rejects late frames from retired boot")
let ambientOnly = BroadcastFrame(Data([0xff,0xff,5,2] + Array(broadcastBytes[4..<22]) +
                                      [0xfc,0x08,0,0x80]))!
var partialReceiver = BroadcastReceiver()
check(partialReceiver.accept(ambientOnly, at: date) && partialReceiver.fresh(at: date) &&
      partialReceiver.values[2] == 23 && partialReceiver.average == nil,
      "room temperature remains visible when wine probes are absent")
print("Vinlumis device sharing total: \(checks) checks PASS")

let operationChallenge = DeviceOperationChallenge(Data([1,1,2,3,4,5,6,9] + Array(repeating: 0, count: 15)))!
check(operationChallenge.hardwareID == "i53_010203040506" && operationChallenge.nonceHex == "09" + String(repeating: "00", count: 15),
      "operation challenge is bound to full hardware identity")
check(DeviceOperationChallenge(Data(repeating: 0, count: 23)) == nil, "zero operation nonce is not a grant challenge")
let accessInstance = "00112233-4455-6677-8899-aabbccddeeff"
let resumeAccess = DeviceOperationChallenge.resume(instanceID: accessInstance)!
check(resumeAccess.count == 17 && Array(resumeAccess[1...]) == [0,17,34,51,68,85,102,119,136,153,170,187,204,221,238,255],
      "resume command preserves canonical UUID byte order")
var accessGrant = [UInt8](repeating: 0, count: 228)
accessGrant[0] = 1; accessGrant.replaceSubrange(1..<7, with: [1,2,3,4,5,6])
accessGrant[7] = 9; accessGrant.replaceSubrange(31..<35, with: [0x80,0x51,1,0])
accessGrant.replaceSubrange(51..<67, with: resumeAccess.dropFirst()); accessGrant[67] = 1
func grantHex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
check(operationChallenge.validateGrant(grantHex(accessGrant), instanceID: accessInstance) != nil,
      "phone accepts matching 24 hour grant for device verification")
accessGrant[7] = 8
check(operationChallenge.validateGrant(grantHex(accessGrant), instanceID: accessInstance) == nil,
      "phone rejects grant from another challenge")
accessGrant[7] = 9; accessGrant[31] = 0x81
check(operationChallenge.validateGrant(grantHex(accessGrant), instanceID: accessInstance) == nil,
      "phone rejects a lease longer than approved 24 hours")
let operationState = DeviceOperationState(Data([1,7,5,0,0,0,60,0,0,0,0x80,0x51,1,0]), uptime: 100)!
check(operationState.member && operationState.canOperate && operationState.locked && operationState.remaining(at: 160) == 0,
      "operation lease expires on monotonic time without opening persisted lock")
check(operationState.lockCommand(false) == Data([1,0,5,0,0,0]), "lock command carries expected device revision")
check(DeviceOperationState(Data([1,2,0,0,0,0,0,0,0,0,0x80,0x51,1,0]), uptime: 100) == nil,
      "operation state cannot allow a nonmember to write")
print("Vinlumis operation access total: \(checks) checks PASS")
let lockedBroadcast = BroadcastFrame(Data([0xff,0xff,5,3] + Array(broadcastBytes[4..<22]) + [5,0,6,0]))!
check(lockedBroadcast.activeConnections == 2 && lockedBroadcast.operationLocked == true,
      "broadcast conveys two occupied control links and a public lock without account identity")
var stateReceiver = BroadcastReceiver()
check(stateReceiver.accept(lockedBroadcast, at: date) && stateReceiver.operationLocked == true && !stateReceiver.fresh(at: date),
      "operation state alone does not fabricate temperature or sampling freshness")
print("Vinlumis access broadcast total: \(checks) checks PASS")

// Capture the observed failure: a new ambient/state page arrives before its
// probes, replacing a good wine temperature with nil every sampling cycle.
func temperatureFrame(_ kind: UInt8, sequence: UInt32, a: Int16, b: Int16, boot: UInt32 = 1) -> BroadcastFrame {
    var data = Data([0xff,0xff,5,kind,1,2,3,4,5,6])
    for value in [boot, sequence, sequence &* 15000] {
        for shift in [0,8,16,24] { data.append(UInt8(truncatingIfNeeded: value >> shift)) }
    }
    for value in [a,b] {
        data.append(UInt8(truncatingIfNeeded: value)); data.append(UInt8(truncatingIfNeeded: value >> 8))
    }
    return BroadcastFrame(data)!
}
for pages: [UInt8] in [[1,2,3],[1,3,2],[2,1,3],[2,3,1],[3,1,2],[3,2,1]] {
    var receiver = BroadcastReceiver()
    receiver.accept(temperatureFrame(1, sequence: 1, a: 1900, b: 2100), at: date)
    for (index, page) in pages.enumerated() {
        let at = date.addingTimeInterval(15 + Double(index))
        receiver.accept(temperatureFrame(page, sequence: 2,
            a: page == 1 ? 2000 : page == 2 ? 2700 : 0,
            b: page == 1 ? 2200 : 0), at: at)
        check(receiver.probes?.fresh(at: at) == true && receiver.probes?.average != nil,
              "every page ordering preserves the complete pair until a replacement arrives")
    }
    check(receiver.probes?.average == 21, "new complete pair replaces old temperature atomically")
}
var fragmented = BroadcastReceiver()
fragmented.accept(temperatureFrame(1, sequence: 1, a: 1900, b: 2100), at: date)
fragmented.accept(temperatureFrame(2, sequence: 2, a: 2700, b: 0), at: date.addingTimeInterval(15))
check(fragmented.probes?.confirmedAt == date && fragmented.probes?.fresh(at: date.addingTimeInterval(89)) == true,
      "missing probes keep original timestamp and bounded last pair")
check(fragmented.probes?.fresh(at: date.addingTimeInterval(90)) == false,
      "unrelated ambient updates never renew old wine temperature")
fragmented.accept(temperatureFrame(1, sequence: 2, a: .min, b: .min), at: date.addingTimeInterval(16))
check(fragmented.probes?.average == nil, "explicit probe fault clears the retained pair even after ambient-only frame")
var delayed = BroadcastReceiver()
delayed.accept(temperatureFrame(3, sequence: 1, a: 85, b: 0), at: date)
delayed.accept(temperatureFrame(1, sequence: 1, a: 1900, b: 2100), at: date.addingTimeInterval(1))
check(delayed.probes?.fresh(at: date.addingTimeInterval(4)) == true && delayed.probes?.fresh(at: date.addingTimeInterval(5)) == false,
      "state page received first bounds probe age instead of granting a new 90 seconds")
check(delayed.probes?.confirmedAt == date.addingTimeInterval(-85),
      "forwarding probe time to APNs preserves device sample age, not packet arrival time")
delayed.accept(temperatureFrame(1, sequence: 1, a: 1900, b: 2100), at: date.addingTimeInterval(50))
check(delayed.probes?.fresh(at: date.addingTimeInterval(50)) == false, "repeated probe page cannot revive an expired pair")
delayed.accept(temperatureFrame(2, sequence: 1, a: 2700, b: 0, boot: 2), at: date.addingTimeInterval(51))
check(delayed.probes == nil, "new boot cannot inherit previous boot's wine temperature")
print("Vinlumis temperature continuity total: \(checks) checks PASS")

check(DataSourcePolicy.select(cloud: newerCloud, reachable: true, bleFresh: false, bleSampledAt: nil, at: cloudDate, bluetoothConnected: true) == .unavailable, "connected probe failure is not replaced by cloud")
check(DataSourcePolicy.select(cloud: cloudDevice, reachable: true, bleFresh: false, bleSampledAt: nil, at: cloudDate) == .unavailable, "invalid cloud probes cannot supplement out of range")
check(DataSourcePolicy.select(cloud: newerCloud, reachable: true, bleFresh: false, bleSampledAt: nil, at: cloudDate) == .hermes, "valid remote sample supplements out of range")
for target in [9.0, 13.0, 16.0] { check(TemperatureArrival.validTarget(target) == target, "inclusive target bounds") }
for target in [8.9, 16.1, Double.nan, Double.infinity] { check(TemperatureArrival.validTarget(target) == nil, "invalid target rejected") }
var descendingArrival = TemperatureArrival()
check(!descendingArrival.observe(14, target: 13, at: date, continuous: true), "no reminder above target")
check(!descendingArrival.observe(13.8, target: 13, at: date.addingTimeInterval(30), continuous: true), "old one-degree near zone does not fire")
check(descendingArrival.observe(12.9, target: 13, at: date.addingTimeInterval(60), continuous: true), "descending crossing arrives")
check(!descendingArrival.observe(13, target: 13, at: date.addingTimeInterval(70), continuous: true), "holding at target does not repeat")
check(!descendingArrival.observe(14, target: 13, at: date.addingTimeInterval(500), continuous: true), "new high sample rearms without alerting")
check(descendingArrival.observe(13, target: 13, at: date.addingTimeInterval(515), continuous: true), "next descent automatically reminds")
var ascendingArrival = TemperatureArrival()
check(!ascendingArrival.observe(12, target: 13, at: date, continuous: true), "initial below target does not fire")
check(!ascendingArrival.observe(13.1, target: 13, at: date.addingTimeInterval(30), continuous: true), "warming crossing does not remind")
var stableArrival = TemperatureArrival()
check(!stableArrival.observe(13, target: 13, at: date, continuous: true), "first near reading starts confirmation")
check(!stableArrival.observe(13, target: 13, at: date, continuous: true), "replayed sample does not advance confirmation")
check(!stableArrival.observe(13, target: 13, at: date.addingTimeInterval(30), continuous: true), "holding at target cannot invent a downward crossing")
var gapArrival = TemperatureArrival()
_ = gapArrival.observe(14, target: 13, at: date, continuous: true)
check(!gapArrival.observe(12, target: 13, at: date.addingTimeInterval(120), continuous: true), "gap cannot invent target crossing")
var configured = WineSession()
configured.automaticStatus = true; configured.configureReminder(target: 13, enabled: true)
check(configured.temperatureTarget(at: date) == 13, "explicit arrival does not wait for gas model")
check(!configured.observeRemoteTemperature(13, at: date, now: date.addingTimeInterval(91)), "old remote measurement never causes arrival")
let savedReminderID = configured.reminderID
configured.acknowledgeArrival(savedReminderID)
check(configured.arrivalDelivered, "cloud delivery receipt prevents second local alert")
configured.configureReminder(target: 14, enabled: true)
check(!configured.arrivalDelivered && configured.reminderID != savedReminderID, "new target rearms distinct event")
configured.acknowledgeArrival(savedReminderID)
check(!configured.arrivalDelivered, "old receipt cannot complete a new target")
configured.configureReminder(target: 26.5, enabled: true)
check(!configured.temperatureRemindersEnabled, "legacy out-of-range target cannot become a new reminder")
var cachedLocal = FleetActivityDevice(id: "03", name: "03", code: "03", temperature: 13, arrow: "→", confirmedAt: date,
    fresh: true, monitoring: true, target: 13, decantEnd: nil, finished: false, validUntil: date.addingTimeInterval(90), dataSource: "bluetooth")
var remoteRow = cachedLocal
remoteRow.temperature = 26; remoteRow.dataSource = "hermes"; remoteRow.confirmedAt = date.addingTimeInterval(-20); remoteRow.validUntil = date.addingTimeInterval(600)
let entry = LocalTemperatureCache.Entry(row: cachedLocal, presentUntil: nil, latestBluetoothAt: date)
check(LocalTemperatureCache.merge(remoteRow, local: entry, at: date).temperature == 13, "APNs delivery cannot replace valid local thermometer")
check(LocalTemperatureCache.merge(remoteRow, local: entry, at: date.addingTimeInterval(91)).currentTemperature(at: date.addingTimeInterval(91)) == 26, "after BLE expiry the original cloud lease supplements display")
remoteRow.confirmedAt = date.addingTimeInterval(100)
check(LocalTemperatureCache.merge(remoteRow, local: entry, at: date.addingTimeInterval(101)).temperature == 26, "widget accepts newer remote when out of range")
let presentEntry = LocalTemperatureCache.Entry(row: cachedLocal, presentUntil: date.addingTimeInterval(180), latestBluetoothAt: date)
check(!LocalTemperatureCache.merge(remoteRow, local: presentEntry, at: date.addingTimeInterval(101)).fresh, "connected but invalid probe stays empty in widget")
let offer = WatchReminder(id: UUID().uuidString, deviceID: "03", title: "test", body: "synthetic", createdAt: date, expiresAt: date.addingTimeInterval(4))
check(offer.valid(at: date), "watch offer valid at issue")
check(!offer.valid(at: date.addingTimeInterval(4)), "late background transfer cannot vibrate after expiry")
check(WatchReminder.decode(offer.message)?.id == offer.id, "phone watch payload round trip")
check(WatchReminder.decode(["arrival": Data([0xff])]) == nil, "malformed watch message rejected")
var fallbackRegistry = ReminderFallbackRegistry()
let oldFallback = fallbackRegistry.register(id: "same-event", deviceID: "03")
check(fallbackRegistry.cancel(deviceID: "03") == ["same-event"],
      "maintenance start cancels a pending asynchronous phone fallback")
let newFallback = fallbackRegistry.register(id: "same-event", deviceID: "03")
check(!fallbackRegistry.isCurrent(id: "same-event", deviceID: "03", generation: oldFallback),
      "old notification-settings callback cannot revive after maintenance ends")
check(fallbackRegistry.isCurrent(id: "same-event", deviceID: "03", generation: newFallback) &&
      fallbackRegistry.finish(id: "same-event", deviceID: "03", generation: newFallback),
      "only the currently registered fallback may complete")
print("Vinlumis Bluetooth / remote / arrival total: \(checks) checks PASS")

// Manual purposes are presentation only: legacy defaults and persisted state
// remain compatible, and cloud pushes cannot reset a user's choice.
check(DeviceUseMode.allCases.map(\.label) == ["醒酒", "测温", "环境对比"], "all local devices offer the same three purposes")
let legacyRowData = try JSONEncoder().encode(referenceRow)
let legacyRow = try JSONDecoder().decode(FleetActivityDevice.self, from: legacyRowData)
check(legacyRow.manualUseMode == nil && legacyRow.useMode(at: cloudDate) == .environment, "old environment payload decodes with preserved default")
check(cloudRow.useMode(at: cloudDate) == .decant && cachedLocal.useMode(at: date) == .temperature, "old observation and idle defaults remain distinct")
for purpose in DeviceUseMode.allCases {
    var row = referenceRow
    row.manualUseMode = purpose; row.reminderTarget = 13
    check(row.useMode(at: cloudDate) == purpose && row.label(at: cloudDate) == purpose.label, "manual purpose wins over environment experiment role")
    check(row.currentTemperature(at: cloudDate) == referenceRow.currentTemperature(at: cloudDate) &&
          row.validUntil == referenceRow.validUntil && row.confirmedAt == referenceRow.confirmedAt,
          "switching purpose preserves temperature and original expiry")
    check(row.activity == referenceRow.activity && row.comparisonRole == referenceRow.comparisonRole &&
          row.decantEnd == referenceRow.decantEnd && row.decantDevice?.end == referenceRow.decantEnd,
          "switching purpose preserves physical role, observation evidence, and countdown")
    check(row.displayedTarget(at: cloudDate) == 13, "explicit arrival target is visible in every purpose")
    let restored = try JSONDecoder().decode(FleetActivityDevice.self, from: JSONEncoder().encode(row))
    check(restored == row, "purpose and all existing activity fields survive payload roundtrip")
    check(row.currentTemperature(at: cloudDate.addingTimeInterval(660)) == nil &&
          row.useMode(at: cloudDate.addingTimeInterval(660)) == purpose,
          "purpose persists while expired temperature is hidden")
    var local = cachedLocal
    local.manualUseMode = purpose; local.reminderTarget = 13
    let localEntry = LocalTemperatureCache.Entry(row: local, presentUntil: nil, latestBluetoothAt: date)
    let mergedLive = LocalTemperatureCache.merge(remoteRow, local: localEntry, at: date)
    check(mergedLive.manualUseMode == purpose && mergedLive.temperature == 13, "APNs preserves manual purpose and valid BLE priority")
    let mergedRemote = LocalTemperatureCache.merge(remoteRow, local: localEntry, at: date.addingTimeInterval(101))
    check(mergedRemote.manualUseMode == purpose && mergedRemote.currentTemperature(at: date.addingTimeInterval(101)) == 26,
          "out-of-range newer cloud supplements temperature without resetting purpose")
}
var offlineFirst = cachedLocal; offlineFirst.id = "03"; offlineFirst.code = "03"; offlineFirst.fresh = false; offlineFirst.manualUseMode = .decant
var liveSecond = cachedLocal; liveSecond.id = "04"; liveSecond.code = "04"; liveSecond.manualUseMode = .environment
check(FleetActivityDevice.temperatureRows([offlineFirst, liveSecond], at: date).map(\.id) == ["04"],
      "compact and minimal islands use second valid thermometer when first is unavailable")
offlineFirst.fresh = true
check(FleetActivityDevice.temperatureRows([offlineFirst, liveSecond], at: date).map(\.id) == ["03", "04"],
      "two island positions hold both current temperatures across different purposes")
check(FleetActivityDevice.temperatureRows([offlineFirst, liveSecond], at: date.addingTimeInterval(90)).isEmpty,
      "both devices are hidden at the online lease boundary")
var product1203 = liveSecond
product1203.id = FleetActivityDevice.product1203Prefix + "sample"
product1203.code = "VIN01"; product1203.manualUseMode = .temperature
product1203.deviceTarget = 20; product1203.validUntil = date.addingTimeInterval(15)
check(product1203.displayedTarget(at: date) == 20 &&
      FleetActivityDevice.temperatureRows([liveSecond, product1203], at: date).first?.id == product1203.id &&
      FleetActivityDevice.temperatureRows([product1203], at: date.addingTimeInterval(15)).first?.currentTemperature(at: date.addingTimeInterval(15)) == nil,
      "1203 live lease ends independently of the last-reading display")
product1203.monitoring = true
do {
    var lit = product1203
    lit.validUntil = date.addingTimeInterval(30)
    for (code, label): (UInt8, String) in [(100, "黄灯 · 脉冲"), (201, "蓝灯 · 常亮"), (208, "白灯 · 闪烁"), (203, "灯灭")] {
        lit.lampReading = .init(code: code, sampledAt: date)
        let restored = try JSONDecoder().decode(FleetActivityDevice.self, from: JSONEncoder().encode(lit))
        check(restored.currentLamp(at: date)?.label == label, "fleet snapshot retains the reported lamp")
    }
    check(lit.currentLamp(at: date.addingTimeInterval(-1)) == nil &&
          lit.currentLamp(at: date.addingTimeInterval(14.999)) != nil &&
          lit.currentLamp(at: date.addingTimeInterval(15)) == nil &&
          lit.currentTemperature(at: date.addingTimeInterval(15)) != nil &&
          FleetActivityDevice.nextRefresh([lit], at: date) == date.addingTimeInterval(15),
          "lamp expiry is scheduled independently of the latest temperature")
    var legacy = lit; legacy.id = "03"
    var remote = lit; remote.dataSource = "hermes"
    var invalid = lit; invalid.lampReading = .init(code: 211, sampledAt: date)
    let pre109 = try JSONDecoder().decode(FleetActivityDevice.self, from: JSONEncoder().encode(product1203))
    check([legacy, remote, invalid, pre109].allSatisfy { $0.currentLamp(at: date) == nil },
          "legacy hardware, remote readings, unknown codes and pre-109 snapshots have no lamp")
    var local = [lit.id: LocalTemperatureCache.Entry(row: lit, presentUntil: nil, latestBluetoothAt: date)]
    var replay = lit; replay.lampReading = .init(code: 201, sampledAt: date)
    let merged = LocalTemperatureCache.mergeAndRemember([replay], entries: &local, at: date)
    check(merged.first?.currentLamp(at: date)?.code == 203, "a remote fallback cannot replace the local device lamp")
    local.removeAll()
    check(LocalTemperatureCache.mergeAndRemember([replay], entries: &local, at: date).isEmpty,
          "an activity replay cannot revive a removed device lamp in a new account")
}
let selectedExpiry = date.addingTimeInterval(15)
check(FleetActivityDevice.visibleRows([liveSecond, product1203], at: date).map(\.id) == [product1203.id, liveSecond.id],
      "both live thermometers are visible")
check(FleetActivityDevice.visibleRows([liveSecond, product1203], at: selectedExpiry).map(\.id) == [liveSecond.id] &&
      FleetActivityDevice.temperatureRows([liveSecond, product1203], at: selectedExpiry).map(\.id) == [liveSecond.id],
      "expired thermometer is absent from both surfaces")
for seconds in [90.0, 599, 600, 601] {
    check(FleetActivityDevice.visibleRows([liveSecond,product1203], at: date.addingTimeInterval(seconds)).isEmpty,
          "silence cannot revive offline hardware")
}
let instantAfterHold = date.addingTimeInterval(601)
var finalEqualSample = product1203
finalEqualSample.confirmedAt = date.addingTimeInterval(5)
finalEqualSample.validUntil = date.addingTimeInterval(20)
check(FleetActivityDevice.temperatureRows([finalEqualSample], at: date.addingTimeInterval(19)).count == 1 &&
      FleetActivityDevice.temperatureRows([finalEqualSample], at: date.addingTimeInterval(20)).isEmpty,
      "fresh unchanged samples extend only the online lease")
var newPacket = liveSecond
newPacket.confirmedAt = instantAfterHold; newPacket.validUntil = instantAfterHold.addingTimeInterval(90)
check(FleetActivityDevice.temperatureRows([newPacket,product1203], at: instantAfterHold).map(\.id) == [newPacket.id],
      "fresh reconnection restores only its thermometer")
for source in [product1203, liveSecond] {
    var nilPacket = source
    nilPacket.temperature = nil; nilPacket.confirmedAt = date.addingTimeInterval(555); nilPacket.fresh = false
    nilPacket.lastLocalReading = LocalTemperatureCache.retainedReading(for: nilPacket, prior: source, at: date.addingTimeInterval(556))
    check(nilPacket.lastLocalReading?.sampledAt == date &&
          FleetActivityDevice.temperatureRows([nilPacket], at: date.addingTimeInterval(599)).first?.currentTemperature(at: date.addingTimeInterval(599)) == nil &&
          FleetActivityDevice.temperatureRows([nilPacket], at: instantAfterHold).isEmpty,
          "a nil sample from either hardware never refreshes its last valid measurement")
}
var justInvalidated = liveSecond
justInvalidated.lastLocalReading = liveSecond.localReading
justInvalidated.fresh = false; justInvalidated.temperature = nil
var faultEntry = [justInvalidated.id: LocalTemperatureCache.Entry(row: justInvalidated, presentUntil: nil, latestBluetoothAt: date)]
let replayTime = date.addingTimeInterval(2)
let replay = LocalTemperatureCache.mergeAndRemember([liveSecond], entries: &faultEntry, at: replayTime).first
check(replay == nil,
      "replayed BLE fallback with identical timestamp cannot mark a disconnected invalid probe as live")
var standaloneLegacy = liveSecond
standaloneLegacy.manualUseMode = .temperature; standaloneLegacy.monitoring = false
standaloneLegacy.lastLocalReading = liveSecond.localReading
standaloneLegacy.dataSource = "hermes"; standaloneLegacy.temperature = 28
standaloneLegacy.confirmedAt = date.addingTimeInterval(550); standaloneLegacy.validUntil = date.addingTimeInterval(800)
let beforeCutoff = date.addingTimeInterval(599)
let standaloneLast = FleetActivityDevice.visibleRows([standaloneLegacy], at: beforeCutoff).first
check(standaloneLast == nil && FleetActivityDevice.visibleRows([standaloneLegacy], at: instantAfterHold).isEmpty,
      "a remotely reported temperature cannot revive an offline local device")
var independentRemote = standaloneLegacy
independentRemote.id = "independent-decant"; independentRemote.manualUseMode = .decant
independentRemote.lastLocalReading = nil; independentRemote.decantEnd = date.addingTimeInterval(1000)
check(FleetActivityDevice.visibleRows([standaloneLegacy,independentRemote], at: instantAfterHold).isEmpty,
      "an old decant timer does not revive an offline device")
var localMeasurement = [product1203.id: LocalTemperatureCache.Entry(row: product1203, presentUntil: nil, latestBluetoothAt: date),
                        liveSecond.id: LocalTemperatureCache.Entry(row: liveSecond, presentUntil: nil, latestBluetoothAt: date)]
check(LocalTemperatureCache.mergeAndRemember([liveSecond], entries: &localMeasurement, at: date).map(\.id) == [product1203.id, liveSecond.id],
      "remote fleet payload preserves the current local measurement")
let expired = date.addingTimeInterval(95)
var onlyRemote = liveSecond
onlyRemote.id = "hermes-only"; onlyRemote.dataSource = "hermes"
check(FleetActivityDevice.visibleRows([onlyRemote,product1203], at: date).map(\.id) == [product1203.id] &&
      FleetActivityDevice.visibleRows([onlyRemote], at: date).isEmpty,
      "a cloud-only idle thermometer cannot displace the phone's local session; independent remote viewing still works")
onlyRemote.decantEnd = date.addingTimeInterval(120)
check(FleetActivityDevice.visibleRows([onlyRemote,product1203], at: date).count == 1, "cached timers never admit an offline row during local thermometry")
check(LocalTemperatureCache.mergeAndRemember([liveSecond], entries: &localMeasurement, at: expired).isEmpty &&
      product1203.currentTemperature(at: expired) == nil, "suspended scan preserves selected measurement without showing stale value as live")
var unauthorizedPush = liveSecond; unauthorizedPush.id = "prior-account"
check(LocalTemperatureCache.mergeAndRemember([unauthorizedPush], entries: &localMeasurement, at: date).map(\.id) == [product1203.id,liveSecond.id],
      "a pushed roster from another account never displaces authorized local readings")
localMeasurement.removeAll()
check(LocalTemperatureCache.mergeAndRemember([product1203], entries: &localMeasurement, at: date).isEmpty,
      "a stale activity payload cannot restore another account or stopped local measurement")
var preservedSession = WineSession()
preservedSession.decantStarted = date; preservedSession.decantMinutes = 60
preservedSession.configureReminder(target: 13, enabled: true)
_ = preservedSession.observe([14, 14, 25], at: date, continuous: false)
var savedPurpose = SavedDeviceSession(device: "fixture-03", session: preservedSession, draft: 12,
    prefersDecantPresentation: true, wineRecords: [], wineUserID: "fixture-user", observationHistories: [], observationEvents: [])
let legacySaved = try JSONEncoder().encode(savedPurpose)
check(try JSONDecoder().decode(SavedDeviceSession.self, from: legacySaved).manualUseMode == nil,
      "old per-account device session needs no migration or chosen-purpose field")
let sessionBeforePurpose = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preservedSession)) as! NSDictionary
for purpose in DeviceUseMode.allCases {
    savedPurpose.manualUseMode = purpose
    let restored = try JSONDecoder().decode(SavedDeviceSession.self, from: JSONEncoder().encode(savedPurpose))
    check(restored.manualUseMode == purpose && restored.device == savedPurpose.device && restored.wineUserID == "fixture-user",
          "purpose persists in the same account/device saved session")
    check((try JSONSerialization.jsonObject(with: JSONEncoder().encode(restored.session)) as! NSDictionary) == sessionBeforePurpose,
          "purpose serialization preserves session ID, timer, reminder ID, and sampled history exactly")
}
print("Vinlumis unified manual purposes total: \(checks) checks PASS")

// Real 65 failure: radio off at t+11, local sample expires around t+90,
// and an uploaded cloud sample behind that last BLE sample was rejected forever.
var fallbackCloud = newerCloud
fallbackCloud.confirmedAt = cloudDate.addingTimeInterval(-20)
fallbackCloud.validUntil = cloudDate.addingTimeInterval(600)
let poweredOffSource = DataSourcePolicy.select(cloud: fallbackCloud, reachable: true, bleFresh: true,
    bleSampledAt: cloudDate, at: cloudDate.addingTimeInterval(11), bluetoothConnected: false, bluetoothAvailable: false)
check(poweredOffSource == .hermes, "radio off immediately selects eligible cloud instead of cached BLE")
check(DataSourcePolicy.select(cloud: fallbackCloud, reachable: true, bleFresh: false, bleSampledAt: cloudDate,
    at: cloudDate.addingTimeInterval(91)) == .hermes, "cloud remains eligible after final BLE sample expires")
check(DataSourcePolicy.select(cloud: fallbackCloud, reachable: false, bleFresh: false, bleSampledAt: cloudDate,
    at: cloudDate.addingTimeInterval(599)) == .hermes, "temporary 503 does not renew or revoke original cloud lease")
check(DataSourcePolicy.select(cloud: fallbackCloud, reachable: true, bleFresh: false, bleSampledAt: cloudDate,
    at: cloudDate.addingTimeInterval(600)) == .unavailable, "fallback becomes blank at exact original expiry")
check(DataSourcePolicy.select(cloud: fallbackCloud, reachable: true, bleFresh: false, bleSampledAt: cloudDate,
    at: cloudDate.addingTimeInterval(20), bluetoothConnected: true) == .unavailable, "connected bad probe still cannot be hidden by fallback")
check(DataSourcePolicy.select(cloud: fallbackCloud, reachable: true, bleFresh: true, bleSampledAt: cloudDate,
    at: cloudDate.addingTimeInterval(20), bluetoothConnected: true) == .bluetooth, "valid local sampling keeps priority after reconnect")
check(!DataSourcePolicy.remoteCanAlert(sampledAt: cloudDate.addingTimeInterval(-20), lastBluetoothAt: cloudDate, at: cloudDate.addingTimeInterval(11)), "older display fallback cannot become reminder evidence")
check(!DataSourcePolicy.remoteCanAlert(sampledAt: cloudDate, lastBluetoothAt: cloudDate, at: cloudDate.addingTimeInterval(11)), "same local sample cannot alert again through cloud")
check(DataSourcePolicy.remoteCanAlert(sampledAt: cloudDate.addingTimeInterval(30), lastBluetoothAt: cloudDate, at: cloudDate.addingTimeInterval(40)), "genuinely newer timely remote sample can feed arrival rule")
check(!DataSourcePolicy.remoteCanAlert(sampledAt: cloudDate.addingTimeInterval(30), lastBluetoothAt: cloudDate, at: cloudDate.addingTimeInterval(120)), "90-second-old remote sample cannot trigger arrival")
check(!DataSourcePolicy.remoteCanAlert(sampledAt: cloudDate.addingTimeInterval(50), lastBluetoothAt: nil, at: cloudDate.addingTimeInterval(40)), "future remote sample cannot trigger arrival")
let maintenanceEnd = cloudDate.addingTimeInterval(45)
check(CalibrationAlertPolicy.maintenanceActive(bleActive: false, maintenanceUntil: maintenanceEnd, at: cloudDate),
      "cloud-only phone suppresses reminders while another controller's maintenance lease is active")
check(CalibrationAlertPolicy.suppress(bleActive: false, maintenanceUntil: maintenanceEnd,
      suppressThrough: maintenanceEnd, sampledAt: cloudDate.addingTimeInterval(30), at: cloudDate.addingTimeInterval(46)),
      "water-bath evidence captured through maintenance cannot alert after the lease ends")
check(!CalibrationAlertPolicy.suppress(bleActive: false, maintenanceUntil: maintenanceEnd,
      suppressThrough: maintenanceEnd, sampledAt: cloudDate.addingTimeInterval(46), at: cloudDate.addingTimeInterval(46)),
      "a new post-maintenance sample may restart the arrival rule")
check(CalibrationAlertPolicy.suppress(bleActive: true, maintenanceUntil: nil,
      suppressThrough: nil, sampledAt: cloudDate, at: cloudDate),
      "BLE health propagation remains an immediate suppression source")
var maintenanceArrival = WineSession()
maintenanceArrival.automaticStatus = true
maintenanceArrival.configureReminder(target: 13, enabled: true)
check(!maintenanceArrival.observeRemoteTemperature(14, at: cloudDate, now: cloudDate),
      "pre-maintenance sample establishes an arrival baseline without alerting")
maintenanceArrival.breakContinuity()
check(!maintenanceArrival.observeRemoteTemperature(12, at: cloudDate.addingTimeInterval(46),
      now: cloudDate.addingTimeInterval(46)),
      "first post-maintenance cloud sample cannot cross from a pre-maintenance value")
check(!maintenanceArrival.observeRemoteTemperature(14, at: cloudDate.addingTimeInterval(61),
      now: cloudDate.addingTimeInterval(61)),
      "a later high sample rearms without an upward reminder")
check(maintenanceArrival.observeRemoteTemperature(13, at: cloudDate.addingTimeInterval(76),
      now: cloudDate.addingTimeInterval(76)),
      "a fresh post-maintenance downward crossing reminds")

var olderCloud = fallbackCloud; olderCloud.values = [26, 26, 25]; olderCloud.deliveredReminderID = "current-receipt"
let retainedCloud = DataSourcePolicy.retainNewestTemperature(olderCloud, previous: newerCloud, at: cloudDate)
check(retainedCloud.confirmedAt == newerCloud.confirmedAt && retainedCloud.values == newerCloud.values && retainedCloud.validUntil == newerCloud.validUntil,
      "out-of-order cloud snapshot cannot roll temperature or deadline back")
check(retainedCloud.deliveredReminderID == "current-receipt", "temperature retention does not discard new delivery metadata")
var duplicateCloud = newerCloud; duplicateCloud.validUntil = cloudDate.addingTimeInterval(959)
check(DataSourcePolicy.retainNewestTemperature(duplicateCloud, previous: newerCloud, at: cloudDate).validUntil == newerCloud.validUntil,
      "duplicate cloud measurement cannot extend original deadline")
duplicateCloud.validUntil = cloudDate.addingTimeInterval(400)
check(DataSourcePolicy.retainNewestTemperature(duplicateCloud, previous: newerCloud, at: cloudDate).validUntil == duplicateCloud.validUntil,
      "server may shorten duplicate sample lease")
var futureCloud = newerCloud; futureCloud.confirmedAt = cloudDate.addingTimeInterval(60)
check(DataSourcePolicy.retainNewestTemperature(newerCloud, previous: futureCloud, at: cloudDate).confirmedAt == newerCloud.confirmedAt,
      "a future rejected snapshot cannot poison subsequent cloud watermark")
var missingCloud = olderCloud; missingCloud.confirmedAt = nil; missingCloud.values = [nil, nil, nil]
check(DataSourcePolicy.retainNewestTemperature(missingCloud, previous: newerCloud, at: cloudDate).confirmedAt == nil,
      "explicit missing measurement is not silently replaced by cached probe values")

var remoteOlder = remoteRow; remoteOlder.confirmedAt = date.addingTimeInterval(-20); remoteOlder.temperature = 25
var remoteNewer = remoteRow; remoteNewer.confirmedAt = date.addingTimeInterval(30); remoteNewer.temperature = 24
var purposeCache = entry; purposeCache.row.manualUseMode = .environment; purposeCache.bluetoothUnavailable = true
let offCache = LocalTemperatureCache.merge(remoteOlder, local: purposeCache, at: date.addingTimeInterval(11))
check(offCache.dataSource == "hermes" && offCache.temperature == 25 && offCache.confirmedAt == remoteOlder.confirmedAt,
      "Widget radio-off fallback keeps cloud source and original sampling time")
check(offCache.manualUseMode == .environment, "source switch retains manual purpose")
check(LocalTemperatureCache.merge(cachedLocal, local: purposeCache, at: date.addingTimeInterval(11)).currentTemperature(at: date.addingTimeInterval(11)) == nil,
      "old server BLE fallback cannot survive explicitly powered-off radio")
var remembered = [cachedLocal.id: purposeCache]
_ = LocalTemperatureCache.mergeAndRemember([remoteNewer], entries: &remembered, at: date.addingTimeInterval(40))
let latePush = LocalTemperatureCache.mergeAndRemember([remoteOlder], entries: &remembered, at: date.addingTimeInterval(41))
check(latePush.isEmpty && remembered[cachedLocal.id]?.remoteRow == nil,
      "offline local devices ignore remote push data")
let remoteAfterRestart = try JSONDecoder().decode([String: LocalTemperatureCache.Entry].self, from: JSONEncoder().encode(remembered))
check(remoteAfterRestart[cachedLocal.id]?.bluetoothUnavailable == true, "radio state survives widget restart")
var duplicateRemote = remoteNewer; duplicateRemote.validUntil = date.addingTimeInterval(900)
check(LocalTemperatureCache.newestRemote(duplicateRemote, previous: remoteNewer, at: date.addingTimeInterval(40)).validUntil == remoteNewer.validUntil,
      "duplicate APNs cannot renew remote lease")
var otherRemote = remoteOlder; otherRemote.id = "other-device"
check(LocalTemperatureCache.newestRemote(otherRemote, previous: remoteNewer, at: date.addingTimeInterval(40)).temperature == 25,
      "cloud watermark never crosses device identity")
var liveFault = purposeCache; liveFault.bluetoothUnavailable = false; liveFault.row.fresh = false
liveFault.presentUntil = date.addingTimeInterval(180); liveFault.remoteRow = remoteNewer
check(LocalTemperatureCache.merge(remoteOlder, local: liveFault, at: date.addingTimeInterval(40)).currentTemperature(at: date.addingTimeInterval(40)) == nil,
      "remembered remote sample cannot mask connected probe failure")

let legacyCacheData = try JSONEncoder().encode([cachedLocal.id: entry])
let migratedEntry = try JSONDecoder().decode([String: LocalTemperatureCache.Entry].self, from: legacyCacheData)[cachedLocal.id]!
check(migratedEntry.remoteRow == nil && migratedEntry.bluetoothUnavailable == nil, "legacy display cache decodes without new fields")
let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("vinlumis-cache-test-" + UUID().uuidString)
try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: cacheDirectory) }
_ = LocalTemperatureCache.withEntries(in: cacheDirectory, legacy: legacyCacheData, write: true) { entries in
    entries[cachedLocal.id] = remembered[cachedLocal.id]
}
let storedEntry = LocalTemperatureCache.withEntries(in: cacheDirectory, write: false) { $0[cachedLocal.id] }
check(storedEntry??.remoteRow == nil && storedEntry??.row.manualUseMode == .environment,
      "atomic cache migration preserves mode and newest remote sample")
let readOnlyHost = cacheDirectory.appendingPathComponent("widget", isDirectory: true)
try FileManager.default.createDirectory(at: readOnlyHost.appendingPathComponent("temperature-cache.lock"), withIntermediateDirectories: true)
let membership = [product1203.id: LocalTemperatureCache.Entry(row: product1203, presentUntil: nil, latestBluetoothAt: date)]
try JSONEncoder().encode(membership).write(to: readOnlyHost.appendingPathComponent("temperature-cache-v2.json"))
check(LocalTemperatureCache.withEntries(in: readOnlyHost, write: true) { $0.count } == nil &&
      LocalTemperatureCache.withEntries(in: readOnlyHost, write: false) {
          LocalTemperatureCache.mergeAndRemember([unauthorizedPush], entries: &$0, at: date).map(\.id)
      } == [product1203.id], "read-only Widget renders current local membership while excluding unrelated APNs rows even if lock opens fail")
DispatchQueue.concurrentPerform(iterations: 12) { index in
    _ = LocalTemperatureCache.withEntries(in: cacheDirectory, write: true) { entries in
        entries["parallel-\(index)"] = entry
    }
}
check(LocalTemperatureCache.withEntries(in: cacheDirectory, write: false) { $0.count } == 13,
      "concurrent cache writers cannot erase each other's entries")
_ = LocalTemperatureCache.withEntries(in: cacheDirectory, write: true) { $0 = [:] }
check(LocalTemperatureCache.withEntries(in: cacheDirectory, legacy: legacyCacheData, write: false) { $0.isEmpty } == true,
      "account clear cannot reimport old legacy cache")
var clearedEntries: [String: LocalTemperatureCache.Entry] = [:]
_ = LocalTemperatureCache.mergeAndRemember([remoteNewer], entries: &clearedEntries, at: date.addingTimeInterval(40))
check(clearedEntries.isEmpty, "old Widget payload cannot repopulate a removed account/device cache")
var latestMetadata = cachedLocal
latestMetadata.decantEnd = date.addingTimeInterval(1800)
latestMetadata.activity = SensorActivity(cooling: "cooling", coolingAt: date, coolingUntil: date.addingTimeInterval(90))
latestMetadata.gas = gas; latestMetadata.comparisonRole = "bottle_measurement"
latestMetadata.name = "updated-device-name"; latestMetadata.target = 12
var metadataCache = purposeCache
metadataCache.remoteRow = remoteNewer
metadataCache.remoteRow?.decantEnd = date.addingTimeInterval(300)
metadataCache.remoteRow?.gas = airGas
metadataCache.remoteRow?.comparisonRole = "ambient_reference"
let metadataMerged = LocalTemperatureCache.merge(latestMetadata, local: metadataCache, at: date.addingTimeInterval(40))
check(metadataMerged.temperature == remoteNewer.temperature && metadataMerged.confirmedAt == remoteNewer.confirmedAt &&
      metadataMerged.validUntil == remoteNewer.validUntil && metadataMerged.dataSource == "hermes",
      "radio-off BLE fallback uses only the retained remote temperature and lease")
check(metadataMerged.decantEnd == latestMetadata.decantEnd && metadataMerged.activity == latestMetadata.activity &&
      metadataMerged.gas == latestMetadata.gas && metadataMerged.comparisonRole == latestMetadata.comparisonRole &&
      metadataMerged.name == latestMetadata.name && metadataMerged.target == latestMetadata.target,
      "radio-off temperature fallback cannot roll back current wine timer, activity, gas, role or identity metadata")
print("Vinlumis Bluetooth-off cloud handoff total: \(checks) checks PASS")

// Legacy timers and remotely ended observations must retain their cancellation path.
var orphanTastingSession = WineSession()
orphanTastingSession.decantStarted = date; orphanTastingSession.decantMinutes = 30
let orphanEnd = orphanTastingSession.decantEnd!
check(DeviceDetailPolicy.tastingReminder(end: orphanEnd, at: date.addingTimeInterval(60)) == .pending(orphanEnd),
      "orphan timer without a wine record remains visible and pending")
var remotelyEndedWine = ClientWineRecord(recordID: "remote-ended-timer", deviceID: "i53_test",
    wine: WineIdentity(), source: "manual", onset: date, confirmedAt: date, owner: "test")
remotelyEndedWine.end(at: date.addingTimeInterval(120))
check(remotelyEndedWine.endedAt != nil &&
      DeviceDetailPolicy.tastingReminder(end: orphanTastingSession.decantEnd, at: date.addingTimeInterval(120)) == .pending(orphanEnd),
      "remote-ended observation does not hide its still-scheduled independent timer")
check(DeviceDetailPolicy.tastingReminder(end: orphanEnd, at: orphanEnd) == .due(orphanEnd),
      "timer becomes due at exact deadline without disappearing")
check(DeviceDetailPolicy.tastingReminder(end: orphanEnd, at: orphanEnd.addingTimeInterval(60)) == .due(orphanEnd),
      "expired existing timer remains manageable")
let endedRecordBeforeCancel = remotelyEndedWine
orphanTastingSession.stopDecant()
check(DeviceDetailPolicy.tastingReminder(end: orphanTastingSession.decantEnd, at: date) == nil,
      "explicit cancellation removes existing reminder entry")
check(remotelyEndedWine == endedRecordBeforeCancel,
      "cancelling the independent timer preserves the ended wine record")
print("Vinlumis existing tasting reminder total: \(checks) checks PASS")

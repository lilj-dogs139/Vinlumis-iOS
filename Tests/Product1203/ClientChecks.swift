import Foundation

@main struct Product1203ClientChecks {
    static func main() {
        checkPassiveHome()
        checkBroadcastTargets()
        let suite = "test.1203." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = Product1203Client(account: "A", defaults: defaults)
        client.setForeground(true)
        let central = CBCentralManager.latest!
        client.centralManagerDidUpdateState(central)
        let a = CBPeripheral(), b = CBPeripheral()
        func discover(_ p: CBPeripheral, _ packet: [UInt8]) {
            client.centralManager(central, didDiscover: p, advertisementData:
                [CBAdvertisementDataManufacturerDataKey: Data(packet)], rssi: -50)
        }
        let packet: [UInt8] = [255,255,86,76,1,0,1,33,7,72, 0,1, 0,128, 20,1, 2, 0,0,0,0, 60,0,0,0]
        discover(a, [0,0]); precondition(client.rows.isEmpty)
        discover(a, packet); discover(b, packet)
        precondition(client.rows.count == 2 && central.connections.isEmpty)
        precondition(client.knownProbeIDs.isEmpty && client.measuringID == nil)
        let received = client.rows[0].received
        client.expireNearby(at: received.addingTimeInterval(45))
        precondition(client.rows.count == 2)
        discover(a, packet)
        precondition(client.rows[0].received == received && !client.rows[0].isFresh(at: received.addingTimeInterval(16)))
        precondition(client.rows[0].sample.temperatures == [256,nil,276] && client.rows[0].sample.drinkText == "酒温过低")
        let access = CBCharacteristic(Product1203Client.accessID, .read)
        let range = CBCharacteristic(Product1203Client.rangeID, [.read, .write])
        let alias = CBCharacteristic(Product1203Client.aliasID, [.read, .write])
        let service = CBService([access, range, alias])
        func connect(_ p: CBPeripheral) {
            p.state = .connected; p.services = [service]
            client.centralManager(central, didConnect: p)
            client.peripheral(p, didDiscoverServices: nil)
            client.peripheral(p, didDiscoverCharacteristicsFor: service, error: nil)
        }
        func read(_ p: CBPeripheral, _ field: CBCharacteristic, _ bytes: Data) {
            field.value = bytes
            client.peripheral(p, didUpdateValueFor: field, error: nil)
        }
        var route = Product1203Presentation()
        route.open(a.identifier, client: client)
        let session = route.presented!
        connect(a)
        read(a, access, Data([0]))
        precondition(client.phase == .waitingForButton && a.lastRead === access)
        let old = TemperatureRange(lower: "18", upper: "22")!
        let new = TemperatureRange(target: "20.5")!
        client.saveRange(new, in: session); precondition(a.lastWrite == nil && client.range == nil)
        read(a, access, Data([1]))
        precondition(client.phase == .authenticating && a.lastRead === range && client.range == nil)
        precondition(!client.rows[0].verifiedOnThisPhone)
        read(a, range, old.data); read(a, alias, Data("酒柜".utf8))
        precondition(client.phase == .ready && client.rows[0].alias == "酒柜")
        precondition(a.lastWrite == nil)
        precondition(client.rows[0].verifiedOnThisPhone)
        client.saveRange(new, in: session)
        precondition(a.lastWrite == new.data && client.range == old && client.phase == .writing)
        client.peripheral(a, didWriteValueFor: range, error: nil)
        precondition(client.range == old && client.phase == .verifying)
        precondition(client.rows[0].targetLabel == "—")
        read(a, range, new.data)
        precondition(client.rows[0].targetLabel == "20.5°C" && client.rows[1].targetLabel == "—")
        precondition(client.phase == .ready && client.range == new && client.message?.contains("已生效") == true)
        client.saveRange(old, in: session)
        a.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: a, error: nil)
        precondition(client.phase == .failed && client.range == nil)
        client.retry(session); connect(a); read(a, access, Data([1])); read(a, range, new.data)
        read(a, alias, Data())
        precondition(client.phase == .ready && client.range == new && client.message?.contains("不同") == true)
        client.centralManager(central, didDiscover: a, advertisementData: [CBAdvertisementDataLocalNameKey: "VIN01"], rssi: -50)
        client.saveAlias("VIN09", in: session)
        client.peripheral(a, didWriteValueFor: alias, error: nil); read(a, alias, Data("VIN09".utf8))
        precondition(client.knownTitle(a.identifier) == "VIN09")
        client.saveAlias("新名称", in: session)
        precondition(a.lastWrite == Data("新名称".utf8))
        client.peripheral(a, didWriteValueFor: alias, error: nil); read(a, alias, Data("新名称".utf8))
        precondition(client.alias == "新名称" && client.rows[0].alias == "新名称")
        // SwiftUI clears the sheet item and then invokes the stable presenter's onDismiss.
        client.saveRange(old, in: session)
        route.presented = nil
        precondition(client.session == session)
        route.dismissed(session, client: client); precondition(central.cancellations.last == a.identifier)
        route.open(b.identifier, client: client)
        let other = route.presented!
        route.dismissed(session, client: client)
        precondition(client.session == other && route.owner == other)
        precondition(client.range == nil && client.alias == nil && central.connections.last == a.identifier)
        a.state = .disconnected
        client.centralManager(central, didDisconnectPeripheral: a, error: nil)
        precondition(central.connections.last == b.identifier)
        connect(b); read(a, range, old.data)
        client.saveRange(new, in: session)
        precondition(client.range == nil && b.lastWrite == nil && client.session == other)
        for _ in 0..<(Product1203Client.nearbyCapacity + 8) { discover(CBPeripheral(), packet) }
        precondition(client.rows.count == Product1203Client.nearbyCapacity)
        client.expireNearby(at: Date().addingTimeInterval(Product1203Client.nearbyRetention + 1))
        // A still has a pending write, B owns the settings sheet.
        precondition(Set(client.rows.map(\.id)) == [a.identifier, b.identifier])
        discover(CBPeripheral(), packet)
        precondition(client.rows.count == 3)
        client.resetAccount(to: "B")
        precondition(client.session == nil && client.rows.isEmpty && central.cancellations.last == b.identifier)
        precondition(client.knownProbeIDs.isEmpty && client.knownTitle(a.identifier) != "新名称")
        read(b, range, new.data)
        precondition(client.range == nil && client.phase == .idle)
        discover(a, packet)
        precondition(client.rows[0].targetLabel == "—")
        client.resetAccount(to: "A")
        precondition(client.knownProbeIDs == [a.identifier] && client.knownTitle(a.identifier) == "新名称" &&
                     client.knownTargetLabel(a.identifier) == "20.5°C" && client.rows.isEmpty && client.measuringID == a.identifier)
        discover(a, packet)
        precondition(client.rows[0].targetLabel == "20.5°C" && !client.rows[0].verifiedOnThisPhone)
        precondition(client.rows[0].alias == "新名称" && client.rows[0].isKnownOnThisPhone)
        precondition(client.rows[0].wineTemperature == nil && client.measurementLog.devices == [a.identifier])
        client.startMeasuring(a.identifier)
        precondition(client.measuringID == a.identifier && client.measurementLog.devices == [a.identifier])
        client.setForeground(false)
        precondition(central.isScanning)
        var next = packet
        next[12] = 44; next[13] = 1; next[21] += 1
        discover(b, next); discover(a, next); discover(a, next)
        precondition(client.rows.count == 1 && client.rows[0].wineTemperature == 27.8)
        precondition(client.measurementLog.devices == [a.identifier, a.identifier])
        client.resetAccount(to: "B")
        precondition(client.measuringID == nil && !central.isScanning)
        client.resetAccount(to: "A")
        precondition(client.measuringID == a.identifier && central.isScanning)
        client.stopMeasuring()
        precondition(!central.isScanning && client.measuringID == nil)
        client.setForeground(true)
        var unbonded = packet
        unbonded[8] &= ~4
        discover(a, unbonded)
        precondition(client.rows[0].targetLabel == "—" && client.rows[0].isKnownOnThisPhone &&
                     !client.rows[0].verifiedOnThisPhone && client.rows[0].alias == nil)
        discover(b, unbonded); client.startMeasuring(b.identifier); client.stopMeasuring()
        client.expireNearby(at: Date().addingTimeInterval(Product1203Client.nearbyRetention + 1))
        precondition(client.rows.isEmpty && Set(client.knownProbeIDs) == [a.identifier, b.identifier])
        let migratedID = UUID()
        defaults.set([migratedID.uuidString: 12500], forKey: "vinlumis.1203.targets.user.v92")
        let restored = Product1203Client(account: "v92", defaults: defaults)
        precondition(restored.rows.isEmpty && restored.knownProbeIDs == [migratedID] &&
                     restored.knownTargetLabel(migratedID) == "12.5°C" && restored.measuringID == nil)
        let factory = CBPeripheral()
        discover(factory, packet)
        let initial = client.open(factory.identifier)!
        if b.state != .disconnected {
            b.state = .disconnected
            client.centralManager(central, didDisconnectPeripheral: b, error: nil)
        }
        connect(factory); read(factory, access, Data([1]))
        read(factory, range, Data(repeating: 0, count: 8)); read(factory, alias, Data())
        let expected = TemperatureRange(lower: "13", upper: "15")!
        precondition(client.phase == .writing && factory.lastWrite == expected.data)
        precondition(client.knownTargetLabel(factory.identifier) == "—")
        client.peripheral(factory, didWriteValueFor: range, error: nil)
        read(factory, range, expected.data)
        precondition(client.phase == .ready && client.knownTargetLabel(factory.identifier) == "14°C")
        client.close(initial)
        factory.state = .disconnected
        client.centralManager(central, didDisconnectPeripheral: factory, error: nil)
        precondition(client.measuringID == factory.identifier)
        client.setForeground(false); precondition(central.isScanning)
        // Reproduce build 94 at launch: the account has a stale target, the
        // active VIN01 selection is guest-only, and the phone sees two devices.
        defaults.set(a.identifier.uuidString, forKey: "vinlumis.1203.measuring.local")
        defaults.set([a.identifier.uuidString: 20000], forKey: "vinlumis.1203.targets.user.C")
        let cold = Product1203Client(account: "C", defaults: defaults)
        precondition(cold.activityMeasurement?.id == a.identifier && cold.activityMeasurement?.name == "1203" && cold.activityMeasurement?.sample == nil)
        client.resetAccount(to: nil)
        defaults.set(a.identifier.uuidString, forKey: "vinlumis.1203.measuring.local")
        defaults.removeObject(forKey: "vinlumis.1203.measuring.local.destination")
        client.resetAccount(to: "C")
        precondition(client.measuringID == nil)
        client.resumeGuestMeasurementIfNeeded()
        precondition(client.activityMeasurement?.id == a.identifier && client.activityMeasurement?.sample == nil && client.activityMeasurement?.name == "1203")
        discover(b, next)
        precondition(central.isScanning && client.rows.isEmpty && client.measuringID == nil)
        discover(a, next)
        precondition(client.measuringID == a.identifier && client.rows.count == 1 && client.knownTargetLabel(a.identifier) == "—")
        precondition(client.knownTitle(a.identifier) != "新名称" && client.measurementLog.devices == [a.identifier])
        connect(a); read(a, access, Data([1])); read(a, range, expected.data); read(a, alias, Data("VIN01".utf8))
        precondition(client.session == nil && client.knownTitle(a.identifier) == "VIN01" && client.knownTargetLabel(a.identifier) == "14°C")
        client.stopMeasuring()
        client.resetAccount(to: "D"); client.resumeGuestMeasurementIfNeeded()
        precondition(client.measuringID == nil && !central.isScanning && client.knownProbeIDs.isEmpty)
        client.resetAccount(to: "C"); client.resumeGuestMeasurementIfNeeded()
        precondition(client.measuringID == a.identifier && central.isScanning)
        defaults.set(a.identifier.uuidString, forKey: "vinlumis.1203.measuring.local")
        defaults.removeObject(forKey: "vinlumis.1203.measuring.local.destination")
        let authenticating = Product1203Client(account: "X", defaults: defaults)
        authenticating.resumeGuestMeasurementIfNeeded()
        authenticating.resetAccount(to: "Y")
        authenticating.resumeGuestMeasurementIfNeeded()
        precondition(authenticating.activityMeasurement == nil)
        let otherCold = Product1203Client(account: "Y", defaults: defaults)
        precondition(otherCold.activityMeasurement == nil)
        print("1203 discovery, expiry/capacity, sheet ownership, pairing, write/readback, disconnect and isolation checks passed.")
    }
}

private func checkBroadcastTargets() {
    let suite = "test.VIN105." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let vin = CBPeripheral()
    var clock = 1000.0
    let client = Product1203Client(defaults: prefs, tick: { clock })
    client.setForeground(true)
    let central = CBCentralManager.latest!
    client.centralManagerDidUpdateState(central)
    var bytes: [UInt8] = [255,255,86,76,2,0,1,38,5,85,145,0,139,0,179,0,0,176,54,0,0,20,0,0,0]
    func receive() {
        client.centralManager(central, didDiscover: vin, advertisementData: [
            CBAdvertisementDataManufacturerDataKey: Data(bytes), CBAdvertisementDataLocalNameKey: "VIN01",
            CBAdvertisementDataIsConnectable: NSNumber(value: true)], rssi: -52)
    }
    receive()
    precondition(client.knownTargetLabel(vin.identifier) == "14°C" && client.measuringID == nil)
    bytes[7] = 39; bytes[4] = 3; bytes[16] = 147; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 147)
    bytes[4] = 2; bytes[16] = 0; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 147 && central.connections.isEmpty)
    bytes[4] = 3; bytes[21] = 25; bytes[16] = 201; receive()
    bytes[21] = 20; bytes[16] = 44; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 201)
    precondition(client.rows[0].currentLamp(at: Date().addingTimeInterval(16)) == nil)
    bytes[21] = 25; bytes[16] = 255; receive()
    precondition(client.rows[0].currentLamp(at: Date()) == nil)
    clock += 30
    bytes[21] = 20; bytes[16] = 40; receive()
    bytes[21] = 30; bytes[16] = 201; receive()
    precondition(client.rows[0].sample.uptime == 25 && client.rows[0].lampReading == nil)
    bytes[21] = 5; bytes[16] = 180; receive()
    clock += 3.4; bytes[21] = 10; receive()
    precondition(client.rows[0].sample.uptime == 10 && client.rows[0].lampReading?.value.code == 180)
    print("VIN01 V3 passive hue, V2 coexistence, duplicate/late callbacks, clock restart and freshness passed.")
    bytes[7] = 40; bytes[4] = 3; bytes[21] = 15; bytes[16] = 208
    bytes[8] = 197; bytes[10] = 125; receive()
    bytes[4] = 2; bytes[8] = 5; bytes[16] = 3; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 208)
    bytes[16] = 0; bytes[10] = 155; receive()
    precondition(client.rows[0].currentLamp(at: Date()) == nil)
    bytes[10] = 145
    clock += 5; bytes[4] = 3; bytes[21] = 20; bytes[16] = 210; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 210 && client.rows[0].sample.drink == 0)
    clock += 5; bytes[21] = 25; bytes[16] = 201; bytes[8] |= 64; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 201 && client.rows[0].sample.drink == 1)
    clock += 5; bytes[4] = 2; bytes[21] = 30; bytes[8] = 5; bytes[16] = 0; receive()
    precondition(client.rows[0].currentLamp(at: Date()) == nil)
    bytes[4] = 3; bytes[16] = 207; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 207)
    bytes[16] = 203; bytes[8] |= 192; receive()
    bytes[16] = 207; bytes[8] = 5; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 203)
    clock += 5; bytes[21] = 35; receive()
    precondition(client.rows[0].currentLamp(at: Date())?.code == 207)
    clock += 5; bytes[4] = 2; bytes[21] = 40; bytes[16] = 0
    bytes[10] = 0; bytes[11] = 128; receive()
    precondition(client.rows[0].currentLamp(at: Date()) == nil)
    bytes[10] = 145; bytes[11] = 0
    precondition(central.connections.isEmpty)
    bytes[8] = 5
    bytes[7] = 38; bytes[4] = 2; bytes[21] = 20; bytes[16] = 0; receive()
    client.setArrivalReminder(true, for: vin.identifier)
    var passiveRecovery: [Date] = []
    client.onBluetoothTemperature = { passiveRecovery.append($0) }
    client.setForeground(false)
    precondition(central.isScanning)
    bytes[4] = 1; bytes[17] = 2; bytes[21] = 25; receive()
    precondition(client.rows[0].sample.uptime == 20 && client.knownTargetLabel(vin.identifier) == "14°C")
    clock += 5
    bytes[4] = 2; bytes[17] = 176; bytes[16] = 1; receive()
    precondition(passiveRecovery == [client.rows[0].received] && client.measuringID == nil)
    receive()
    precondition(passiveRecovery.count == 1)
    precondition(client.measurementLog.receivedTargets.last == 14000 && central.connections.isEmpty && vin.writeCount == 0)
    bytes[17] = 0; bytes[18] = 0; bytes[20] = 128; bytes[21] = 30; receive()
    precondition(client.knownTargetLabel(vin.identifier) == "—")
    precondition(passiveRecovery.count == 1) // Batched second sample cannot authorize a restart.
    client.setArrivalReminder(false, for: vin.identifier)
    precondition(!central.isScanning && client.measuringID == nil)
    client.setForeground(true)
    bytes[7] = 41; bytes[4] = 2; bytes[21] = 35; bytes[16] = 0
    bytes[17] = 176; bytes[18] = 54; bytes[20] = 0; receive()
    client.startMeasuring(vin.identifier)
    let sampleAt = client.activityMeasurement!.sample!.received
    var activityUpdates = 0
    client.onMeasurementChanged = { start in precondition(!start); activityUpdates += 1 }
    bytes[4] = 3; bytes[16] = 100; receive()
    receive()
    precondition(activityUpdates == 1 && client.activityMeasurement?.sample?.lampReading?.value.code == 100 &&
                 client.activityMeasurement?.sample?.lampReading?.date == sampleAt &&
                 client.activityMeasurement?.sample?.received == sampleAt && central.connections.isEmpty)
    bytes[16] = 203; bytes[8] |= 192; receive()
    precondition(activityUpdates == 2 && client.activityMeasurement?.sample?.lampReading?.value.code == 203)
    client.onMeasurementChanged = nil
    client.stopMeasuring()
    print("Broadcast-only V3 lamp transitions notify the activity once without refreshing temperature.")
    print("0.1.38 V1/V2 coexistence, target read/reset and background-requested passive scan without a GATT link passed.")
}

private func checkPassiveHome() {
    let suite = "test.1203.home." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let device = CBPeripheral(), other = CBPeripheral()
    var packet: [UInt8] = [255,255,86,76,1,0,1,37,5,96, 18,1,17,1,15,1, 0,0,0,0,0, 30,0,0,0]
    func fore(_ client: Product1203Client) -> CBCentralManager {
        client.setForeground(true)
        let central = CBCentralManager.latest!
        client.centralManagerDidUpdateState(central)
        return central
    }
    func deliver(_ client: Product1203Client, _ central: CBCentralManager, _ peripheral: CBPeripheral,
                 _ bytes: [UInt8]?, _ name: String?) {
        var info: [String: Any] = [CBAdvertisementDataIsConnectable: NSNumber(value: false)]
        info[CBAdvertisementDataManufacturerDataKey] = bytes.map { Data($0) }
        info[CBAdvertisementDataLocalNameKey] = name
        client.centralManager(central, didDiscover: peripheral, advertisementData: info, rssi: -45)
    }
    let client = Product1203Client(defaults: defaults)
    let manager = fore(client)
    precondition(manager.isScanning)
    deliver(client, manager, device, [1], "VIN01")
    deliver(client, manager, device, nil, "VIN01")
    precondition(client.rows.isEmpty && client.homeProbeIDs(at: Date()).isEmpty)
    deliver(client, manager, device, packet, "VINLUMIS")
    let time = client.rows[0].received
    precondition(client.homeProbeIDs(at: Date()).isEmpty)
    deliver(client, manager, device, nil, "VIN01")
    deliver(client, manager, other, packet, "VIN02")
    deliver(client, manager, device, packet, nil)
    precondition(Set(client.homeProbeIDs(at: Date())) == [device.identifier, other.identifier])
    precondition(client.knownTitle(device.identifier) == "VIN01" && client.rows[0].wineTemperature == 27.35)
    precondition(client.rows[0].received == time)
    precondition(client.homeProbeIDs(at: time.addingTimeInterval(14.99)).contains(device.identifier))
    precondition(!client.homeProbeIDs(at: time.addingTimeInterval(15)).contains(device.identifier))
    precondition(!client.rows[0].isFresh(at: time.addingTimeInterval(16)) && client.rows[0].isDisplayable(at: time.addingTimeInterval(16)))
    packet[21] += 5; packet[10] += 2
    deliver(client, manager, device, packet, "VIN03")
    precondition(client.knownTitle(device.identifier) == "VIN03" && client.rows[0].wineTemperature == 27.45)
    precondition(client.knownProbeIDs.isEmpty && client.measuringID == nil && client.session == nil &&
                 manager.connections.isEmpty && client.measurementLog.devices.isEmpty && device.writeCount == 0)
    manager.state = .poweredOff; client.centralManagerDidUpdateState(manager)
    precondition(client.homeProbeIDs(at: Date()).isEmpty && !client.rows[0].isFresh(at: Date()))
    manager.state = .poweredOn; client.centralManagerDidUpdateState(manager)
    client.setForeground(false); client.setForeground(true)
    deliver(client, manager, device, packet, "VIN01")
    precondition(client.homeProbeIDs(at: Date()).isEmpty)
    packet[21] += 5
    deliver(client, manager, device, packet, "VIN01")
    precondition(client.homeProbeIDs(at: Date()) == [device.identifier] && manager.connections.isEmpty)
    client.resetAccount(to: "next")
    precondition(client.homeProbeIDs(at: Date()).isEmpty)
    for invalid in ["VINLUMIS", "VIN1", "VIN０１", "VIN01 ", "vin01", "VIN012345678", "VIN01\n"] {
        precondition(DeviceAlias.publicCode(invalid) == nil)
    }
    // Build 103 can remember the selected UUID without a GATT subscription
    // or alias. Observing the occupied instrument must not enqueue a connection.
    let uuid = device.identifier.uuidString
    defaults.set([uuid], forKey: "vinlumis.1203.known.local")
    defaults.set(uuid, forKey: "vinlumis.1203.measuring.local")
    let migrated = Product1203Client(defaults: defaults)
    let central = fore(migrated)
    deliver(migrated, central, device, packet, "VIN01")
    precondition(migrated.knownTitle(device.identifier) == "VIN01" && migrated.homeProbeIDs(at: Date()) == [device.identifier])
    precondition(migrated.measuringID == device.identifier && central.connections.isEmpty && device.writeCount == 0)
    let reopened = Product1203Client(defaults: defaults)
    precondition(reopened.knownTitle(device.identifier) == "VIN01" && reopened.rows.isEmpty)
    let reopenedCentral = fore(reopened)
    deliver(reopened, reopenedCentral, device, packet, nil)
    let sampleTime = reopened.rows[0].received
    precondition(reopened.rows[0].title == "VIN01")
    deliver(reopened, reopenedCentral, device, nil, "VINLUMIS")
    precondition(reopened.rows[0].title != "VIN01" && reopened.rows[0].received == sampleTime)
    precondition(Product1203Client(defaults: defaults).knownTitle(device.identifier) != "VIN01")
    defaults.set([uuid: "餐厅"], forKey: "vinlumis.1203.aliases.local")
    let owner = Product1203Client(defaults: defaults)
    let ownerCentral = fore(owner)
    deliver(owner, ownerCentral, device, packet, "VIN01")
    precondition(owner.knownTitle(device.identifier) == "餐厅")
    print("Passive home, names, two devices, original 103 selection, no connection/write, and online-only expiry passed.")
}

import Foundation

@main struct Product1203ClientChecks {
    static func main() {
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
        precondition(client.rows[0].targetLabel == "目标：—")
        read(a, range, new.data)
        precondition(client.rows[0].targetLabel == "目标：20.5°C" && client.rows[1].targetLabel == "目标：—")
        precondition(client.phase == .ready && client.range == new && client.message?.contains("已生效") == true)
        client.saveRange(old, in: session)
        a.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: a, error: nil)
        precondition(client.phase == .failed && client.range == nil)
        client.retry(session); connect(a); read(a, access, Data([1])); read(a, range, new.data)
        read(a, alias, Data())
        precondition(client.phase == .ready && client.range == new && client.message?.contains("不同") == true)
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
        precondition(client.rows[0].targetLabel == "目标：—")
        client.resetAccount(to: "A")
        precondition(client.knownProbeIDs == [a.identifier] && client.knownTitle(a.identifier) == "新名称" &&
                     client.knownTargetLabel(a.identifier) == "目标：20.5°C" && client.rows.isEmpty && client.measuringID == nil)
        discover(a, packet)
        precondition(client.rows[0].targetLabel == "目标：20.5°C" && !client.rows[0].verifiedOnThisPhone)
        precondition(client.rows[0].alias == "新名称" && client.rows[0].isKnownOnThisPhone)
        precondition(client.rows[0].wineTemperature == nil && client.measurementLog.devices.isEmpty)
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
        precondition(client.rows[0].targetLabel == "目标：—" && client.rows[0].isKnownOnThisPhone &&
                     !client.rows[0].verifiedOnThisPhone && client.rows[0].alias == nil)
        discover(b, unbonded); client.startMeasuring(b.identifier); client.stopMeasuring()
        client.expireNearby(at: Date().addingTimeInterval(Product1203Client.nearbyRetention + 1))
        precondition(client.rows.isEmpty && Set(client.knownProbeIDs) == [a.identifier, b.identifier])
        let migratedID = UUID()
        defaults.set([migratedID.uuidString: 12500], forKey: "vinlumis.1203.targets.user.v92")
        let restored = Product1203Client(account: "v92", defaults: defaults)
        precondition(restored.rows.isEmpty && restored.knownProbeIDs == [migratedID] &&
                     restored.knownTargetLabel(migratedID) == "目标：12.5°C" && restored.measuringID == nil)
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
        precondition(client.knownTargetLabel(factory.identifier) == "目标：—")
        client.peripheral(factory, didWriteValueFor: range, error: nil)
        read(factory, range, expected.data)
        precondition(client.phase == .ready && client.knownTargetLabel(factory.identifier) == "目标：14°C")
        client.close(initial)
        factory.state = .disconnected
        client.centralManager(central, didDisconnectPeripheral: factory, error: nil)
        client.setForeground(false); precondition(!central.isScanning)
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
        precondition(client.measuringID == a.identifier && client.rows.count == 1 && client.knownTargetLabel(a.identifier) == "目标：—")
        precondition(client.knownTitle(a.identifier) != "新名称" && client.measurementLog.devices == [a.identifier])
        connect(a); read(a, access, Data([1])); read(a, range, expected.data); read(a, alias, Data("VIN01".utf8))
        precondition(client.session == nil && client.knownTitle(a.identifier) == "VIN01" && client.knownTargetLabel(a.identifier) == "目标：14°C")
        client.stopMeasuring()
        client.resetAccount(to: "D"); client.resumeGuestMeasurementIfNeeded()
        precondition(client.measuringID == nil && !central.isScanning && client.knownProbeIDs.isEmpty)
        client.resetAccount(to: "C"); client.resumeGuestMeasurementIfNeeded()
        precondition(client.measuringID == nil && !central.isScanning)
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

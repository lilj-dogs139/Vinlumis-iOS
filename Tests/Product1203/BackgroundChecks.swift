import Foundation

@main struct BackgroundChecks {
    static func main() {
        let suite = "test.1203.background." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock: TimeInterval = 1_000
        let client = Product1203Client(account: "A", defaults: defaults, tick: { clock })
        client.setForeground(true)
        let central = CBCentralManager.latest!
        client.centralManagerDidUpdateState(central)
        let vin01 = CBPeripheral(), other = CBPeripheral()
        let access = CBCharacteristic(Product1203Client.accessID, .read)
        let temp = CBCharacteristic(Product1203Client.temperatureID, .notify)
        let range = CBCharacteristic(Product1203Client.rangeID, [.read, .write])
        let alias = CBCharacteristic(Product1203Client.aliasID, [.read, .write])
        let target = CBCharacteristic(Product1203Client.sampleTargetID, .read)
        let lamp = CBCharacteristic(Product1203Client.sampleLampID, .read)
        let service = CBService([access, range, temp, alias, target, lamp])
        let packet: [UInt8] = [255,255,86,76,1,0,1,35,5,72, 10,1, 12,1, 20,1, 0, 8,0,0,0, 60,0,0,0]

        func advertise(_ peripheral: CBPeripheral, _ bytes: [UInt8]) {
            client.centralManager(central, didDiscover: peripheral, advertisementData:
                [CBAdvertisementDataManufacturerDataKey: Data(bytes)], rssi: -50)
        }
        func finishDiscovery(_ client: Product1203Client, _ peripheral: CBPeripheral) {
            peripheral.services = [service]
            client.peripheral(peripheral, didDiscoverServices: nil)
            client.peripheral(peripheral, didDiscoverCharacteristicsFor: service, error: nil)
        }
        func read(_ client: Product1203Client, _ p: CBPeripheral, _ field: CBCharacteristic, _ bytes: Data) {
            field.value = bytes
            client.peripheral(p, didUpdateValueFor: field, error: nil)
        }
        func notify(_ client: Product1203Client, _ p: CBPeripheral, _ uptime: UInt32, _ probe1: UInt8 = 11, drink: UInt8 = 0, missing: Bool = false, version: UInt8 = 35) {
            var body = Data(packet[4...16])
            body[3] = version
            body[6] = probe1
            if missing { body[6] = 0; body[7] = 128 }
            body[12] = drink
            var le = uptime.littleEndian
            withUnsafeBytes(of: &le) { body.append(contentsOf: $0) }
            read(client, p, temp, body)
        }

        var old = packet; old[7] = 34
        advertise(other, old); client.startMeasuring(other.identifier)
        precondition(central.connections.isEmpty)
        client.stopMeasuring()
        advertise(vin01, packet); client.startMeasuring(vin01.identifier)
        precondition(central.connections == [vin01.identifier])
        vin01.state = .connected; client.centralManager(central, didConnect: vin01)
        finishDiscovery(client, vin01)
        precondition(vin01.lastRead === access && vin01.notificationRequests.isEmpty && vin01.lastWrite == nil)
        // An advertised bond can belong to another phone. Do not subscribe
        // or trigger system pairing if the public per-peer access hint is zero.
        read(client, vin01, access, Data([0]))
        precondition(vin01.notificationRequests.isEmpty && central.cancellations == [vin01.identifier])
        vin01.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: vin01, error: nil)
        client.stopMeasuring()
        var nextAdvertisement = packet
        nextAdvertisement[21] += 1
        clock += 1
        advertise(vin01, nextAdvertisement)
        client.startMeasuring(vin01.identifier)
        vin01.state = .connected; client.centralManager(central, didConnect: vin01)
        finishDiscovery(client, vin01); read(client, vin01, access, Data([1]))
        precondition(vin01.notificationRequests == [true])
        temp.isNotifying = true
        client.peripheral(vin01, didUpdateNotificationStateFor: temp, error: nil)
        client.setForeground(false)
        let before = client.measurementLog.devices.count
        var recoverySamples: [Date] = []
        client.onBluetoothTemperature = { recoverySamples.append($0) }
        for uptime in stride(from: UInt32(65), through: 265, by: 5) {
            clock += 5
            notify(client, vin01, uptime)
        }
        precondition(client.measurementLog.devices.count == before + 41)
        precondition(recoverySamples.count == 41)
        let current = client.activityMeasurement!.sample!
        precondition(current.id == vin01.identifier && current.sample.uptime == 265 && current.sample.reset == 8)
        precondition(current.sample.temperatures == [267,268,276])
        notify(client, other, 270); notify(client, vin01, 265); notify(client, vin01, 260)
        read(client, vin01, temp, Data(repeating: 0, count: 16))
        var queued = packet; queued[21] = 80; advertise(vin01, queued)
        precondition(client.measurementLog.devices.count == before + 41 && client.activityMeasurement!.sample!.received == current.received)
        precondition(recoverySamples.count == 41 && recoverySamples.last == current.received)
        let settings = client.open(vin01.identifier)!
        let requestsBeforeOpen = central.connections.count
        finishDiscovery(client, vin01); read(client, vin01, access, Data([1]))
        read(client, vin01, range, TemperatureRange.defaultRange.data)
        read(client, vin01, alias, Data("VIN01".utf8))
        clock += 5
        notify(client, vin01, 270)
        precondition(client.phase == .ready && client.activityMeasurement?.name == "VIN01")
        let proposed = TemperatureRange(target: "16")!
        client.saveRange(proposed, in: settings)
        precondition(vin01.writeCount == 1 && client.phase == .writing)
        // Drop the physical connection while the locked sheet awaits its
        // write response. Measurement must recover without replaying it.
        let beforeDisconnect = client.measurementLog.breaks
        let lastTemperature = client.activityMeasurement?.lastValid?.received
        var disconnectPublished = false
        client.onMeasurementChanged = { _ in disconnectPublished = true }
        vin01.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: vin01, error: nil)
        precondition(client.measurementLog.breaks > beforeDisconnect)
        precondition(disconnectPublished && client.activityMeasurement?.linkInterrupted == true &&
                     client.activityMeasurement?.lastValid?.received == lastTemperature)
        precondition(client.phase == .failed && client.message?.contains("待核对") == true &&
                     central.connections.count == requestsBeforeOpen + 1 && central.connections.last == vin01.identifier)
        vin01.state = .connected; client.centralManager(central, didConnect: vin01)
        temp.isNotifying = false
        finishDiscovery(client, vin01); read(client, vin01, access, Data([1]))
        temp.isNotifying = true; client.peripheral(vin01, didUpdateNotificationStateFor: temp, error: nil)
        clock += 5; notify(client, vin01, 275)
        precondition(client.activityMeasurement?.linkInterrupted == false)
        precondition(client.activityMeasurement?.sample?.sample.uptime == 275 && client.phase == .failed && vin01.writeCount == 1)

        // The phone does not run callbacks for a minute. Buffered frames
        // advance their counters and include a ready transition. They must
        // not reach activity, history or the arrival-notification detector.
        let logged = client.measurementLog.devices.count
        let recoveryCount = recoverySamples.count
        let lastDate = client.activityMeasurement!.sample!.received
        clock += 60
        notify(client, vin01, 280); notify(client, vin01, 285, drink: 1)
        precondition(client.measurementLog.devices.count == logged && client.activityMeasurement?.sample?.received == lastDate)
        precondition(recoverySamples.count == recoveryCount)
        notify(client, vin01, 335)
        precondition(client.measurementLog.devices.count == logged + 1 && client.activityMeasurement?.sample?.sample.uptime == 335)
        // Rechecking the uncertain write stays a manual action. Discovering
        // settings compares the unsent result and leaves the write count alone.
        client.retry(settings)
        finishDiscovery(client, vin01); read(client, vin01, access, Data([1]))
        read(client, vin01, range, TemperatureRange.defaultRange.data); read(client, vin01, alias, Data("VIN01".utf8))
        precondition(client.phase == .ready && client.message?.contains("不同") == true && vin01.writeCount == 1)
        client.close(settings)
        clock += 5; notify(client, vin01, 340)
        precondition(client.activityMeasurement?.sample?.sample.uptime == 340)
        // A reboot creates a new connection and lower uptime. Two paced
        // frames are necessary without a fresh advertisement from the device.
        vin01.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: vin01, error: nil)
        vin01.state = .connected; client.centralManager(central, didConnect: vin01)
        finishDiscovery(client, vin01)
        notify(client, vin01, 5); notify(client, vin01, 10)
        precondition(client.activityMeasurement?.sample == nil)
        clock += 5; notify(client, vin01, 15)
        precondition(client.activityMeasurement?.sample?.sample.uptime == 15)
        vin01.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: vin01, error: nil)
        clock += 700
        vin01.state = .connected; client.centralManager(central, didConnect: vin01)
        finishDiscovery(client, vin01)
        notify(client, vin01, 45); notify(client, vin01, 50)
        precondition(client.activityMeasurement?.sample == nil)
        clock += 5; notify(client, vin01, 55)
        precondition(client.activityMeasurement?.sample?.sample.uptime == 55)

        // Simulate an OS-restored background launch with an encrypted,
        // already subscribed peripheral and no new manufacturer advertisements.
        vin01.state = .connected
        let restored = Product1203Client(account: "A", defaults: defaults, tick: { clock })
        let restoredCentral = CBCentralManager.latest!
        restored.centralManager(restoredCentral, willRestoreState: [CBCentralManagerRestoredStatePeripheralsKey: [other, vin01]])
        finishDiscovery(restored, vin01)
        notify(restored, vin01, 20); notify(restored, vin01, 25)
        precondition(restored.activityMeasurement?.sample == nil)
        clock += 5; notify(restored, vin01, 30); notify(restored, other, 35)
        precondition(restored.activityMeasurement?.sample?.sample.uptime == 30 &&
                     restored.measurementLog.devices == [vin01.identifier] && restoredCentral.cancellations == [other.identifier])
        let lastValid = restored.activityMeasurement!.lastValid!
        clock += 5; notify(restored, vin01, 35, missing: true)
        precondition(restored.activityMeasurement?.sample?.wineTemperature == nil &&
                     restored.activityMeasurement?.lastValid?.received == lastValid.received)
        restoredCentral.state = .poweredOff; restored.centralManagerDidUpdateState(restoredCentral)
        precondition(restored.activityMeasurement?.sample == nil && restored.activityMeasurement?.id == vin01.identifier &&
                     restored.activityMeasurement?.lastValid?.received == lastValid.received)
        restored.resetAccount(to: "B")
        notify(restored, vin01, 285)
        precondition(restored.activityMeasurement == nil && restored.rows.isEmpty)
        vin01.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: vin01, error: nil)
        let lastRequest = central.connections.count
        vin01.state = .connected; client.centralManager(central, didConnect: vin01)
        // Disconnect again before authentication produced its first sample.
        vin01.state = .disconnected; client.centralManager(central, didDisconnectPeripheral: vin01, error: nil)
        client.setForeground(false)
        precondition(central.connections.count == lastRequest)
        client.stopMeasuring(); notify(client, vin01, 285)
        precondition(client.activityMeasurement == nil && !central.isScanning)

        let upgrade = Product1203Client(account: "upgrade", defaults: defaults, tick: { clock })
        upgrade.setForeground(true)
        let upgradeCentral = CBCentralManager.latest!
        upgrade.centralManagerDidUpdateState(upgradeCentral)
        var advertised = packet; advertised[7] = 33
        upgrade.centralManager(upgradeCentral, didDiscover: other, advertisementData:
            [CBAdvertisementDataManufacturerDataKey: Data(advertised)], rssi: -50)
        upgrade.startMeasuring(other.identifier)
        precondition(upgradeCentral.connections.isEmpty)
        clock += 600
        advertised[7] = 35; advertised[21] = 80
        upgrade.centralManager(upgradeCentral, didDiscover: other, advertisementData:
            [CBAdvertisementDataManufacturerDataKey: Data(advertised)], rssi: -50)
        precondition(upgrade.activityMeasurement?.sample?.sample.firmware == "0.1.35" &&
                     upgradeCentral.connections == [other.identifier])
        other.state = .connected; upgrade.centralManager(upgradeCentral, didConnect: other)
        finishDiscovery(upgrade, other)
        clock += 5; notify(upgrade, other, 85)
        precondition(upgrade.activityMeasurement?.sample?.sample.uptime == 85)
        // GATT only. A second phone changed the target while the first phone was sleeping.
        upgrade.setForeground(false)
        clock += 5; notify(upgrade, other, 90, version: 38)
        precondition(other.lastRead === target)
        read(upgrade, other, target, Data([90,0,0,0,0xb0,0x36,0,0]))
        precondition(upgrade.activityMeasurement?.sample?.targetMilli == 14000)
        clock += 5; notify(upgrade, other, 95, version: 38)
        precondition(upgrade.activityMeasurement?.sample?.targetMilli == 14000)
        read(upgrade, other, target, Data([95,0,0,0,0x80,0x3e,0,0]))
        precondition(upgrade.activityMeasurement?.sample?.targetMilli == 16000)
        clock += 5; notify(upgrade, other, 100, drink: 1, version: 38)
        read(upgrade, other, target, Data([95,0,0,0,0x80,0x3e,0,0]))
        precondition(upgrade.activityMeasurement?.sample?.sample.uptime == 100 &&
                     upgrade.activityMeasurement?.sample?.targetMilli == 16000)
        for sec: UInt32 in [105,110,115,120] {
            clock += 5; notify(upgrade, other, sec, version: 38)
            precondition(upgrade.activityMeasurement?.sample?.sample.uptime == sec)
        }
        read(upgrade, other, target, Data([105,0,0,0,0xb0,0x36,0,0]))
        precondition(upgrade.activityMeasurement?.sample?.targetMilli == 16000)
        clock += 5; notify(upgrade, other, 125, version: 39)
        precondition(other.lastRead === lamp && upgrade.activityMeasurement?.sample?.sample.uptime == 125)
        let temperatureAt = upgrade.activityMeasurement!.sample!.received
        var lampUpdates = 0
        upgrade.onMeasurementChanged = { start in precondition(!start); lampUpdates += 1 }
        read(upgrade, other, lamp, Data([125,0,0,0,156]))
        precondition(lampUpdates == 1 && upgrade.activityMeasurement?.sample?.lampReading?.value.code == 156 &&
                     upgrade.activityMeasurement?.sample?.lampReading?.date == temperatureAt)
        read(upgrade, other, lamp, Data([125,0,0,0,156]))
        precondition(lampUpdates == 1 && upgrade.activityMeasurement?.sample?.received == temperatureAt)
        upgrade.onMeasurementChanged = nil
        clock += 5; notify(upgrade, other, 130, drink: 1, version: 39)
        read(upgrade, other, lamp, Data([125,0,0,0,156]))
        precondition(upgrade.rows.first(where: { $0.id == other.identifier })?.lampReading == nil)
        print("1203 notification subscription, 41 background samples, freshness, reconnect, settings sharing, restore and isolation passed.")
    }
}

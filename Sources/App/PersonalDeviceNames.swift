import Combine
import CryptoKit
import Foundation

final class PersonalDeviceNames: ObservableObject {
    @Published private(set) var values: [String: String] = [:]
    struct Pending: Codable, Equatable {
        let instanceID: String
        let name: String?
    }
    private(set) var pending: [String: Pending] = [:]
    private var knownInstances: [String: String] = [:]
    var onLocalChange: (() -> Void)?
    private var account: String?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        switchAccount(nil)
    }

    private var storageKey: String {
        let identity = account.map { "account:" + $0 } ?? "local"
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return "vinlumis.device.personal-names.v1." + digest
    }

    func switchAccount(_ userID: String?) {
        account = userID
        values = (defaults.data(forKey: storageKey)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        pending = (defaults.data(forKey: storageKey + ".pending")).flatMap {
            try? JSONDecoder().decode([String: Pending].self, from: $0)
        } ?? [:]
        knownInstances = (defaults.data(forKey: storageKey + ".instances")).flatMap {
            try? JSONDecoder().decode([String: String].self, from: $0)
        } ?? [:]
    }

    func shortName(for model: AppModel) -> String { values[model.id.uuidString] ?? model.deviceCode }
    func displayName(for model: AppModel) -> String { "驭酒仪 " + shortName(for: model) }

    @discardableResult func set(_ value: String, for id: UUID,
                                hardwareID: String? = nil) -> Bool {
        guard DeviceShortName.valid(value) else { return false }
        values[id.uuidString] = value
        if let hardwareID, let instanceID = knownInstances[hardwareID] {
            pending[hardwareID] = Pending(instanceID: instanceID, name: value)
        }
        save()
        onLocalChange?()
        return true
    }

    func remove(_ id: UUID, hardwareID: String? = nil) {
        values[id.uuidString] = nil
        if let hardwareID, let instanceID = knownInstances[hardwareID] {
            pending[hardwareID] = Pending(instanceID: instanceID, name: nil)
        }
        save()
        onLocalChange?()
    }

    func learn(_ row: CloudDeviceRegistration, localID: UUID) {
        guard row.active, let instanceID = row.instanceID else { return }
        let old = knownInstances[row.deviceID]
        var changed = false
        if old != nil && old != instanceID {
            if values[localID.uuidString] != nil { values[localID.uuidString] = nil; changed = true }
            pending[row.deviceID] = nil
        } else if old == nil, let local = values[localID.uuidString],
                  pending[row.deviceID] == nil {
            pending[row.deviceID] = Pending(instanceID: instanceID, name: local)
        }
        knownInstances[row.deviceID] = instanceID
        if pending[row.deviceID] == nil && values[localID.uuidString] != row.personalName {
            values[localID.uuidString] = row.personalName
            changed = true
        }
        if changed || old != instanceID || pending[row.deviceID] != nil { save() }
    }

    func acknowledge(_ row: CloudDeviceRegistration, localID: UUID) {
        guard let instanceID = row.instanceID,
              pending[row.deviceID]?.instanceID == instanceID,
              pending[row.deviceID]?.name == row.personalName else { return }
        pending[row.deviceID] = nil
        values[localID.uuidString] = row.personalName
        save()
    }

    func forget(_ id: UUID, hardwareID: String?) {
        values[id.uuidString] = nil
        if let hardwareID {
            knownInstances[hardwareID] = nil
            pending[hardwareID] = nil
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: storageKey) }
        if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: storageKey + ".pending") }
        if let data = try? JSONEncoder().encode(knownInstances) { defaults.set(data, forKey: storageKey + ".instances") }
    }
}

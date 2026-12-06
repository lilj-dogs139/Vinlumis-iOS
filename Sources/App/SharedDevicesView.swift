import SwiftUI

// Account-backed selections are separate from Bluetooth devices and activity preferences.
final class SharedDeviceStore: ObservableObject {
    @Published private(set) var devices: [SharedDevice] = []
    @Published private(set) var visibleUntil = Date.distantPast
    @Published private(set) var viewerID: String?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    let client: HermesClient
    private var epoch = 0
    init(client: HermesClient) { self.client = client }
    func reset() {
        epoch += 1; devices = []; viewerID = client.userID; visibleUntil = .distantPast; message = ""
    }
    func hide() {
        epoch += 1; devices = devices.map { $0.hidden() }; visibleUntil = .distantPast
    }
    func visibleDevices(at date: Date) -> [SharedDevice] {
        guard client.authenticated, viewerID == client.userID else { return [] }
        return date < visibleUntil ? devices : devices.map { $0.hidden() }
    }
    @MainActor func refresh() async {
        if viewerID != client.userID { reset() }
        guard client.authenticated, !busy else { return }
        epoch += 1
        let requested = epoch; let owner = client.userID
        do {
            let value = try await client.sharedDevices(selectedOnly: true)
            guard requested == epoch, owner == client.userID, !Task.isCancelled else { return }
            devices = value.devices; visibleUntil = value.visibleUntil; message = ""
        } catch {
            guard requested == epoch, owner == client.userID, !Task.isCancelled else { return }
            hide(); message = error.localizedDescription
        }
    }
    @MainActor func select(_ id: String, selected: Bool) async throws {
        guard !busy else { throw CancellationError() }
        epoch += 1; let requested = epoch; let owner = client.userID; busy = true
        defer { busy = false }
        do {
            try await client.followSharedDevice(id: id, selected: selected)
            guard requested == epoch, owner == client.userID else { throw CancellationError() }
            let value = try await client.sharedDevices(selectedOnly: true)
            guard requested == epoch, owner == client.userID else { throw CancellationError() }
            devices = value.devices; visibleUntil = value.visibleUntil; viewerID = owner; message = ""
        } catch {
            if requested == epoch, owner == client.userID { hide(); message = error.localizedDescription }
            throw error
        }
    }
}

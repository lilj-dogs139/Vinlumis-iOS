import Foundation
import WatchConnectivity
import UserNotifications

@MainActor final class WatchReminderBridge: NSObject, WCSessionDelegate {
    static let shared = WatchReminderBridge()
    private struct Pending {
        let event: WatchReminder
        let completion: (String) -> Void
        var transfer: WCSessionUserInfoTransfer?
    }
    private var pending: [String: Pending] = [:]
    private var fallbacks = ReminderFallbackRegistry()
    private var calibrationMaintenanceDevices: Set<String> = []
    private var link: WCSession?
    private var latestPush: (String, String)?
    var onPushToken: ((String?, String?) -> Void)? {
        didSet { if let latestPush { onPushToken?(latestPush.0, latestPush.1) } }
    }
    var remoteDelivery: ((WatchReminder) async -> Bool)?
    override private init() {
        super.init()
        if WCSession.isSupported() { link = .default; link?.delegate = self; link?.activate() }
    }
    func deliver(title: String, body: String, deviceID: String, eventID: String? = nil, completion: @escaping (String) -> Void) {
        guard !calibrationMaintenanceDevices.contains(deviceID) else {
            completion("温度校准维护中，到温提醒已暂停")
            return
        }
        let now = Date()
        let event = WatchReminder(id: eventID.flatMap(UUID.init(uuidString:))?.uuidString ?? UUID().uuidString, deviceID: deviceID, title: title, body: body,
                                  createdAt: now, expiresAt: now.addingTimeInterval(4))
        pending[event.id] = Pending(event: event, completion: completion)
        guard let link, link.activationState == .activated, link.isPaired, link.isWatchAppInstalled else {
            phoneFallback(event.id); return
        }
        completion("正在优先发送到手表")
        if link.isReachable {
            link.sendMessage(event.message, replyHandler: { reply in
                Task { @MainActor in
                    if reply["accepted"] as? Bool == true { self.accepted(event.id) }
                    else { self.phoneFallback(event.id) }
                }
            }, errorHandler: { _ in
                Task { @MainActor in self.phoneFallback(event.id) }
            })
        } else {
            if let remoteDelivery {
                Task { @MainActor in
                    if await remoteDelivery(event), let item = self.pending.removeValue(forKey: event.id) {
                        item.completion("已提交手表推送，等待系统投递")
                    } else { self.phoneFallback(event.id) }
                }
            } else {
                // Background delivery is not immediate. An expired offer never vibrates.
                pending[event.id]?.transfer = link.transferUserInfo(event.message)
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self.phoneFallback(event.id)
        }
    }
    private func accepted(_ id: String) {
        guard let item = pending.removeValue(forKey: id) else { return }
        item.transfer?.cancel()
        item.completion("手表已接收提醒")
        ActivityDiagnosticLog.shared.record("arrival_watch_accepted", ["event": id])
    }
    func cancel(deviceID: String) {
        let identifiers = Array(Set(
            pending.keys.filter({ pending[$0]?.event.deviceID == deviceID }) +
            fallbacks.cancel(deviceID: deviceID)))
        for id in identifiers {
            pending.removeValue(forKey: id)?.transfer?.cancel()
        }
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: identifiers.map { "arrival-" + $0 })
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: identifiers.map { "arrival-" + $0 })
    }
    func setCalibrationMaintenance(_ active: Bool, deviceID: String) {
        if active {
            calibrationMaintenanceDevices.insert(deviceID)
            cancel(deviceID: deviceID)
        } else {
            calibrationMaintenanceDevices.remove(deviceID)
        }
    }
    private func phoneFallback(_ id: String) {
        guard let item = pending.removeValue(forKey: id) else { return }
        item.transfer?.cancel()
        let generation = fallbacks.register(id: id, deviceID: item.event.deviceID)
        let content = UNMutableNotificationContent()
        content.title = item.event.title; content.body = item.event.body; content.sound = .default
        content.userInfo = ["wineNotice": "ready", "arrivalID": id, "deviceID": item.event.deviceID]
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            Task { @MainActor in
                guard self.fallbacks.isCurrent(id: id, deviceID: item.event.deviceID,
                                               generation: generation),
                      !self.calibrationMaintenanceDevices.contains(item.event.deviceID) else {
                    _ = self.fallbacks.finish(id: id, deviceID: item.event.deviceID,
                                              generation: generation)
                    item.completion("温度校准维护中，到温提醒已暂停")
                    return
                }
                guard settings.authorizationStatus == .authorized else {
                    _ = self.fallbacks.finish(id: id, deviceID: item.event.deviceID,
                                              generation: generation)
                    item.completion("手表未确认，手机通知未获允许；请开启通知与触感")
                    return
                }
                center.add(.init(identifier: "arrival-" + id, content: content, trigger: nil)) { error in
                    Task { @MainActor in
                        let current = self.fallbacks.finish(id: id, deviceID: item.event.deviceID,
                                                            generation: generation)
                        if !current || self.calibrationMaintenanceDevices.contains(item.event.deviceID) {
                            center.removePendingNotificationRequests(withIdentifiers: ["arrival-" + id])
                            center.removeDeliveredNotifications(withIdentifiers: ["arrival-" + id])
                            item.completion("温度校准维护中，到温提醒已暂停")
                        } else {
                            item.completion(error == nil ? "已提交手机提醒（手表未确认接收）" : "手机提醒提交失败，请检查通知权限")
                        }
                    }
                }
            }
        }
        ActivityDiagnosticLog.shared.record("arrival_phone_fallback", ["event": id])
    }
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        self.session(session, didReceiveApplicationContext: session.receivedApplicationContext)
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            if !session.isPaired || !session.isWatchAppInstalled { self.latestPush = nil; self.onPushToken?(nil, nil) }
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let token = applicationContext["watchPushToken"] as? String,
              token.count >= 64, token.count <= 512, token.allSatisfy({ $0.isHexDigit }),
              let environment = applicationContext["environment"] as? String,
              ["sandbox", "production"].contains(environment) else { return }
        Task { @MainActor in
            guard self.link?.isPaired == true, self.link?.isWatchAppInstalled == true else { return }
            self.latestPush = (token, environment)
            self.onPushToken?(token, environment)
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            // Background offers must still belong to a live phone event.
            if let id = message["authorizeArrival"] as? String {
                let event = self.pending[id]?.event
                replyHandler(["allowed": event?.valid(at: Date()) == true &&
                    event.map { !self.calibrationMaintenanceDevices.contains($0.deviceID) } == true]); return
            }
            if let id = message["acceptedArrival"] as? String { self.accepted(id) }
            replyHandler(["ok": true])
        }
    }
}

import SwiftUI
import WatchKit
import WatchConnectivity
import UserNotifications

@main struct VinlumisWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) var delegate
    var body: some Scene {
        WindowGroup {
            ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "thermometer.medium").font(.largeTitle)
                Text("Vinlumis").font(.headline)
                Text("在 iPhone 设置 9–16°C 目标，到温优先提醒手表。").font(.footnote)
                Button("开启提醒") { WatchDelegate.authorize() }
                Text("手机可测试提醒；请保持蓝牙连接并允许手表通知。").font(.caption2).foregroundStyle(.secondary)
            }.padding()
            }
        }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate, WCSessionDelegate, UNUserNotificationCenterDelegate {
    private var pushToken: String?
    private var accepted = Set(UserDefaults.standard.stringArray(forKey: "acceptedArrivals") ?? [])
    private var processing = Set<String>()
    private var presented = Set<String>()
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
        WCSession.default.delegate = self; WCSession.default.activate()
        WKApplication.shared().registerForRemoteNotifications()
    }
    static func authorize() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        pushToken = deviceToken.map { String(format: "%02x", $0) }.joined()
        publishToken()
    }
    private func publishToken() {
        guard let pushToken, WCSession.default.activationState == .activated else { return }
        try? WCSession.default.updateApplicationContext(["watchPushToken": pushToken,
            "environment": Bundle.main.object(forInfoDictionaryKey: "VinlumisAPNsEnvironment") as? String ?? "sandbox"])
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) { publishToken() }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let event = WatchReminder.decode(message) else { replyHandler(["accepted": false]); return }
        receive(event) { replyHandler(["accepted": $0]) }
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let event = WatchReminder.decode(userInfo), event.valid(at: Date()), session.isReachable else { return }
        session.sendMessage(["authorizeArrival": event.id], replyHandler: { reply in
            guard reply["allowed"] as? Bool == true else { return }
            self.receive(event) { accepted in
                if accepted { session.sendMessage(["acceptedArrival": event.id], replyHandler: { _ in }, errorHandler: { _ in }) }
            }
        }, errorHandler: { _ in })
    }
    private func receive(_ event: WatchReminder, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            if self.accepted.contains(event.id) { completion(true); return }
            guard event.valid(at: Date()), !self.processing.contains(event.id) else { completion(false); return }
            self.processing.insert(event.id)
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                DispatchQueue.main.async {
                    guard settings.authorizationStatus == .authorized, event.valid(at: Date()) else {
                        self.processing.remove(event.id); completion(false); return
                    }
                    let content = UNMutableNotificationContent()
                    content.title = event.title; content.body = event.body; content.sound = .default
                    content.userInfo = ["arrivalID": event.id]
                    // A notification scheduled on watchOS stays on the watch,
                    // including while the paired iPhone is being used.
                    UNUserNotificationCenter.current().add(.init(identifier: "arrival-" + event.id, content: content, trigger: nil)) { error in
                        DispatchQueue.main.async {
                            self.processing.remove(event.id)
                            if error == nil {
                                self.accepted.insert(event.id)
                                if self.accepted.count > 128 { self.accepted = [event.id] }
                                UserDefaults.standard.set(Array(self.accepted), forKey: "acceptedArrivals")
                            }
                            completion(error == nil)
                        }
                    }
                }
            }
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                               withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async {
        if let id = notification.request.content.userInfo["arrivalID"] as? String {
            if self.presented.contains(id) { completionHandler([]); return }
            self.presented.insert(id); self.accepted.insert(id)
            if self.presented.count > 128 { self.presented = [id] }
            if self.accepted.count > 128 { self.accepted = [id] }
            UserDefaults.standard.set(Array(self.accepted), forKey: "acceptedArrivals")
        }
        WKInterfaceDevice.current().play(.success)
        completionHandler([.banner, .list])
        }
    }
}

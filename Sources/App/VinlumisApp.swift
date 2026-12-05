import SwiftUI
import Charts
import UserNotifications
import UIKit

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.content.userInfo["wineNotice"] as? String == "ready" || notification.request.identifier.hasPrefix("decant-") {
            DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
        completionHandler([.banner,.sound])
    }
}
@main struct VinlumisApp: App {
    @StateObject private var fleet = FleetModel()
    private let notificationDelegate = NotificationDelegate()
    init() {
        UNUserNotificationCenter.current().delegate = notificationDelegate
        _ = WatchReminderBridge.shared
    }
    var body: some Scene {
        WindowGroup {
            TabView {
                FleetView(fleet: fleet)
                    .tabItem { Label("设备", systemImage: "thermometer.medium") }
                NavigationStack {
                    AccountMoreView(client: fleet.hermes, shared: fleet.sharedDevices,
                                    refresh: { fleet.refreshCloud() })
                }.tabItem { Label("我的", systemImage: "person.crop.circle") }
            }
        }
    }
}

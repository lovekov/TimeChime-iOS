import SwiftUI
import UserNotifications

@main
struct TimeChimeApp: App {
    @StateObject private var coordinator = ScheduleCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(coordinator)
                .dynamicTypeSize(ChimeSettings.isLargeFont() ? .accessibility1 : .large)
                .preferredColorScheme(nil) // 深浅色跟随系统
                .task { coordinator.onAppear() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        coordinator.onSceneActive()
                    }
                }
        }
    }
}

/// 前台也展示通知横幅（默认前台不展示；报时需要用户听到并看到）。
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, ObservableObject {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        DiagLog.log("前台收到通知：\(notification.request.identifier)")
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        DiagLog.log("用户点开通知：\(response.notification.request.identifier)")
    }
}

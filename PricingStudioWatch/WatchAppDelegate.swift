import Foundation
import UserNotifications
import WatchKit

/// Registers this Watch's own APNs token with tollbooth-watchifier and
/// opens Grant Proxy from a content-free wake. There is no
/// WatchConnectivity session. The wrist does not approve from a
/// notification action.
final class WatchAppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // The wrist decides on the Grant Proxy screen, including how long.
        // The iPhone category (`ProofApprovalService.makeCategory()`, with
        // "Approve · 2 hours" / "Reject") is not registered here. Clearing
        // categories drops those actions on upgrade, so a tap opens this app.
        center.setNotificationCategories(Set<UNNotificationCategory>())
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            WKApplication.shared().registerForRemoteNotifications()
        }
    }

    func applicationDidBecomeActive() {
        Task { @MainActor in
            await WatchApprovalCenter.shared.refresh()
        }
    }

    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        Task { @MainActor in
            await WatchApprovalCenter.shared.register(deviceToken: deviceToken)
        }
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        Task { @MainActor in
            WatchApprovalCenter.shared.noteRegistrationFailure(error.localizedDescription)
        }
    }

    func didReceiveRemoteNotification(
        _ userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (WKBackgroundFetchResult) -> Void
    ) {
        Task { @MainActor in
            await WatchApprovalCenter.shared.refreshFromWake(userInfo)
            completionHandler(.newData)
        }
    }

    /// The protocol requirement is nonisolated. Foreground presentation does
    /// not hop to the main actor: there is no approval action to run.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Watchifier's APNs alert is the one buzz. Present it when this app
        // is already open. This app does not post a second local notification,
        // and it does not approve from a notification action.
        completionHandler([.banner, .list, .sound])
    }
}

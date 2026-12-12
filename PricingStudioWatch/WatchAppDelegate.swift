import Foundation
import PricingStudioCore
import UserNotifications
import WatchKit

/// Registers this Watch's own APNs token with tollbooth-watchifier and
/// presents Allow Access from a content-free wake. There is no
/// WatchConnectivity session.
final class WatchAppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Approve requires unlock. Reject is destructive and may complete locked.
        // The identifiers and options are `ProofApprovalService.makeCategory()`
        // (Doctrine #7): approve `.authenticationRequired`, reject `.destructive`.
        center.setNotificationCategories([ProofApprovalService.makeCategory()])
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

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard notification.request.content.categoryIdentifier == ProofApprovalService.categoryId else {
            return []
        }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await WatchApprovalCenter.shared.handleNotification(
            action: response.actionIdentifier,
            userInfo: response.notification.request.content.userInfo
        )
    }
}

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

    /// Same isolation as the iOS `NotificationDelegate`: these requirements are
    /// nonisolated, and `UNUserNotificationCenter` / `UNNotification` are not
    /// `Sendable`. Read what we need here, then hop to the main actor with
    /// Sendable values only.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let actionable = notification.request.content.categoryIdentifier == ProofApprovalService.categoryId
        completionHandler(actionable ? [.banner, .list, .sound] : [])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let request = ProofApprovalService.ApprovalRequest(
            userInfo: response.notification.request.content.userInfo
        )
        // The ObjC completion block isn't @Sendable. It runs once, after the
        // main-actor hop, same as the iOS delegate.
        let completion = WatchNotificationCompletion(run: completionHandler)
        Task { @MainActor in
            if let request {
                await WatchApprovalCenter.shared.handleNotification(action: action, request: request)
            }
            completion.run()
        }
    }
}

/// One-shot box so a non-Sendable notification completion can cross to the
/// main actor. Called exactly once.
private struct WatchNotificationCompletion: @unchecked Sendable {
    let run: () -> Void
}

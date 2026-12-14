import Foundation
import PricingStudioCore
import UserNotifications
import WatchKit

/// Registers this Watch's own APNs token with tollbooth-watchifier and
/// opens Grant Proxy from a content-free wake. There is no
/// WatchConnectivity session. The wrist does not approve from a
/// notification action.
final class WatchAppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    /// `applicationDidFinishLaunching` and the authorization callback must
    /// not each call `registerForRemoteNotifications`. A scene rebuild was
    /// enough to deliver the token again and `POST /register` for every key.
    private let remoteToken = RemoteTokenRequest()

    func applicationDidFinishLaunching() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // The wrist decides on the Grant Proxy screen, including how long.
        // The iPhone category (`ProofApprovalService.makeCategory()`, with
        // "Approve · 2 hours" / "Reject") is not registered here. Clearing
        // categories drops those actions on upgrade, so a tap opens this app.
        center.setNotificationCategories(Set<UNNotificationCategory>())
        let tokenGate = remoteToken
        guard tokenGate.claimAuthorizationRequest() else { return }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            guard tokenGate.claimRemoteRegistration() else { return }
            WKApplication.shared().registerForRemoteNotifications()
        }
    }

    func applicationDidBecomeActive() {
        // One-shot. The foreground loop already polls. `refresh()` asks the
        // same cadence, so becoming active does not start a second full pass.
        // Yield once so a notification tap queued in the same wake can record
        // the recipient and stop the roster before this refresh walks keys.
        Task { @MainActor in
            await Task.yield()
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
        // Before the hop, and before the resumed roster task can start the
        // next identity. The pass captured its order when it began; it will
        // not become recipient-first. Stop it, then fetch that one key.
        WatchPassInterrupt.shared.cancelRosterPass()
        // Persist before the hop. A suspension after this returns still has
        // the push, and the in-flight roster pass cannot forget it.
        let target = WatchPushPayload.target(in: userInfo)
        if let target {
            WatchPendingFocusStore.receive(
                eventId: target.eventId,
                recipient: target.recipient,
                at: Date(),
                keysLoaded: false
            )
        }
        Task { @MainActor in
            await WatchApprovalCenter.shared.openFromNotification(target: target)
            completionHandler(.newData)
        }
    }

    /// A tap, including the tap that launches the app cold. The payload's
    /// `dpyc` object names the request. A push without it still refreshes.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Same stop as the remote-notification path. A tap resumes the
        // process, and the suspended roster task runs as soon as it does.
        WatchPassInterrupt.shared.cancelRosterPass()
        // Parse here. `userInfo` is not Sendable, and this method is
        // nonisolated, so the main-actor hop only carries the parsed target.
        let target = WatchPushPayload.target(in: response.notification.request.content.userInfo)
        if let target {
            WatchPendingFocusStore.receive(
                eventId: target.eventId,
                recipient: target.recipient,
                at: Date(),
                keysLoaded: false
            )
        }
        let completion = SendableCompletion(run: completionHandler)
        Task { @MainActor in
            await WatchApprovalCenter.shared.openFromNotification(target: target)
            completion.run()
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

/// Carries the notification-center completion across the main-actor hop.
/// The center accepts the call from any thread, and it runs exactly once.
private struct SendableCompletion: @unchecked Sendable {
    let run: () -> Void
}

/// Lets launch ask APNs for a device token once. The callback and a second
/// `applicationDidFinishLaunching` both lose the race after the first claim.
private final class RemoteTokenRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var didRequestAuthorization = false
    private var didRegisterForRemoteNotifications = false

    func claimAuthorizationRequest() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if didRequestAuthorization { return false }
        didRequestAuthorization = true
        return true
    }

    func claimRemoteRegistration() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if didRegisterForRemoteNotifications { return false }
        didRegisterForRemoteNotifications = true
        return true
    }
}

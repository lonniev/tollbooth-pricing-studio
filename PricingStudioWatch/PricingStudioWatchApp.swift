import SwiftUI
import WatchKit

@main
struct PricingStudioWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            WatchApprovalQueueView(center: WatchApprovalCenter.shared)
        }
    }
}

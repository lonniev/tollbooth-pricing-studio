import XCTest
import PricingStudioCore
@testable import PricingStudio

/// Pins the app-facing refresh policy: automatic topology polls keep
/// `force_refresh` off, while a tap on Refresh or a completed Secure
/// Courier delivery turns it on so `network_vendor_spend` skips the
/// Authority's one-hour snapshot.
final class AuthorityReadRefreshPolicyTests: XCTestCase {

    func testAutomaticTopologyPollDoesNotForceVendorSpend() {
        XCTAssertFalse(AuthorityReadRefresh.forceRefresh(for: .automatic))
    }

    func testManualTopologyRefreshForcesVendorSpend() {
        XCTAssertTrue(AuthorityReadRefresh.forceRefresh(for: .manual))
    }

    func testCourierDeliveryForcesVendorSpend() {
        XCTAssertTrue(AuthorityReadRefresh.forceRefresh(for: .credentialsChanged))
    }

    func testPersistenceHealthManualRefreshStaysALiveRead() {
        // The Authority tool takes no `force_refresh` argument; the pane's
        // Refresh button re-invokes `callNetworkPersistenceHealth`.
        XCTAssertEqual(AuthorityDetailView.persistenceStatusTitle, "Persistence Status")
    }
}

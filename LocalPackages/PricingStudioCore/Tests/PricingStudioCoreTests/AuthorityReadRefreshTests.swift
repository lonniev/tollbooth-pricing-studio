import XCTest
@testable import PricingStudioCore

@MainActor
final class AuthorityReadRefreshTests: XCTestCase {

    func testAutomaticLoadsHonorTheHourlyCache() {
        XCTAssertFalse(AuthorityReadRefresh.forceRefresh(for: .automatic))
    }

    func testManualRefreshBypassesTheHourlyCache() {
        XCTAssertTrue(AuthorityReadRefresh.forceRefresh(for: .manual))
    }

    func testCredentialDeliveryBypassesTheHourlyCache() {
        XCTAssertTrue(AuthorityReadRefresh.forceRefresh(for: .credentialsChanged))
    }

    func testPendingForceIsConsumedOnceAfterCredentialsChange() {
        let invalidation = AuthorityReadInvalidation()
        XCTAssertFalse(invalidation.consumePendingForceVendorRefresh())

        invalidation.noteCredentialsChanged()
        XCTAssertEqual(invalidation.epoch, 1)
        XCTAssertTrue(invalidation.consumePendingForceVendorRefresh())
        XCTAssertFalse(invalidation.consumePendingForceVendorRefresh())
    }

    func testClearPendingForceLeavesLaterAutomaticLoadsCached() {
        let invalidation = AuthorityReadInvalidation()
        invalidation.noteCredentialsChanged()
        invalidation.clearPendingForceVendorRefresh()
        XCTAssertFalse(invalidation.consumePendingForceVendorRefresh())
        XCTAssertEqual(invalidation.epoch, 1)
    }
}

import XCTest
@testable import PricingStudioCore

/// The peer-wake push InboxSignal subscriptions copy onto CloudKit.
/// A visible alert here is the padlock that shows up on the Watch beside
/// Allow Access.
final class SilentPeerWakeTests: XCTestCase {

    func testWakeCarriesNoBannerSoundOrRecordFields() {
        XCTAssertNil(SilentPeerWake.alertBody)
        XCTAssertNil(SilentPeerWake.soundName)
        XCTAssertFalse(SilentPeerWake.mutableContent)
        XCTAssertTrue(SilentPeerWake.desiredKeys.isEmpty)
        XCTAssertTrue(SilentPeerWake.contentAvailable,
                      "the push is a background wake, not a notification")
    }
}

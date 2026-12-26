import XCTest
@testable import PricingStudioCore

final class ActiveGrantsPresentationTests: XCTestCase {

    /// 2026-03-14 11:11:00 UTC
    private let grantedAt2026 = 1_773_486_660
    /// 2026-01-15 09:00:00 UTC
    private let expiresAtPast2026 = 1_768_467_600
    /// 2027-03-14 11:11:00 UTC
    private let expiresAtFuture2027 = 1_805_022_660
    /// 2026-12-26 01:24:00 UTC
    private let now = Date(timeIntervalSince1970: 1_798_248_240)

    func testUnknownGrantedEpochsAreOmittedWithoutEpochDatesOrExpired() {
        for epoch: Int? in [nil, 0, -1] {
            let caption = ActiveGrantsPresentation.epochCaption(epoch, prefix: "Granted", now: now) ?? ""
            XCTAssertNil(
                ActiveGrantsPresentation.epochCaption(epoch, prefix: "Granted", now: now),
                "grantedAt \(String(describing: epoch)) should be treated as unknown"
            )
            XCTAssertFalse(caption.contains("Dec 31"), caption)
            XCTAssertFalse(caption.contains("1969"), caption)
            XCTAssertFalse(caption.contains("1970"), caption)
            XCTAssertFalse(caption.localizedCaseInsensitiveContains("expired"), caption)
        }
    }

    func testUnknownExpiresEpochsAreOmittedWithoutEpochDatesOrExpired() {
        for epoch: Int? in [nil, 0, -1] {
            let caption = ActiveGrantsPresentation.epochCaption(epoch, prefix: "Expires", now: now) ?? ""
            XCTAssertNil(ActiveGrantsPresentation.epochCaption(epoch, prefix: "Expires", now: now))
            XCTAssertFalse(caption.contains("Dec 31"), caption)
            XCTAssertFalse(caption.contains("1969"), caption)
            XCTAssertFalse(caption.contains("1970"), caption)
            XCTAssertFalse(caption.localizedCaseInsensitiveContains("expired"), caption)
        }
    }

    func testPastGrantedCaptionIncludesYearAndNeverSaysExpired() throws {
        let caption = try XCTUnwrap(
            ActiveGrantsPresentation.epochCaption(grantedAt2026, prefix: "Granted", now: now)
        )
        XCTAssertTrue(caption.hasPrefix("Granted "), caption)
        XCTAssertTrue(caption.contains("2026"), caption)
        XCTAssertFalse(caption.localizedCaseInsensitiveContains("expired"), caption)
        XCTAssertFalse(caption.contains("Dec 31"), caption)
        XCTAssertFalse(caption.contains("1969"), caption)
        XCTAssertFalse(caption.contains("1970"), caption)
    }

    func testFutureExpiresCaptionIncludesYearAndDoesNotSayExpired() throws {
        let caption = try XCTUnwrap(
            ActiveGrantsPresentation.epochCaption(expiresAtFuture2027, prefix: "Expires", now: now)
        )
        XCTAssertTrue(caption.hasPrefix("Expires "), caption)
        XCTAssertTrue(caption.contains("2027"), caption)
        XCTAssertFalse(caption.localizedCaseInsensitiveContains("expired"), caption)
    }

    func testPastExpiresCaptionIncludesYearAndIndicatesExpired() throws {
        let caption = try XCTUnwrap(
            ActiveGrantsPresentation.epochCaption(expiresAtPast2026, prefix: "Expires", now: now)
        )
        XCTAssertTrue(caption.hasPrefix("Expires "), caption)
        XCTAssertTrue(caption.contains("2026"), caption)
        XCTAssertTrue(caption.localizedCaseInsensitiveContains("expired"), caption)
    }

    func testDecodeTreatsNonPositiveGrantedAtAsUnknown() throws {
        let json = """
        {
          "success": true,
          "patron_npub": "npub1abc",
          "holder_grants": [
            {"holder_id": "h0", "granted_at": 0, "expires_at": 1805022660},
            {"holder_id": "hneg", "granted_at": -5, "expires_at": 1805022660},
            {"holder_id": "hmiss", "expires_at": 1805022660}
          ],
          "peer_grants": [
            {"peer_npub": "npub1peer", "expires_at": 0}
          ]
        }
        """
        let decoded = try XCTUnwrap(ActiveGrantsDecoder.decodeList(json))
        XCTAssertNil(decoded.holderGrants[0].grantedAt)
        XCTAssertNil(decoded.holderGrants[1].grantedAt)
        XCTAssertNil(decoded.holderGrants[2].grantedAt)
        XCTAssertEqual(decoded.holderGrants[0].expiresAt, expiresAtFuture2027)
        XCTAssertNil(decoded.peerGrants[0].expiresAt)
    }
}

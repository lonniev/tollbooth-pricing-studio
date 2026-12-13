import XCTest
@testable import PricingStudioCore

final class WatchAllowAccessFaceTests: XCTestCase {

    func testHTTP401BadSignatureStaysOffTheFace() {
        let raw = WatchifierClientError.http(
            status: 401,
            code: nil,
            message: "{\"error\":\"bad signature\"}"
        )
        let detail = raw.errorDescription ?? ""
        XCTAssertTrue(detail.contains("Watchifier HTTP 401"))
        XCTAssertTrue(detail.contains("bad signature"))

        let face = WatchAllowAccessFace.message(forTechnical: detail)
        XCTAssertFalse(face.contains("Watchifier"))
        XCTAssertFalse(face.contains("HTTP"))
        XCTAssertFalse(face.contains("401"))
        XCTAssertFalse(face.contains("bad signature"))
        XCTAssertFalse(face.contains("{"))
        XCTAssertTrue(WatchAllowAccessFace.suggestsKeyAttention(detail))
    }

    func testTechnicalDetailIsNotCopiedOntoTheFace() {
        let face = WatchAllowAccessFace.message(forTechnical: "bridge down")
        XCTAssertFalse(face.contains("bridge"))
        XCTAssertFalse(WatchAllowAccessFace.suggestsKeyAttention("bridge down"))

        let offline = WatchifierClientError.transport(
            "The Internet connection appears to be offline."
        )
        let mapped = WatchAllowAccessFace.message(forTechnical: offline.errorDescription ?? "")
        XCTAssertFalse(mapped.contains("offline"))
        XCTAssertFalse(mapped.contains("Internet"))
        XCTAssertEqual(mapped, "Couldn't reach Allow Access. Your Watch will try again.")
    }

    func testAnyAuthFailureAmongSeveralBecomesAKeyNote() {
        let face = WatchAllowAccessFace.message(forTechnical: [
            "The Internet connection appears to be offline.",
            "Watchifier HTTP 401: {\"error\":\"bad signature\"}",
        ])
        XCTAssertFalse(face.contains("Watchifier"))
        XCTAssertFalse(face.contains("bad signature"))
        XCTAssertTrue(face.contains("saved keys"))
    }

    func testReadinessFooterCountsIdentitiesAndFlagsKeys() {
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 1, keysNeedAttention: false),
            "Watching 1 identity · Connected"
        )
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 2, keysNeedAttention: false),
            "Watching 2 identities · Connected"
        )
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 2, keysNeedAttention: true),
            "Some saved keys need attention"
        )
        XCTAssertNil(WatchAllowAccessFace.readinessFooter(identityCount: 0, keysNeedAttention: false))
        XCTAssertEqual(WatchAllowAccessFace.allClearTitle, "All Clear")
        XCTAssertTrue(WatchAllowAccessFace.isDecision(WatchAllowAccessFace.approved))
        XCTAssertTrue(WatchAllowAccessFace.isDecision(WatchAllowAccessFace.rejected))
        XCTAssertFalse(WatchAllowAccessFace.isDecision("Watchifier HTTP 401: bad signature"))
    }
}

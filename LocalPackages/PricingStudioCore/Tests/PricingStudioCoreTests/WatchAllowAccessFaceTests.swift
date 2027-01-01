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
        XCTAssertEqual(mapped, "Couldn't reach Tollbooth DPYC. Your Watch will try again.")
        XCTAssertFalse(mapped.contains("Allow Access"))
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

    func testReadinessFooterStaysConnectedWhenAKeyWasSkipped() {
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 1, keysNeedAttention: false),
            "Watching 1 identity · Connected"
        )
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 2, keysNeedAttention: false),
            "Watching 2 identities · Connected"
        )
        // A mismatched key beside a working identity is a diagnostic, not a face warning.
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 2, keysNeedAttention: true),
            "Watching 2 identities · Connected"
        )
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 1, keysNeedAttention: true),
            "Watching 1 identity · Connected"
        )
        XCTAssertEqual(
            WatchAllowAccessFace.readinessFooter(identityCount: 0, keysNeedAttention: true),
            WatchAllowAccessFace.syncKeysOnPhone
        )
        XCTAssertEqual(
            WatchAllowAccessFace.syncKeysOnPhone,
            "Open Pricing Studio on iPhone to sync your keys."
        )
        XCTAssertNil(WatchAllowAccessFace.readinessFooter(identityCount: 0, keysNeedAttention: false))
        XCTAssertEqual(WatchAllowAccessFace.screenTitle, "Tollbooth DPYC...")
        XCTAssertEqual(WatchAllowAccessFace.grantScreenTitle, "Grant Proxy?")
        XCTAssertEqual(WatchAllowAccessFace.paymentScreenTitle, "Approve Payment?")
        XCTAssertEqual(WatchAllowAccessFace.decisionScreenTitle(isPayment: false), "Grant Proxy?")
        XCTAssertEqual(WatchAllowAccessFace.decisionScreenTitle(isPayment: true), "Approve Payment?")
        XCTAssertNotEqual(WatchAllowAccessFace.screenTitle, WatchAllowAccessFace.grantScreenTitle)
        XCTAssertNotEqual(WatchAllowAccessFace.screenTitle, WatchAllowAccessFace.paymentScreenTitle)
        XCTAssertFalse(WatchAllowAccessFace.screenTitle.contains("Allow Access"))
        XCTAssertFalse(WatchAllowAccessFace.screenTitle.contains("Grant Proxy"))
        XCTAssertEqual(WatchAllowAccessFace.allClearTitle, "All Clear")
        XCTAssertNotEqual(WatchAllowAccessFace.checkingForRequests, WatchAllowAccessFace.allClearTitle)
        XCTAssertNotEqual(WatchAllowAccessFace.openingRequest, WatchAllowAccessFace.allClearTitle)
        XCTAssertEqual(
            WatchAllowAccessFace.checkingTitle(openingPushedRequest: false),
            WatchAllowAccessFace.checkingForRequests
        )
        XCTAssertEqual(
            WatchAllowAccessFace.checkingTitle(openingPushedRequest: true),
            WatchAllowAccessFace.openingRequest
        )
        let opening = [WatchAllowAccessFace.checkingForRequests, WatchAllowAccessFace.openingRequest]
        let focusSentences = [
            WatchAllowAccessFace.couldNotLoadRequest,
            WatchAllowAccessFace.requestNoLongerPending,
        ]
        for screen in WatchFaceLayout.screens {
            for sentence in opening {
                XCTAssertTrue(
                    WatchFaceLayout.fits(sentence, on: screen, scale: WatchFaceLayout.minimumScale, lines: 1),
                    "\(sentence) should fit \(screen.name) on one line at scale \(WatchFaceLayout.minimumScale)"
                )
                XCTAssertTrue(
                    WatchFaceLayout.fits(sentence, on: screen, scale: 1, lines: 2),
                    "\(sentence) should fit \(screen.name) on two lines"
                )
            }
            for sentence in focusSentences {
                XCTAssertTrue(
                    WatchFaceLayout.fits(sentence, on: screen, scale: WatchFaceLayout.minimumScale, lines: 2),
                    "\(sentence) should fit \(screen.name) on two lines at scale \(WatchFaceLayout.minimumScale)"
                )
            }
        }
        XCTAssertEqual(WatchAllowAccessFace.couldNotLoadRequest, "Couldn't load the request")
        XCTAssertEqual(WatchAllowAccessFace.requestNoLongerPending, "That request is no longer pending")
        XCTAssertEqual(WatchAllowAccessFace.retry, "Retry")
        XCTAssertFalse(WatchAllowAccessFace.couldNotLoadRequest.contains("All Clear"))
        XCTAssertFalse(WatchAllowAccessFace.requestNoLongerPending.contains("All Clear"))
        XCTAssertTrue(WatchAllowAccessFace.isDecision(WatchAllowAccessFace.granted(for: "2 hours")))
        XCTAssertTrue(WatchAllowAccessFace.isDecision(WatchAllowAccessFace.declined))
        XCTAssertFalse(WatchAllowAccessFace.isDecision("Watchifier HTTP 401: bad signature"))
    }

    func testThreePartCluePinsOnEveryWatch() {
        // tollbooth-dpyc builds adjective-noun-NN from words of 4 or 5 letters.
        for clue in ["bold-hawk-42", "quick-arrow-99"] {
            XCTAssertTrue(WatchFaceLayout.clueFitsPinned(clue), clue)
            XCTAssertTrue(WatchAllowAccessFace.clueAccessibilityLabel(clue).contains(clue))
        }
    }

    func testClueThatCouldBeCutOffIsNotPinned() {
        XCTAssertFalse(WatchFaceLayout.clueFitsPinned(""))
        XCTAssertFalse(WatchFaceLayout.clueFitsPinned("bold-hawk-42-and-a-tail-the-face-would-hide"))
        XCTAssertFalse(WatchFaceLayout.clueFitsPinned("bold-hawk\n-42"))
        XCTAssertFalse(WatchFaceLayout.clueFitsPinned("b\u{043E}ld-hawk-42"))
    }

    func testFailureSentencesUseTollboothDPYC() {
        let unread = WatchAllowAccessFace.message(forTechnical: "The payload could not be read")
        XCTAssertEqual(unread, "The reply from Tollbooth DPYC couldn't be read.")
        XCTAssertFalse(unread.contains("Allow Access"))
        XCTAssertFalse(unread.contains("Grant Proxy"))

        let down = WatchAllowAccessFace.message(forTechnical: "Watchifier HTTP 500")
        XCTAssertEqual(down, "Tollbooth DPYC is unavailable right now. Your Watch will try again.")
        XCTAssertFalse(down.contains("Allow Access"))
        XCTAssertFalse(down.contains("Grant Proxy"))
    }
}

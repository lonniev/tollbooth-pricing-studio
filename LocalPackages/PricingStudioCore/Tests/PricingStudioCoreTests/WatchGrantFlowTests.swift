import XCTest
@testable import PricingStudioCore

/// Grant Proxy on the Watch: duration words, one request versus a queue,
/// and the confirmation that a refresh must not wipe.
final class WatchGrantFlowTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDurationCodesBecomePlainLabels() {
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "15m"), "15 min")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "1h"), "1 hour")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "2h"), "2 hours")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: " 2H "), "2 hours")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "1d"), "1 day")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "30d"), "30 days")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "90d"), "90 days")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "1w"), "1 week")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "2w"), "2 weeks")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "3 days"), "3 days")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "unlimited"), "Unlimited")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: ""), "2 hours")
        XCTAssertEqual(ProofApprovalService.durationLabel(for: "nope"), "nope")

        XCTAssertEqual(WatchAllowAccessFace.grantButtonTitle(forDurationCode: "2h"), "Approve 2h")
        XCTAssertEqual(
            WatchAllowAccessFace.granted(for: ProofApprovalService.durationLabel(for: "30d")),
            "Granted for 30 days."
        )
        XCTAssertEqual(WatchAllowAccessFace.declined, "Declined.")
        XCTAssertTrue(WatchAllowAccessFace.isDecision(WatchAllowAccessFace.granted(for: "2 hours")))
        XCTAssertTrue(WatchAllowAccessFace.isDecision(WatchAllowAccessFace.declined))
        XCTAssertFalse(WatchAllowAccessFace.isDecision("This proxy offer has expired."))
        XCTAssertFalse(WatchAllowAccessFace.isDecision("Granted for ."))
    }

    func testApproveButtonNamesEachSelectedDurationCode() {
        let expected = [
            "2h": "Approve 2h",
            "1d": "Approve 1d",
            "1w": "Approve 1w",
            "7d": "Approve 7d",
            "30d": "Approve 30d",
            "90d": "Approve 90d",
        ]
        for (code, title) in expected {
            XCTAssertEqual(WatchAllowAccessFace.grantButtonTitle(forDurationCode: code), title)
        }
        // The button follows the code the way the chips and the reply do.
        XCTAssertEqual(WatchAllowAccessFace.grantButtonTitle(forDurationCode: " 7D "), "Approve 7d")
        XCTAssertEqual(WatchAllowAccessFace.grantButtonTitle(forDurationCode: ""), "Approve 2h")
        XCTAssertEqual(WatchAllowAccessFace.grantButtonTitle(forDurationCode: "unlimited"), "Approve unlimited")
    }

    func testApproveButtonTitleFitsTheSmallestWatch() {
        let titles = ["2h", "1d", "1w", "7d", "30d", "90d", "unlimited"].map {
            WatchAllowAccessFace.grantButtonTitle(forDurationCode: $0)
        }
        for title in titles {
            for screen in WatchFaceLayout.screens {
                XCTAssertTrue(
                    WatchFaceLayout.fits(title, on: screen, scale: WatchFaceLayout.minimumScale, lines: 1),
                    "\(title) should fit \(screen.name) on one line"
                )
            }
        }
    }

    func testOnePendingRequestIsTheDecisionAndTwoOrMoreAreTheQueue() {
        XCTAssertEqual(screen(itemCount: 1), .decision)
        XCTAssertEqual(screen(itemCount: 2), .queue)
        XCTAssertEqual(screen(itemCount: 3), .queue)
        // A confirmation from another tap does not hide the request that is still waiting.
        XCTAssertEqual(screen(itemCount: 1, outcomeNote: WatchAllowAccessFace.declined), .decision)
        XCTAssertEqual(screen(itemCount: 2, outcomeNote: WatchAllowAccessFace.granted(for: "2 hours")), .queue)
        XCTAssertEqual(screen(pairingNeeded: true, itemCount: 1), .pairing)
        XCTAssertEqual(screen(hasLoadedIdentities: false, itemCount: 0), .loading)
        XCTAssertEqual(screen(itemCount: 0, faceNotice: "Open Pricing Studio on iPhone to sync your keys."), .notice)
        XCTAssertEqual(screen(itemCount: 0), .allClear)
        // Registration can finish before the first pending pass. That is not All Clear.
        XCTAssertEqual(
            screen(hasLoadedIdentities: true, hasCompletedRefresh: false, itemCount: 0),
            .loading
        )
        XCTAssertNotEqual(
            screen(hasLoadedIdentities: true, hasCompletedRefresh: false, itemCount: 0),
            .allClear
        )
    }

    func testARefreshDuringTheHoldKeepsTheConfirmationOffAllClear() {
        XCTAssertGreaterThanOrEqual(WatchOutcomeHold.visibleFor, 2)
        XCTAssertLessThanOrEqual(WatchOutcomeHold.visibleFor, 3)

        let text = WatchAllowAccessFace.granted(for: "2 hours")
        let hold = WatchOutcomeHold(text: text, now: now)
        XCTAssertEqual(hold.until, now.addingTimeInterval(WatchOutcomeHold.visibleFor))

        let during = WatchOutcomeHold.retainedNote(hold, now: now.addingTimeInterval(2))
        XCTAssertEqual(during, "Granted for 2 hours.")
        XCTAssertEqual(screen(itemCount: 0, outcomeNote: during), .confirmation)

        let declined = WatchOutcomeHold(text: WatchAllowAccessFace.declined, now: now)
        XCTAssertEqual(
            screen(itemCount: 0, outcomeNote: WatchOutcomeHold.retainedNote(declined, now: now.addingTimeInterval(1))),
            .confirmation
        )

        let elapsed = now.addingTimeInterval(WatchOutcomeHold.visibleFor)
        XCTAssertNil(WatchOutcomeHold.retainedNote(hold, now: elapsed))
        XCTAssertNil(WatchOutcomeHold.retainedNote(nil, now: elapsed))
        XCTAssertEqual(screen(itemCount: 0, outcomeNote: nil), .allClear)
        // A non-decision sentence does not take the confirmation screen.
        XCTAssertEqual(screen(itemCount: 0, outcomeNote: "This proxy offer has expired."), .allClear)
    }

    private func screen(
        pairingNeeded: Bool = false,
        hasLoadedIdentities: Bool = true,
        hasCompletedRefresh: Bool? = nil,
        itemCount: Int,
        outcomeNote: String? = nil,
        faceNotice: String? = nil
    ) -> WatchRootScreen {
        WatchRootRouting.screen(
            pairingNeeded: pairingNeeded,
            hasLoadedIdentities: hasLoadedIdentities,
            hasCompletedRefresh: hasCompletedRefresh ?? hasLoadedIdentities,
            itemCount: itemCount,
            outcomeNote: outcomeNote,
            faceNotice: faceNotice
        )
    }
}

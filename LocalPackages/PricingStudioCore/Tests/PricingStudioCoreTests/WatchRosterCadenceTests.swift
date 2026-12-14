import XCTest
@testable import PricingStudioCore

/// The open-face roster: one full pass per foreground interval, a partial
/// resumes instead of starting over, and a tap does not walk the roster.
final class WatchRosterCadenceTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testPushTapFetchesTheRecipientInsteadOfWalkingTheRoster() {
        XCTAssertEqual(WatchApprovalTiming.onPushTap(hasRecipient: true), .focusedFetch)
        XCTAssertEqual(WatchApprovalTiming.onPushTap(hasRecipient: false), .roster)
        XCTAssertTrue(WatchApprovalTiming.stopRosterWhenEventFound)
    }

    func testASecondFullPassInsideTheForegroundIntervalWaits() {
        let cadence = idleCadence(finishedAt: start)
        let soon = cadence.action(now: start.addingTimeInterval(5))
        XCTAssertEqual(soon, .wait(WatchRosterCadence.fullPassInterval - 5))
        XCTAssertNotEqual(soon, .startFullPass)

        // The loop tick and becoming active ask the same question.
        XCTAssertEqual(cadence.action(now: start.addingTimeInterval(5)), soon)
        XCTAssertEqual(
            cadence.action(now: start.addingTimeInterval(WatchRosterCadence.fullPassInterval)),
            .startFullPass
        )
        XCTAssertEqual(WatchRosterCadence.fullPassInterval, CourierBridgeDoctrine.foregroundPendingSpacing)
        XCTAssertEqual(WatchRosterCadence.burstFloor, CourierBridgeDoctrine.minimumPendingSpacing)
    }

    func testInFlightAndApprovalTriggersCoalesce() {
        var cadence = idleCadence(finishedAt: start.addingTimeInterval(-60))
        cadence.inFlight = true
        XCTAssertEqual(cadence.action(now: start), .shareInFlight)
        cadence.inFlight = false
        cadence.approvalOnScreen = true
        XCTAssertEqual(cadence.action(now: start), .pausedForApproval)
    }

    func testDecisionCooldownHoldsTheRoster() {
        var cadence = idleCadence(finishedAt: start.addingTimeInterval(-60))
        cadence.decidedAt = start
        let during = start.addingTimeInterval(19)
        XCTAssertEqual(
            cadence.action(now: during),
            .wait(WatchRosterCadence.decisionCooldown - 19)
        )
        XCTAssertEqual(
            cadence.action(now: start.addingTimeInterval(WatchRosterCadence.decisionCooldown)),
            .startFullPass
        )
        XCTAssertEqual(WatchRosterCadence.decisionCooldown, CourierBridgeDoctrine.foregroundPendingSpacing)
    }

    func testAPartialPassResumesAndDoesNotStartOver() {
        let order = ["k1", "k2", "k3", "k4", "k5"]
        var coverage = WatchRosterCoverage(order: order)
        coverage.noteCovered("k1")
        coverage.noteCovered("k2")
        coverage.noteCovered("k3")
        XCTAssertEqual(coverage.remaining, ["k4", "k5"])
        XCTAssertFalse(coverage.isComplete)

        let cadence = WatchRosterCadence(
            lastFullPassFinishedAt: start.addingTimeInterval(-5),
            lastWireFinishedAt: start,
            coverageComplete: false
        )
        XCTAssertEqual(cadence.action(now: start.addingTimeInterval(1)), .wait(WatchRosterCadence.burstFloor - 1))
        XCTAssertEqual(cadence.action(now: start.addingTimeInterval(6)), .resumeRemaining)

        coverage.noteCovered("k4")
        coverage.noteCovered("k5")
        XCTAssertTrue(coverage.isComplete)
        XCTAssertEqual(
            WatchApprovalTiming.resumeOrder(roster: order, covered: ["k1", "k2", "k3"]),
            ["k4", "k5"],
            "the interrupted key is next; fetched keys are not repeated"
        )
    }

    func testRebaseKeepsCoveredKeysWhenTheRosterIsUnchanged() {
        var coverage = WatchRosterCoverage(order: ["a", "b", "c"])
        coverage.noteCovered("a")
        coverage.rebase(order: ["a", "b", "c", "d"])
        XCTAssertEqual(coverage.remaining, ["b", "c", "d"])
        coverage.reset(order: ["a", "b"])
        XCTAssertEqual(coverage.remaining, ["a", "b"])
        XCTAssertTrue(WatchRosterCoverage().isComplete)
    }

    private func idleCadence(finishedAt: Date) -> WatchRosterCadence {
        WatchRosterCadence(
            lastFullPassFinishedAt: finishedAt,
            lastWireFinishedAt: finishedAt,
            coverageComplete: true
        )
    }
}

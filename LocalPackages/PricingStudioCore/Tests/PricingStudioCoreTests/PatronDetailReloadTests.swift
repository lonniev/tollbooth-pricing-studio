import XCTest
@testable import PricingStudioCore

final class PatronDetailReloadTests: XCTestCase {

    private let patronA = "npub1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let patronB = "npub1bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    func testViewIdentityFollowsTheSelectedPatronNpub() {
        XCTAssertEqual(PatronDetailReload.viewIdentity(patronNpub: patronA), patronA)
        XCTAssertNotEqual(
            PatronDetailReload.viewIdentity(patronNpub: patronA),
            PatronDetailReload.viewIdentity(patronNpub: patronB)
        )
    }

    func testSelectionChangedWhenSwitchingPatronsOrClearingSelection() {
        XCTAssertTrue(PatronDetailReload.selectionChanged(from: patronA, to: patronB))
        XCTAssertTrue(PatronDetailReload.selectionChanged(from: patronA, to: nil))
        XCTAssertTrue(PatronDetailReload.selectionChanged(from: nil, to: patronA))
        XCTAssertFalse(PatronDetailReload.selectionChanged(from: patronA, to: patronA))
        XCTAssertFalse(PatronDetailReload.selectionChanged(from: nil, to: nil))
    }

    func testInvoiceHistoryIsHiddenUntilItBelongsToTheViewedPatron() {
        XCTAssertFalse(PatronDetailReload.canShowInvoiceHistory(loadedFor: nil, viewing: patronA))
        XCTAssertFalse(PatronDetailReload.canShowInvoiceHistory(loadedFor: patronA, viewing: patronB))
        XCTAssertTrue(PatronDetailReload.canShowInvoiceHistory(loadedFor: patronA, viewing: patronA))
    }

    func testNWCEntriesAreHiddenUntilTheyBelongToTheViewedPatron() {
        XCTAssertFalse(PatronDetailReload.canShowNWCEntries(loadedFor: nil, viewing: patronB))
        XCTAssertFalse(PatronDetailReload.canShowNWCEntries(loadedFor: patronA, viewing: patronB))
        XCTAssertTrue(PatronDetailReload.canShowNWCEntries(loadedFor: patronB, viewing: patronB))
    }

    func testSwitchingAwayAndBackRequiresAFreshLoadEachTime() {
        XCTAssertTrue(PatronDetailReload.selectionChanged(from: patronA, to: patronB))
        XCTAssertTrue(PatronDetailReload.selectionChanged(from: patronB, to: patronA))
        XCTAssertFalse(
            PatronDetailReload.canShowInvoiceHistory(loadedFor: patronB, viewing: patronA)
        )
        XCTAssertFalse(
            PatronDetailReload.canShowNWCEntries(loadedFor: patronB, viewing: patronA)
        )
    }

    func testLoadGateDropsAStalePatronLoadAfterTheSelectionMoves() {
        var gate = PatronAccountLoadGate()
        let tokenA = gate.activate(npub: patronA)
        XCTAssertTrue(gate.accepts(npub: patronA, generation: tokenA))

        let tokenB = gate.activate(npub: patronB)
        XCTAssertNotEqual(tokenA, tokenB)
        XCTAssertFalse(gate.accepts(npub: patronA, generation: tokenA))
        XCTAssertTrue(gate.accepts(npub: patronB, generation: tokenB))
    }

    func testLoadGateKeepsTheSameGenerationOnRefreshOfTheSamePatron() {
        var gate = PatronAccountLoadGate()
        let first = gate.activate(npub: patronA)
        let refresh = gate.activate(npub: patronA)
        XCTAssertEqual(first, refresh)
        XCTAssertTrue(gate.accepts(npub: patronA, generation: first))
    }

    func testClaimDisplayAllowsTheSelectedPatronAndRefusesAStaleOne() {
        var gate = PatronAccountLoadGate()
        _ = gate.activate(npub: patronA)
        XCTAssertEqual(gate.npub, patronA)

        _ = gate.activate(npub: patronB)
        XCTAssertEqual(gate.npub, patronB)
        XCTAssertFalse(gate.npub == patronA)
        XCTAssertTrue(gate.npub == patronB)
    }

    func testLoadGateClearsAndInvalidatesInFlightWork() {
        var gate = PatronAccountLoadGate()
        let tokenA = gate.activate(npub: patronA)
        let cleared = gate.activate(npub: nil)
        XCTAssertNotEqual(tokenA, cleared)
        XCTAssertNil(gate.npub)
        XCTAssertFalse(gate.accepts(npub: patronA, generation: tokenA))

        let tokenAAgain = gate.activate(npub: patronA)
        XCTAssertNotEqual(tokenA, tokenAAgain)
        XCTAssertTrue(gate.accepts(npub: patronA, generation: tokenAAgain))
        XCTAssertFalse(gate.accepts(npub: patronA, generation: tokenA))
    }
}

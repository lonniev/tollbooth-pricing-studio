import XCTest
@testable import PricingStudioCore

final class CourierTwinLedgerTests: XCTestCase {

    func testEachRequestCountsOnceWhicheverCopyComesFirst() {
        var ledger = CourierTwinLedger()
        XCTAssertTrue(ledger.counts(nonce: "neat-zero-14"))
        XCTAssertFalse(ledger.counts(nonce: "neat-zero-14"))
        XCTAssertTrue(ledger.counts(nonce: "bold-hawk-42"))
    }

    func testOrdinaryMessagesAlwaysCount() {
        var ledger = CourierTwinLedger()
        XCTAssertTrue(ledger.counts(nonce: nil))
        XCTAssertTrue(ledger.counts(nonce: nil))
    }

    func testABatchCountsTheFormNotItsTextCopy() {
        var ledger = CourierTwinLedger()
        let ids = ledger.countedIds([
            (id: "text", formNonce: nil, textNonce: "n1"),
            (id: "form", formNonce: "n1", textNonce: nil),
            (id: "chat", formNonce: nil, textNonce: nil),
        ])
        XCTAssertEqual(ids, ["form", "chat"])
        XCTAssertTrue(ledger.countedIds([(id: "late-text", formNonce: nil, textNonce: "n1")]).isEmpty)
    }

    /// The old batch rule, pinned before the drain stopped announcing text
    /// copies: a text copy with no form in the batch counted, and that
    /// consumed the nonce so the form could not.
    func testHistoricalPolicyAnnouncesALoneTextCopyAndConsumesTheNonce() {
        var ledger = CourierTwinLedger()
        let ids = ledger.countedIds([
            (id: "text", formNonce: nil, textNonce: "n1"),
        ], textCopies: .countWhenFormHasNot)
        XCTAssertEqual(ids, ["text"])
        XCTAssertTrue(
            ledger.countedIds([
                (id: "form", formNonce: "n1", textNonce: nil),
            ], textCopies: .countWhenFormHasNot).isEmpty,
            "once the text copy counted, the form was no longer a new request"
        )
    }

    /// Drain, catch-up, and the poll fallback. A lone text copy is not a
    /// banner and does not consume the nonce, so the form still counts.
    func testSuppressPolicySkipsALoneTextCopyWithoutConsumingTheNonce() {
        var ledger = CourierTwinLedger()
        XCTAssertTrue(ledger.countedIds([
            (id: "text", formNonce: nil, textNonce: "n1"),
        ]).isEmpty)
        XCTAssertEqual(ledger.countedIds([
            (id: "form", formNonce: "n1", textNonce: nil),
            (id: "chat", formNonce: nil, textNonce: nil),
        ]), ["form", "chat"])
    }

    func testSuppressPolicyStillCountsTheFormWhenBothCopiesArriveTogether() {
        var ledger = CourierTwinLedger()
        let ids = ledger.countedIds([
            (id: "text", formNonce: nil, textNonce: "n1"),
            (id: "form", formNonce: "n1", textNonce: nil),
        ], textCopies: .suppress)
        XCTAssertEqual(ids, ["form"])
    }

    func testPersistedFormSilencesTheTextCopyInALaterProcess() {
        let defaults = makeDefaults()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var first = CourierTwinLedger(defaults: defaults, now: t0)
        XCTAssertEqual(first.countedIds([
            (id: "form", formNonce: "n1", textNonce: nil),
        ], now: t0), ["form"])

        // A background drain is a new process with an empty in-memory set.
        // Even the old "text copy may count" rule must stay silent, because
        // the form's nonce was written down.
        var second = CourierTwinLedger(defaults: defaults, now: t0.addingTimeInterval(30))
        XCTAssertTrue(second.countedIds([
            (id: "text", formNonce: nil, textNonce: "n1"),
        ], now: t0.addingTimeInterval(30), textCopies: .countWhenFormHasNot).isEmpty)
        XCTAssertFalse(second.counts(nonce: "n1", now: t0.addingTimeInterval(30)))
    }

    func testSuppressedTextCopyIsNotPersistedSoTheFormStillCounts() {
        let defaults = makeDefaults()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var first = CourierTwinLedger(defaults: defaults, now: t0)
        XCTAssertTrue(first.countedIds([
            (id: "text", formNonce: nil, textNonce: "n1"),
        ], now: t0).isEmpty)

        var second = CourierTwinLedger(defaults: defaults, now: t0.addingTimeInterval(20))
        XCTAssertEqual(second.countedIds([
            (id: "form", formNonce: "n1", textNonce: nil),
        ], now: t0.addingTimeInterval(20)), ["form"])
    }

    func testPersistedNonceExpiresAtTheTTLBoundary() {
        let defaults = makeDefaults()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let ttl: TimeInterval = 100
        var first = CourierTwinLedger(defaults: defaults, ttl: ttl, now: t0)
        XCTAssertTrue(first.counts(nonce: "n1", now: t0))

        var within = CourierTwinLedger(defaults: defaults, ttl: ttl, now: t0.addingTimeInterval(ttl - 1))
        XCTAssertFalse(within.counts(nonce: "n1", now: t0.addingTimeInterval(ttl - 1)))

        // One second past the TTL, not the exact instant: the nonce is stored
        // as JSON and a Double round-trip must not decide the boundary.
        var expired = CourierTwinLedger(defaults: defaults, ttl: ttl, now: t0.addingTimeInterval(ttl + 1))
        XCTAssertTrue(expired.counts(nonce: "n1", now: t0.addingTimeInterval(ttl + 1)))
    }

    func testPersistedLedgerEvictsTheOldestNonce() {
        let defaults = makeDefaults()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var ledger = CourierTwinLedger(defaults: defaults, maxEntries: 2, now: t0)
        XCTAssertTrue(ledger.counts(nonce: "a", now: t0))
        XCTAssertTrue(ledger.counts(nonce: "b", now: t0.addingTimeInterval(1)))
        XCTAssertTrue(ledger.counts(nonce: "c", now: t0.addingTimeInterval(2)))

        let reloaded = CourierTwinLedger(defaults: defaults, maxEntries: 2, now: t0.addingTimeInterval(3))
        XCTAssertEqual(reloaded.countedNonces(now: t0.addingTimeInterval(3)), ["b", "c"],
                       "the oldest nonce is the one past the cap")
    }

    func testContainsDoesNotConsumeTheNonce() {
        var ledger = CourierTwinLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(ledger.contains(nonce: "n1", now: now))
        XCTAssertTrue(ledger.counts(nonce: "n1", now: now))
        XCTAssertTrue(ledger.contains(nonce: "n1", now: now))
        XCTAssertFalse(ledger.contains(nonce: nil, now: now))
    }

    private func makeDefaults() -> UserDefaults {
        let name = "test.courierTwin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

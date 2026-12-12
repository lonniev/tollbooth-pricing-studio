import XCTest
@testable import PricingStudioCore

/// The approval-nonce store DMPollingService posts through. A background
/// drain is a new process; without this, both encodings of one challenge
/// each raised an Allow Access banner.
final class ExpiringTokenLedgerTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testApprovalTokensPersistAcrossReinit() {
        let defaults = makeDefaults()
        var first = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: t0)
        XCTAssertTrue(first.insert("bold-hawk-42", now: t0))
        XCTAssertFalse(first.insert("bold-hawk-42", now: t0.addingTimeInterval(1)))

        var second = ExpiringTokenLedger.approvalTokens(
            defaults: defaults,
            now: t0.addingTimeInterval(60)
        )
        XCTAssertFalse(second.insert("bold-hawk-42", now: t0.addingTimeInterval(60)),
                       "a relaunched drain must not raise a second banner for the same nonce")
        XCTAssertTrue(second.insert("faint-dusk-55", now: t0.addingTimeInterval(60)),
                      "a different challenge is still announced")
    }

    func testApprovalTokensExpireOnTheTwoHourBoundary() {
        let defaults = makeDefaults()
        var first = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: t0)
        XCTAssertTrue(first.insert("nonce-a", now: t0))

        let almost = t0.addingTimeInterval(ExpiringTokenLedger.approvalTokenTTL - 1)
        var within = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: almost)
        XCTAssertFalse(within.insert("nonce-a", now: almost))

        // A second past the two-hour window. The exact instant is covered on
        // the in-memory ledger; this path round-trips through JSON.
        let expired = t0.addingTimeInterval(ExpiringTokenLedger.approvalTokenTTL + 1)
        var later = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: expired)
        XCTAssertTrue(later.insert("nonce-a", now: expired))
    }

    func testTokenIsGoneOnceTheTTLIsReached() {
        var ledger = ExpiringTokenLedger(ttl: 100)
        XCTAssertTrue(ledger.insert("n", now: t0))
        XCTAssertEqual(ledger.tokens(now: t0.addingTimeInterval(100 - 1)), ["n"])
        XCTAssertTrue(ledger.tokens(now: t0.addingTimeInterval(100)).isEmpty,
                      "the window is half-open: at the TTL the nonce is gone")
    }

    func testRepeatInsertDoesNotExtendTheTTL() {
        let defaults = makeDefaults()
        let ttl = ExpiringTokenLedger.approvalTokenTTL
        var ledger = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: t0)
        XCTAssertTrue(ledger.insert("nonce-a", now: t0))
        XCTAssertFalse(ledger.insert("nonce-a", now: t0.addingTimeInterval(ttl - 10)))

        let pastOriginal = t0.addingTimeInterval(ttl + 1)
        var reloaded = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: pastOriginal)
        XCTAssertTrue(reloaded.insert("nonce-a", now: pastOriginal),
                      "the first sight owns the window; a repeat must not push expiry out")
    }

    func testApprovalTokenStoreEvictsTheOldest() {
        let defaults = makeDefaults()
        var ledger = ExpiringTokenLedger.approvalTokens(defaults: defaults, now: t0)
        let cap = ExpiringTokenLedger.defaultMaxEntries
        for index in 0..<cap {
            XCTAssertTrue(ledger.insert("t\(index)", now: t0.addingTimeInterval(TimeInterval(index))))
        }
        let overflowAt = t0.addingTimeInterval(TimeInterval(cap))
        XCTAssertTrue(ledger.insert("overflow", now: overflowAt))

        let reloaded = ExpiringTokenLedger.approvalTokens(
            defaults: defaults,
            now: overflowAt.addingTimeInterval(1)
        )
        let stored = reloaded.tokens(now: overflowAt.addingTimeInterval(1))
        XCTAssertFalse(stored.contains("t0"), "the oldest approval nonce is the one past the cap")
        XCTAssertTrue(stored.contains("t1"))
        XCTAssertTrue(stored.contains("overflow"))
        XCTAssertEqual(stored.count, cap)
    }

    func testInMemoryLedgerDoesNotTouchDefaults() {
        let defaults = makeDefaults()
        defaults.set(Data("sentinel".utf8), forKey: ExpiringTokenLedger.approvalTokenKey)
        var ledger = ExpiringTokenLedger(ttl: 60)
        XCTAssertTrue(ledger.insert("nonce-a", now: t0))
        XCTAssertEqual(defaults.data(forKey: ExpiringTokenLedger.approvalTokenKey),
                       Data("sentinel".utf8))
    }

    private func makeDefaults() -> UserDefaults {
        let name = "test.approvalTokens.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

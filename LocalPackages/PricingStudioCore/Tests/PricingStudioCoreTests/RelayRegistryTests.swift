import XCTest
@testable import PricingStudioCore

final class RelayRegistryTests: XCTestCase {

    private let newPrimary = "wss://relay.tollbooth-dpyc.org"
    private let previousPrimary = "wss://relay.primal.net"
    private let custom = "wss://relay.example.custom"

    /// Warm cache from before relays.json v1.5.0: primal first, no federation relay.
    private var warmCacheBeforePromotion: [String] {
        [
            previousPrimary,
            "wss://offchain.pub",
            "wss://relay.damus.io",
        ]
    }

    /// relays.json v1.5.0 shape: federation relay promoted to primary.
    private var promotedRegistryJSON: Data {
        Data("""
        {
          "version": "1.5.0",
          "relays": [
            { "url": "wss://relay.tollbooth-dpyc.org", "primary": true },
            { "url": "wss://relay.primal.net" },
            { "url": "wss://offchain.pub" },
            { "url": "wss://relay.damus.io" }
          ]
        }
        """.utf8)
    }

    // MARK: - TTL

    func testCacheTTLIsOneHour() {
        XCTAssertEqual(RelayRegistry.cacheTTL, 3600)
        XCTAssertEqual(RelayRegistry.cacheTTL, TimeInterval(60 * 60))
    }

    func testCacheIsFreshInsideOneHourAndStaleAtOneHour() {
        let fetchedAt = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(
            RelayRegistry.isStale(
                fetchedAt: fetchedAt,
                now: fetchedAt.addingTimeInterval(3599)
            )
        )
        XCTAssertTrue(
            RelayRegistry.isStale(
                fetchedAt: fetchedAt,
                now: fetchedAt.addingTimeInterval(3600)
            )
        )
        XCTAssertTrue(RelayRegistry.isStale(fetchedAt: nil, now: fetchedAt))
    }

    func testWarmCacheMissingNewPrimaryNeedsRefreshEvenInsideTTL() {
        let fetchedAt = Date()
        XCTAssertTrue(
            RelayRegistry.cacheNeedsRefresh(
                relays: warmCacheBeforePromotion,
                fetchedAt: fetchedAt,
                now: fetchedAt.addingTimeInterval(60)
            ),
            "A warm cache that predates the promoted primary must refresh immediately"
        )
        XCTAssertFalse(
            RelayRegistry.cacheNeedsRefresh(
                relays: [newPrimary, previousPrimary],
                fetchedAt: fetchedAt,
                now: fetchedAt.addingTimeInterval(60)
            )
        )
    }

    // MARK: - Refresh picks up a newly promoted primary

    func testParsePutsPromotedPrimaryFirst() throws {
        let ordered = try RelayRegistry.orderedRelays(from: promotedRegistryJSON)
        XCTAssertEqual(ordered.first, newPrimary)
        XCTAssertEqual(
            ordered,
            [newPrimary, previousPrimary, "wss://offchain.pub", "wss://relay.damus.io"]
        )
    }

    func testRefreshReplacesWarmCacheWithPromotedPrimaryAndKeepsCustomRelays() throws {
        let fetched = try RelayRegistry.orderedRelays(from: promotedRegistryJSON)
        let merged = RelayRegistry.merge(
            fetched: fetched,
            custom: [custom, previousPrimary]
        )
        XCTAssertEqual(merged.first, newPrimary)
        XCTAssertTrue(merged.contains(previousPrimary))
        XCTAssertEqual(merged.last, custom)
        XCTAssertEqual(
            merged,
            [newPrimary, previousPrimary, "wss://offchain.pub", "wss://relay.damus.io", custom]
        )
    }

    func testMergeDoesNotDropCustomRelayAlreadyListedByRegistry() {
        let merged = RelayRegistry.merge(
            fetched: [newPrimary, previousPrimary],
            custom: [previousPrimary, custom]
        )
        XCTAssertEqual(merged, [newPrimary, previousPrimary, custom])
    }

    // MARK: - Secure Courier rendezvous

    func testCourierIncludesRendezvousMissingFromWarmCache() {
        let drain = RelayRegistry.includingRendezvous(
            warmCacheBeforePromotion,
            rendezvous: newPrimary
        )
        XCTAssertEqual(drain.first, newPrimary)
        XCTAssertEqual(
            drain,
            [newPrimary] + warmCacheBeforePromotion
        )
        XCTAssertTrue(
            RelayRegistry.needsRegistryRefresh(
                cached: warmCacheBeforePromotion,
                rendezvous: newPrimary
            )
        )
    }

    func testCourierLeavesKnownRendezvousInPlaceWithoutForcingRefresh() {
        let cached = [newPrimary, previousPrimary]
        XCTAssertEqual(
            RelayRegistry.includingRendezvous(cached, rendezvous: newPrimary),
            cached
        )
        XCTAssertFalse(
            RelayRegistry.needsRegistryRefresh(cached: cached, rendezvous: newPrimary)
        )
    }

    func testCourierHonorsOperatorRelayThatRegistryDoesNotList() {
        let unknown = "wss://courier.operator.example"
        let drain = RelayRegistry.includingRendezvous(
            [newPrimary, previousPrimary],
            rendezvous: unknown
        )
        XCTAssertEqual(drain.first, unknown)
        XCTAssertTrue(
            RelayRegistry.needsRegistryRefresh(
                cached: [newPrimary, previousPrimary],
                rendezvous: unknown
            )
        )
    }

    func testAdvertisedRendezvousReadsFormAndTextTwin() throws {
        let form = try CourierFixtures.text("credential_form")
        XCTAssertEqual(
            RelayRegistry.advertisedRendezvous(
                content: "ignored",
                tags: [["form", form]]
            ),
            "wss://relay.example"
        )
        let twin = """
        nonce = @@@bold-hawk-42@@@
        rendezvous_relay = @@@wss://relay.tollbooth-dpyc.org@@@
        """
        XCTAssertEqual(
            RelayRegistry.advertisedRendezvous(content: twin, tags: []),
            newPrimary
        )
        XCTAssertNil(RelayRegistry.advertisedRendezvous(content: "hello", tags: []))
    }

    func testConsentDrainAlwaysIncludesNewPrimaryAndLegacyFallback() {
        XCTAssertEqual(
            RelayRegistry.consentDrainRelays(cached: warmCacheBeforePromotion),
            warmCacheBeforePromotion + [newPrimary]
        )
        XCTAssertEqual(
            RelayRegistry.consentDrainRelays(cached: []),
            [newPrimary, previousPrimary]
        )
    }
}

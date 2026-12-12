import XCTest
@testable import PricingStudioCore

final class NostrNotificationPreferencesTests: XCTestCase {

    private let npubA = "npub1aaaTESTfixture000000000000000000000000000000000000000000"
    private let npubB = "npub1bbbTESTfixture000000000000000000000000000000000000000000"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "notifications.mutedNpubs")
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "notifications.mutedNpubs")
        super.tearDown()
    }

    func testDefaultsToEnabled() {
        XCTAssertTrue(NostrNotificationPreferences.isEnabled(npub: npubA))
        XCTAssertFalse(NostrNotificationPreferences.isMuted(npub: npubA))
    }

    func testMuteThenEnableRoundTrip() {
        NostrNotificationPreferences.setEnabled(false, npub: npubA)
        XCTAssertTrue(NostrNotificationPreferences.isMuted(npub: npubA))
        XCTAssertFalse(NostrNotificationPreferences.isEnabled(npub: npubA))

        NostrNotificationPreferences.setEnabled(true, npub: npubA)
        XCTAssertFalse(NostrNotificationPreferences.isMuted(npub: npubA))
        XCTAssertTrue(NostrNotificationPreferences.isEnabled(npub: npubA))
    }

    func testMuteIsPerNpub() {
        NostrNotificationPreferences.setEnabled(false, npub: npubA)
        XCTAssertTrue(NostrNotificationPreferences.isMuted(npub: npubA))
        XCTAssertFalse(NostrNotificationPreferences.isMuted(npub: npubB),
                       "muting one npub must not affect another")
    }

    func testMutingIsIdempotent() {
        NostrNotificationPreferences.setEnabled(false, npub: npubA)
        NostrNotificationPreferences.setEnabled(false, npub: npubA)
        // Enabling once must fully clear it — no lingering duplicate entry.
        NostrNotificationPreferences.setEnabled(true, npub: npubA)
        XCTAssertTrue(NostrNotificationPreferences.isEnabled(npub: npubA))
    }

    func testPersistsAcrossReads() {
        NostrNotificationPreferences.setEnabled(false, npub: npubB)
        // Fresh read (no in-memory cache) still reflects the muted state.
        XCTAssertTrue(NostrNotificationPreferences.isMuted(npub: npubB))
    }

    // MARK: - Global mode (backwards compatible UserDefaults)

    /// Installed copies store these exact strings under `dm.notificationMode`.
    /// A rename would silently flip everyone back to deduplicated.
    func testLegacyStoredModesKeepTheirMeaning() {
        XCTAssertEqual(NostrNotificationPreferences.modeDefaultsKey, "dm.notificationMode")
        XCTAssertEqual(NostrNotificationPreferences.Mode.off.rawValue, "off")
        XCTAssertEqual(NostrNotificationPreferences.Mode.deduplicated.rawValue, "deduplicated")
        XCTAssertEqual(NostrNotificationPreferences.Mode.allRelays.rawValue, "all_relays")
        XCTAssertEqual(NostrNotificationPreferences.Mode.approvalsOnly.rawValue, "approvals_only")

        let defaults = makeDefaults()
        defaults.set("off", forKey: "dm.notificationMode")
        XCTAssertEqual(NostrNotificationPreferences.mode(in: defaults), .off)

        defaults.set("deduplicated", forKey: "dm.notificationMode")
        XCTAssertEqual(NostrNotificationPreferences.mode(in: defaults), .deduplicated)

        defaults.set("all_relays", forKey: "dm.notificationMode")
        XCTAssertEqual(NostrNotificationPreferences.mode(in: defaults), .allRelays)

        defaults.removeObject(forKey: "dm.notificationMode")
        XCTAssertEqual(NostrNotificationPreferences.mode(in: defaults), .deduplicated,
                       "a missing value is the historical default")

        defaults.set("weekly-digest", forKey: "dm.notificationMode")
        XCTAssertEqual(NostrNotificationPreferences.mode(in: defaults), .deduplicated,
                       "an unknown value must not change behavior")
    }

    func testApprovalsOnlyRoundTrips() {
        let defaults = makeDefaults()
        NostrNotificationPreferences.setMode(.approvalsOnly, in: defaults)
        XCTAssertEqual(defaults.string(forKey: "dm.notificationMode"), "approvals_only")
        XCTAssertEqual(NostrNotificationPreferences.mode(in: defaults), .approvalsOnly)
    }

    func testApprovalsOnlyPostsApprovalsAndSuppressesTraffic() {
        for muted in [false, true] {
            XCTAssertFalse(
                NostrNotificationPreferences.shouldPostBanner(.traffic, mode: .approvalsOnly, actorMuted: muted),
                "approvals-only suppresses ordinary DM banners (muted=\(muted))"
            )
            XCTAssertTrue(
                NostrNotificationPreferences.shouldPostBanner(.approval, mode: .approvalsOnly, actorMuted: muted),
                "approvals-only still posts Allow Access (muted=\(muted))"
            )
        }
        XCTAssertEqual(NostrNotificationPreferences.arrivalDedup(for: .approvalsOnly), .once)
    }

    /// Muting an identity silences its DM traffic. Allow Access is a different
    /// banner and still posts. Global Off is the switch that silences both.
    func testPerActorMuteSilencesTrafficButNotApprovals() {
        for mode in [NostrNotificationPreferences.Mode.deduplicated, .allRelays] {
            XCTAssertFalse(
                NostrNotificationPreferences.shouldPostBanner(.traffic, mode: mode, actorMuted: true)
            )
            XCTAssertTrue(
                NostrNotificationPreferences.shouldPostBanner(.approval, mode: mode, actorMuted: true),
                "\(mode) still posts Allow Access for a muted identity"
            )
            XCTAssertTrue(
                NostrNotificationPreferences.shouldPostBanner(.traffic, mode: mode, actorMuted: false)
            )
            XCTAssertTrue(
                NostrNotificationPreferences.shouldPostBanner(.approval, mode: mode, actorMuted: false)
            )
        }
    }

    func testApprovalsOnWatchSuppressesAllowAccessOnThisDevice() {
        for mode in NostrNotificationPreferences.Mode.allCases {
            for muted in [false, true] {
                XCTAssertFalse(
                    NostrNotificationPreferences.shouldPostBanner(
                        .approval, mode: mode, actorMuted: muted, approvalsOnWatch: true
                    ),
                    "\(mode) must not post Allow Access on iPhone/iPad when the Watch owns it"
                )
            }
        }
        XCTAssertTrue(
            NostrNotificationPreferences.shouldPostBanner(
                .traffic, mode: .deduplicated, actorMuted: false, approvalsOnWatch: true
            ),
            "ordinary DM banners stay under the existing mode when Approvals on Watch is on"
        )
        XCTAssertFalse(
            NostrNotificationPreferences.shouldPostBanner(
                .traffic, mode: .deduplicated, actorMuted: true, approvalsOnWatch: true
            )
        )
        XCTAssertTrue(
            NostrNotificationPreferences.shouldPostBanner(
                .approval, mode: .deduplicated, actorMuted: false, approvalsOnWatch: false
            ),
            "the default keeps Allow Access banners on this device"
        )
    }

    func testOffSilencesTrafficAndApprovals() {
        for muted in [false, true] {
            XCTAssertFalse(
                NostrNotificationPreferences.shouldPostBanner(.traffic, mode: .off, actorMuted: muted)
            )
            XCTAssertFalse(
                NostrNotificationPreferences.shouldPostBanner(.approval, mode: .off, actorMuted: muted)
            )
        }
        XCTAssertEqual(NostrNotificationPreferences.arrivalDedup(for: .off), .suppressAll)
        XCTAssertEqual(NostrNotificationPreferences.arrivalDedup(for: .allRelays), .everyDelivery)
        XCTAssertEqual(NostrNotificationPreferences.arrivalDedup(for: .deduplicated), .once)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "test.notificationPrefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

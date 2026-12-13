import XCTest
@testable import PricingStudioCore

/// The alert's `dpyc` object, and the face that must not say All Clear
/// before a refresh has actually finished.
final class WatchNotificationTests: XCTestCase {

    /// Lowercase form of the id `GET /pending` stores. Hub ingest lowercases
    /// `event.id` for the pending key and logs that string as `eventId`.
    private let eventId = "b4319e4165813c5697bbb45c5a84eac4ac8a08cc6f0e5a43039d2ea36ffede34"
    /// NIP-98 pubkey / gift-wrap `p` tag. That is the registered recipient.
    private let pubkey = "c812f06c4a4e8ec1b81fc4394fd3845599a5c36baf986e96da9e7c924e8073c7"
    private let npub = "npub1w4jmdng7hfzy85j0y9eapgtt2qe6v02f88vv8r35zf6zv7339paq26huw2"

    func testPushWithDpycNamesThePendingEventAndRecipient() {
        let info: [AnyHashable: Any] = [
            "aps": [
                "alert": ["title": "Grant Proxy?", "body": "Tap to review request"],
                "sound": "default",
            ] as [String: Any],
            "dpyc": [
                "eventId": eventId.uppercased(),
                "recipient": pubkey.uppercased(),
            ] as [String: Any],
        ]
        let target = WatchPushPayload.target(in: info)
        XCTAssertEqual(target?.eventId, eventId)
        XCTAssertEqual(target?.recipient, pubkey)
    }

    func testPushAcceptsSnakeCaseEventIdAndAJsonStringObject() {
        let json = "{\"event_id\":\"\(eventId)\",\"recipient\":\"\(pubkey)\"}"
        let info: [AnyHashable: Any] = [
            "aps": ["alert": "Grant Proxy?"] as [String: Any],
            "dpyc": json,
        ]
        let target = WatchPushPayload.target(in: info)
        XCTAssertEqual(target?.eventId, eventId)
        XCTAssertEqual(target?.recipient, pubkey)
    }

    func testPushWithoutDpycIsNotATarget() {
        let legacy: [AnyHashable: Any] = [
            "aps": [
                "alert": ["title": "Grant Proxy?", "body": "Tap to review request"],
            ] as [String: Any],
            "courier_bridge": "wake",
            "watchifier": "wake",
        ]
        XCTAssertNil(WatchPushPayload.target(in: legacy))
        XCTAssertNil(WatchPushPayload.target(in: [:]))
        XCTAssertNil(WatchPushPayload.target(in: ["dpyc": ["eventId": "  ", "recipient": pubkey]]))
        let conflict: [AnyHashable: Any] = [
            "dpyc": [
                "eventId": eventId,
                "event_id": "not-the-same-event",
                "recipient": pubkey,
            ] as [String: Any],
        ]
        XCTAssertNil(WatchPushPayload.target(in: conflict), "disagreeing id aliases fall back to a normal refresh")
    }

    func testRecipientIsTheRegisteredPubkeyNotAnNpub() {
        let other = WatchIdentityRef(
            npub: "npub1otherkey",
            publicKeyHex: String(repeating: "ab", count: 32)
        )
        let patron = WatchIdentityRef(npub: npub, publicKeyHex: pubkey)
        let identities = [other, patron]
        XCTAssertEqual(WatchRecipientMatch.npub(matching: pubkey.uppercased(), in: identities), npub)
        XCTAssertNil(
            WatchRecipientMatch.npub(matching: npub, in: identities),
            "the deployed push names the NIP-98 pubkey, not an npub"
        )
        XCTAssertNil(WatchPushPayload.target(in: [
            "dpyc": ["eventId": eventId, "recipient": npub] as [String: Any],
        ]))
        XCTAssertNil(WatchRecipientMatch.npub(matching: "deadbeef", in: identities))
    }

    func testRoutingOpensThePushedEventEvenWhenItIsNotFirst() {
        let ids = ["earlier-event", eventId.uppercased(), "later-event"]
        XCTAssertEqual(
            WatchPushedRequestRouting.eventToOpen(focusedEventId: eventId, eventIds: ids),
            eventId.uppercased()
        )
        XCTAssertNil(WatchPushedRequestRouting.eventToOpen(focusedEventId: nil, eventIds: ids))
        XCTAssertNil(WatchPushedRequestRouting.eventToOpen(focusedEventId: "missing", eventIds: ids))
        XCTAssertEqual(
            WatchRootRouting.screen(
                pairingNeeded: false,
                hasLoadedIdentities: true,
                hasCompletedRefresh: true,
                itemCount: 1,
                outcomeNote: nil,
                faceNotice: nil
            ),
            .decision
        )
    }

    func testLoadingIsNotAllClearBeforeTheFirstCompletedRefresh() {
        let checking = WatchRootRouting.screen(
            pairingNeeded: false,
            hasLoadedIdentities: true,
            hasCompletedRefresh: false,
            itemCount: 0,
            outcomeNote: nil,
            faceNotice: nil
        )
        XCTAssertEqual(checking, .loading)
        XCTAssertNotEqual(checking, .allClear)
        XCTAssertEqual(WatchAllowAccessFace.checkingTitle(openingPushedRequest: true), "Opening the request…")
        XCTAssertFalse(WatchAllowAccessFace.checkingForRequests.contains("All Clear"))

        let finishedEmpty = WatchRootRouting.screen(
            pairingNeeded: false,
            hasLoadedIdentities: true,
            hasCompletedRefresh: true,
            itemCount: 0,
            outcomeNote: nil,
            faceNotice: nil
        )
        XCTAssertEqual(finishedEmpty, .allClear)
    }
}

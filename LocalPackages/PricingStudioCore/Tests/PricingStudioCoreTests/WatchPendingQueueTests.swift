import XCTest
@testable import PricingStudioCore

/// Two Secure-Courier npub approval requests arriving close together.
/// The Watch used to keep only the later push, then say All Clear after
/// that one was approved, even though the earlier wrap was still pending.
final class WatchPendingQueueTests: XCTestCase {

    private let patron = "npub1d9996-patron-key"
    private let otherKey = "npub1aamuu-first-key"
    private let firstId = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let secondId = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    private let thirdId = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let recipient = "c812f06c4a4e8ec1b81fc4394fd3845599a5c36baf986e96da9e7c924e8073c7"

    func testTwoRequestsCloseTogetherStayAvailableAfterTheLaterOneIsApproved() {
        let first = entry(firstId)
        let second = entry(secondId)

        // First wrap lands, then a second push arrives before the wrist decides.
        var queue = WatchPendingQueue.keepingEveryPending([first], now: now, eventId: { $0.eventId })
        let openedFirst = WatchPendingFocusMachine.reduce(
            nil,
            .receive(eventId: firstId, recipient: recipient, at: now, keysLoaded: true),
            now: now
        )
        XCTAssertEqual(openedFirst.record?.eventId, firstId)

        let laterPush = now.addingTimeInterval(2)
        let openedSecond = WatchPendingFocusMachine.reduce(
            openedFirst.record,
            .receive(eventId: secondId, recipient: recipient, at: laterPush, keysLoaded: true),
            now: laterPush
        )
        XCTAssertEqual(
            openedSecond.record?.eventId,
            secondId,
            "the tap opens the request that just arrived"
        )

        // GET /pending for that recipient returns both wraps. Keeping only
        // the named id is the bug: the earlier wrap is still pending.
        let pendingFromBridge = [second, first]
        queue = WatchPendingQueue.merging(
            existing: queue,
            incoming: WatchPendingQueue.keepingEveryPending(
                pendingFromBridge,
                now: laterPush,
                eventId: { $0.eventId }
            ),
            eventId: { $0.eventId },
            now: laterPush
        )
        XCTAssertEqual(Set(queue.map(\.eventId)), [firstId, secondId])
        XCTAssertEqual(
            screen(itemCount: queue.count, focus: .presented),
            .queue,
            "two pending requests are a queue, not a single decision"
        )

        queue = WatchPendingQueue.removing(secondId, from: queue, id: { $0.eventId })
        XCTAssertEqual(queue.map(\.eventId), [firstId], "approving the later request leaves the earlier one")
        XCTAssertEqual(
            screen(itemCount: queue.count, outcomeNote: "Granted for 2 hours."),
            .decision,
            "the earlier request is still waiting, so this is not All Clear"
        )
        XCTAssertNotEqual(screen(itemCount: queue.count), .allClear)

        queue = WatchPendingQueue.removing(firstId, from: queue, id: { $0.eventId })
        XCTAssertTrue(queue.isEmpty)
        XCTAssertEqual(screen(itemCount: queue.count), .allClear)
    }

    func testThreeRequestsKeepEachEarlierOneAfterTheLatestIsApproved() {
        let arrived = [entry(firstId), entry(secondId), entry(thirdId)]
        var queue = WatchPendingQueue.keepingEveryPending(arrived, now: now, eventId: { $0.eventId })
        XCTAssertEqual(queue.map(\.eventId), [firstId, secondId, thirdId])

        queue = WatchPendingQueue.removing(thirdId, from: queue, id: { $0.eventId })
        XCTAssertEqual(Set(queue.map(\.eventId)), [firstId, secondId])
        XCTAssertEqual(screen(itemCount: queue.count), .queue)

        queue = WatchPendingQueue.removing(secondId, from: queue, id: { $0.eventId })
        XCTAssertEqual(queue.map(\.eventId), [firstId])
        XCTAssertEqual(screen(itemCount: queue.count), .decision)

        queue = WatchPendingQueue.removing(firstId, from: queue, id: { $0.eventId })
        XCTAssertEqual(screen(itemCount: 0), .allClear)
    }

    func testFocusedFetchKeepsTheEarlierWrapThePushDidNotName() {
        let pendingFromBridge = [entry(secondId), entry(firstId)]
        let namedOnly = pendingFromBridge.filter { $0.eventId == secondId }
        XCTAssertEqual(namedOnly.map(\.eventId), [secondId], "the old focused filter dropped the earlier wrap")

        let kept = WatchPendingQueue.keepingEveryPending(
            pendingFromBridge,
            now: now,
            eventId: { $0.eventId }
        )
        XCTAssertEqual(Set(kept.map(\.eventId)), [firstId, secondId])
    }

    func testResumePollDoesNotDropTheRecipientWrapsItSkipped() {
        let earlier = entry(firstId)
        let other = WatchPendingQueue.Entry(eventId: thirdId, ownerNpub: otherKey)
        // Focused fetch covered the patron key. The next walk fetches the
        // other identity and must not replace the queue with that key alone.
        let afterResume = WatchPendingQueue.applyingPoll(
            existing: [earlier],
            fetchedOwners: [otherKey],
            incoming: [other],
            ownerNpub: { $0.ownerNpub },
            eventId: { $0.eventId },
            now: now
        )
        XCTAssertEqual(Set(afterResume.map(\.eventId)), [firstId, thirdId])

        let emptyOtherKey = WatchPendingQueue.applyingPoll(
            existing: [earlier],
            fetchedOwners: [otherKey],
            incoming: [],
            ownerNpub: { $0.ownerNpub },
            eventId: { $0.eventId },
            now: now
        )
        XCTAssertEqual(
            emptyOtherKey.map(\.eventId),
            [firstId],
            "an empty answer from another key is not All Clear while the earlier wrap is still loaded"
        )
        XCTAssertEqual(screen(itemCount: emptyOtherKey.count), .decision)
    }

    func testAResolvedWrapDoesNotComeBackFromALaterPendingList() {
        var resolved = WatchResolvedEvents()
        resolved.insert(secondId, now: now)
        let kept = WatchPendingQueue.merging(
            existing: [entry(firstId)],
            incoming: [entry(secondId), entry(firstId)],
            eventId: { $0.eventId },
            hiding: resolved,
            now: now
        )
        XCTAssertEqual(kept.map(\.eventId), [firstId])
    }

    private func entry(_ eventId: String) -> WatchPendingQueue.Entry {
        WatchPendingQueue.Entry(eventId: eventId, ownerNpub: patron)
    }

    private func screen(
        itemCount: Int,
        outcomeNote: String? = nil,
        focus: WatchPendingFocusFace = .none
    ) -> WatchRootScreen {
        WatchRootRouting.screen(
            pairingNeeded: false,
            hasLoadedIdentities: true,
            hasCompletedRefresh: true,
            itemCount: itemCount,
            outcomeNote: outcomeNote,
            faceNotice: nil,
            focus: focus
        )
    }
}

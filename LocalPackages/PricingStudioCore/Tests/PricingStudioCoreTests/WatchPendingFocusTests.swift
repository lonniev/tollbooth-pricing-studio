import XCTest
@testable import PricingStudioCore

/// The push the Watch just showed the human, and the roster pass that must
/// not be allowed to forget it.
final class WatchPendingFocusTests: XCTestCase {

    private let eventId = "b4319e4165813c5697bbb45c5a84eac4ac8a08cc6f0e5a43039d2ea36ffede34"
    private let pubkey = "c812f06c4a4e8ec1b81fc4394fd3845599a5c36baf986e96da9e7c924e8073c7"
    /// 5:52:58. The roster pass is already running.
    private let passStarted = Date(timeIntervalSince1970: 1_700_000_000)
    /// 5:53:39. The push arrives while that pass is suspended.
    private let pushedAt = Date(timeIntervalSince1970: 1_700_000_041)

    // MARK: - Current face, kept

    func testACompletedRefreshWithNoFocusIsStillAllClear() {
        XCTAssertEqual(WatchifierPending.ttl, 15 * 60)
        XCTAssertEqual(WatchResolvedEvents.lifetime, WatchifierPending.ttl)
        XCTAssertEqual(
            screen(hasCompletedRefresh: false, focus: .none),
            .loading,
            "a registration that finishes first is not an empty queue"
        )
        XCTAssertEqual(screen(hasCompletedRefresh: true, focus: .none), .allClear)
        XCTAssertEqual(
            WatchAllowAccessFace.focusTitle(for: .loading),
            WatchAllowAccessFace.checkingForRequests
        )
        XCTAssertEqual(
            WatchAllowAccessFace.focusTitle(for: .openingRequest),
            WatchAllowAccessFace.openingRequest
        )
        XCTAssertNil(WatchAllowAccessFace.focusTitle(for: .allClear))
    }

    // MARK: - The pass that started before the push

    func testStalePassFinishingAfterThePushDoesNotClearOrShowAllClear() {
        var suspension = WatchSuspensionTracker()
        let pass = WatchRosterPass(startedAt: passStarted, suspensionEpoch: suspension.value)
        suspension.note(.inactive)
        suspension.note(.background)

        let opened = WatchPendingFocusMachine.reduce(
            nil,
            .receive(eventId: eventId, recipient: pubkey, at: pushedAt, keysLoaded: true),
            now: pushedAt
        )
        let record = opened.record
        XCTAssertEqual(record?.state, .fetching(attempt: 1))
        XCTAssertEqual(record?.attempts, 0)
        XCTAssertEqual(opened.command, .fetchNow)

        let effect = WatchRosterPassAdmission.effect(
            pass: pass,
            focus: record,
            currentSuspensionEpoch: suspension.value,
            now: pushedAt
        )
        XCTAssertFalse(effect.maySetCompletedRefresh, "a pass that started before the push must not settle")
        XCTAssertFalse(effect.mayClearFocus, "a roster pass never clears the record")
        XCTAssertFalse(effect.mayDriveAllClear)

        XCTAssertFalse(WatchRosterPassAdmission.maySettle(
            pass,
            focusReceivedAt: record?.receivedAt,
            currentSuspensionEpoch: suspension.value
        ))
        XCTAssertEqual(suspension.value, 1, "inactive then background is one suspension")

        let face = WatchPendingFocusFace.resolve(record, now: pushedAt)
        XCTAssertEqual(face, .opening)
        XCTAssertEqual(screen(hasCompletedRefresh: effect.maySetCompletedRefresh, focus: face), .openingRequest)
        XCTAssertNotEqual(
            screen(hasCompletedRefresh: true, focus: face),
            .allClear,
            "a refresh flag left over from before the push is not All Clear"
        )
        XCTAssertEqual(
            screen(pairingNeeded: true, hasCompletedRefresh: true, focus: face),
            .openingRequest
        )
    }

    func testAPassThatSpannedSuspensionCannotSettleEvenWithNoFocus() {
        var suspension = WatchSuspensionTracker()
        let pass = WatchRosterPass(startedAt: passStarted, suspensionEpoch: suspension.value)
        suspension.note(.background)
        suspension.note(.active)
        XCTAssertEqual(suspension.value, 1)
        let effect = WatchRosterPassAdmission.effect(
            pass: pass,
            focus: nil,
            currentSuspensionEpoch: suspension.value,
            now: pushedAt
        )
        XCTAssertFalse(effect.maySetCompletedRefresh)
        XCTAssertFalse(effect.mayClearFocus)
        XCTAssertFalse(effect.mayDriveAllClear)
        XCTAssertEqual(screen(hasCompletedRefresh: false, focus: .none), .loading)
    }

    func testAFreshPassAfterThePushMaySettleButDoesNotClearTheRecord() {
        var suspension = WatchSuspensionTracker()
        suspension.note(.inactive)
        let pass = WatchRosterPass(startedAt: pushedAt.addingTimeInterval(1), suspensionEpoch: suspension.value)
        let record = fetching()
        let effect = WatchRosterPassAdmission.effect(
            pass: pass,
            focus: record,
            currentSuspensionEpoch: suspension.value,
            now: pushedAt.addingTimeInterval(2)
        )
        XCTAssertTrue(effect.maySetCompletedRefresh)
        XCTAssertFalse(effect.mayClearFocus)
        XCTAssertFalse(effect.mayDriveAllClear, "opening still blocks All Clear")

        let quiet = WatchRosterPassAdmission.effect(
            pass: pass,
            focus: nil,
            currentSuspensionEpoch: suspension.value,
            now: pushedAt
        )
        XCTAssertTrue(quiet.maySetCompletedRefresh)
        XCTAssertTrue(quiet.mayDriveAllClear)
        XCTAssertFalse(quiet.mayClearFocus)
        XCTAssertFalse(WatchRosterPassAdmission.effect(
            pass: nil,
            focus: nil,
            currentSuspensionEpoch: 0,
            now: pushedAt
        ).maySetCompletedRefresh)
    }

    // MARK: - Cold launch and keys

    func testColdLaunchRestoresTheRecord() {
        let defaults = makeDefaults()
        let saved = WatchPendingFocusStore.receive(
            eventId: eventId.uppercased(),
            recipient: pubkey.uppercased(),
            at: pushedAt,
            keysLoaded: false,
            defaults: defaults
        )
        XCTAssertEqual(saved?.state, .awaitingKeys)
        XCTAssertEqual(saved?.eventId, eventId)
        XCTAssertEqual(saved?.recipient, pubkey)

        let restored = WatchPendingFocusStore.load(from: defaults, now: pushedAt.addingTimeInterval(30))
        XCTAssertEqual(restored, saved)
        XCTAssertEqual(WatchPendingFocusFace.resolve(restored, now: pushedAt.addingTimeInterval(30)), .opening)
        XCTAssertEqual(screen(hasCompletedRefresh: true, focus: .opening), .openingRequest)
    }

    func testPushBeforeKeysLoadWaitsAndDoesNotForgetOnEmptyRoster() {
        let waiting = WatchPendingFocusMachine.reduce(
            nil,
            .receive(eventId: eventId, recipient: pubkey, at: pushedAt, keysLoaded: false),
            now: pushedAt
        )
        XCTAssertEqual(waiting.record?.state, .awaitingKeys)
        XCTAssertNil(waiting.command)
        XCTAssertEqual(screen(pairingNeeded: true, focus: .opening), .openingRequest)

        let emptied = WatchPendingFocusMachine.reduce(waiting.record, .keysMissing, now: pushedAt)
        XCTAssertEqual(emptied.record?.eventId, eventId, "showEmpty must not clear the record")
        XCTAssertEqual(emptied.record?.state, .awaitingKeys)
        XCTAssertEqual(emptied.record?.attempts, 0)
        XCTAssertNil(emptied.command)

        let ready = WatchPendingFocusMachine.reduce(emptied.record, .keysLoaded, now: pushedAt)
        XCTAssertEqual(ready.record?.state, .fetching(attempt: 1))
        XCTAssertEqual(ready.record?.attempts, 0)
        XCTAssertEqual(ready.command, .fetchNow)
        XCTAssertEqual(ready.record?.receivedAt, pushedAt)

        let keysWentAway = WatchPendingFocusMachine.reduce(ready.record, .keysMissing, now: pushedAt)
        XCTAssertEqual(keysWentAway.record?.eventId, eventId)
        XCTAssertEqual(keysWentAway.record?.state, .awaitingKeys)
        XCTAssertEqual(keysWentAway.record?.attempts, 0, "losing the keys is not an attempt")
        XCTAssertNil(keysWentAway.command)
    }

    func testASecondDeliveryWhileFetchingDoesNotResetTheBudget() {
        var record = fetching()
        record = WatchPendingFocusMachine.reduce(record, .absent, now: pushedAt).record!
        XCTAssertEqual(record.attempts, 1)
        let again = WatchPendingFocusMachine.reduce(
            record,
            .receive(eventId: eventId.uppercased(), recipient: pubkey, at: pushedAt.addingTimeInterval(2), keysLoaded: true),
            now: pushedAt.addingTimeInterval(2)
        )
        XCTAssertEqual(again.record?.attempts, 1)
        XCTAssertEqual(again.record?.receivedAt, pushedAt)
        XCTAssertNil(again.command, "the fetch already running is the one that counts")
    }

    // MARK: - Focused fetch outcomes

    func testA200WithoutTheEventRetriesThenConfirmedGone() {
        var record: WatchPendingFocus? = fetching()
        let delays = [5.0, 10, 20, 30]
        for delay in delays {
            let step = WatchPendingFocusMachine.reduce(record, .absent, now: pushedAt)
            XCTAssertEqual(step.command, .fetchAfter(delay))
            record = step.record
            XCTAssertEqual(WatchPendingFocusFace.resolve(record, now: pushedAt), .opening)
        }
        let done = WatchPendingFocusMachine.reduce(record, .absent, now: pushedAt)
        XCTAssertEqual(done.record?.attempts, WatchPendingFocusRetry.maxAttempts)
        XCTAssertEqual(done.record?.state, .confirmedGone)
        XCTAssertNil(done.command)
        XCTAssertEqual(screen(hasCompletedRefresh: true, focus: .confirmedGone), .focusGone)
        XCTAssertEqual(
            WatchAllowAccessFace.focusTitle(for: .focusGone),
            "That request is no longer pending"
        )
        XCTAssertNotEqual(screen(hasCompletedRefresh: true, focus: .confirmedGone), .allClear)

        let held = WatchPendingFocusMachine.reduce(done.record, .briefElapsed, now: pushedAt)
        XCTAssertNil(held.record)
        XCTAssertEqual(screen(hasCompletedRefresh: true, focus: .none), .allClear)
        XCTAssertEqual(WatchPendingFocusTiming.confirmedGoneHold, 6)
    }

    func testATransportFailureRetriesThenFailed() {
        assertTerminal(.transportFailed, state: .failed, screen: .focusFailed, title: "Couldn't load the request")
    }

    func testADecryptFailureRetriesThenFailed() {
        assertTerminal(.decryptFailed, state: .failed, screen: .focusFailed, title: WatchAllowAccessFace.couldNotLoadRequest)
    }

    func testCancellationIsNotAnAttemptAndRearms() {
        var record = fetching()
        for _ in 0..<4 {
            let step = WatchPendingFocusMachine.reduce(record, .cancelled, now: pushedAt)
            XCTAssertEqual(step.record?.attempts, 0)
            XCTAssertEqual(step.command, .fetchNow)
            record = step.record!
        }
        let miss = WatchPendingFocusMachine.reduce(record, .absent, now: pushedAt)
        XCTAssertEqual(miss.record?.attempts, 1)
        XCTAssertEqual(miss.command, .fetchAfter(5))
        XCTAssertNotEqual(miss.record?.state, .confirmedGone)
    }

    func testSharedRearmsAndAFocusedLeaderDoesNot() {
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])
        let floor = CourierBridgeDoctrine.minimumPendingSpacing
        XCTAssertEqual(
            WatchFocusedFetchDisposition.disposition(.shared(report), leaderWasFocused: false, sharedWait: floor),
            .rearm(after: floor)
        )
        let held = WatchCadenceOutcome<WatchApprovalRoster.PollReport>.suppressed(retryAfter: 2)
        XCTAssertEqual(
            WatchFocusedFetchDisposition.disposition(held, leaderWasFocused: false, sharedWait: floor),
            .rearm(after: 2)
        )
        XCTAssertEqual(
            WatchFocusedFetchDisposition.disposition(.shared(report), leaderWasFocused: true, sharedWait: floor),
            .ignore
        )
        XCTAssertEqual(
            WatchFocusedFetchDisposition.disposition(.performed(report), leaderWasFocused: true, sharedWait: floor),
            .apply
        )
        let still = fetching()
        XCTAssertEqual(still.attempts, 0, "re-arm is not an attempt")
    }

    func testExpiryClearsTheRecord() {
        let record = fetching()
        let still = WatchPendingFocusMachine.reduce(
            record,
            .tick(pushedAt.addingTimeInterval(WatchifierPending.ttl - 1)),
            now: pushedAt.addingTimeInterval(WatchifierPending.ttl - 1)
        )
        XCTAssertEqual(still.record?.eventId, eventId)
        let gone = WatchPendingFocusMachine.reduce(
            record,
            .tick(pushedAt.addingTimeInterval(WatchifierPending.ttl)),
            now: pushedAt.addingTimeInterval(WatchifierPending.ttl)
        )
        XCTAssertNil(gone.record)
        XCTAssertEqual(WatchPendingFocusFace.resolve(record, now: pushedAt.addingTimeInterval(WatchifierPending.ttl)), .none)
        let defaults = makeDefaults()
        WatchPendingFocusStore.save(record, to: defaults)
        XCTAssertNil(WatchPendingFocusStore.load(
            from: defaults,
            now: pushedAt.addingTimeInterval(WatchifierPending.ttl)
        ))
    }

    func testGrantClearsTheRecordAndADifferentIdDoesNot() {
        let presented = WatchPendingFocusMachine.reduce(fetching(), .found, now: pushedAt)
        XCTAssertEqual(presented.record?.state, .presented)
        XCTAssertNil(presented.command)
        XCTAssertEqual(screen(itemCount: 1, focus: .presented), .decision)
        XCTAssertEqual(screen(itemCount: 0, focus: .presented), .openingRequest)

        let cleared = WatchPendingFocusMachine.reduce(
            presented.record,
            .resolved(eventId: eventId.uppercased()),
            now: pushedAt
        )
        XCTAssertNil(cleared.record)
        XCTAssertEqual(
            screen(itemCount: 0, outcomeNote: WatchAllowAccessFace.granted(for: "2 hours"), focus: .none),
            .confirmation
        )

        let kept = WatchPendingFocusMachine.reduce(
            presented.record,
            .resolved(eventId: "someone-else"),
            now: pushedAt
        )
        XCTAssertEqual(kept.record, presented.record)
    }

    func testDeclineClearsTheRecord() {
        let presented = WatchPendingFocusMachine.reduce(fetching(), .found, now: pushedAt).record
        let cleared = WatchPendingFocusMachine.reduce(presented, .resolved(eventId: eventId), now: pushedAt)
        XCTAssertNil(cleared.record)
    }

    func testRestartKeepsAnUnresolvedRecordAndRearmsTheFetch() {
        var record = fetching()
        record = WatchPendingFocusMachine.reduce(record, .transportFailed, now: pushedAt).record!
        XCTAssertEqual(record.attempts, 1)
        let restarted = WatchPendingFocusMachine.reduce(record, .restart(keysLoaded: true), now: pushedAt)
        XCTAssertEqual(restarted.record?.eventId, eventId)
        XCTAssertEqual(restarted.record?.attempts, 1, "Restart does not spend an attempt")
        XCTAssertEqual(restarted.record?.receivedAt, pushedAt)
        XCTAssertEqual(restarted.command, .fetchNow)
        XCTAssertEqual(WatchPendingFocusFace.resolve(restarted.record, now: pushedAt), .opening)

        let waiting = WatchPendingFocusMachine.reduce(
            nil,
            .receive(eventId: eventId, recipient: pubkey, at: pushedAt, keysLoaded: false),
            now: pushedAt
        ).record
        let stillWaiting = WatchPendingFocusMachine.reduce(waiting, .restart(keysLoaded: false), now: pushedAt)
        XCTAssertEqual(stillWaiting.record?.state, .awaitingKeys)
        XCTAssertNil(stillWaiting.command)
        let promoted = WatchPendingFocusMachine.reduce(waiting, .restart(keysLoaded: true), now: pushedAt)
        XCTAssertEqual(promoted.command, .fetchNow)
    }

    func testRetryFromFailedAndGoneStartsAFreshBudget() {
        let failed = walk(fetching(), .transportFailed, times: WatchPendingFocusRetry.maxAttempts)
        XCTAssertEqual(failed.state, .failed)
        let retried = WatchPendingFocusMachine.reduce(failed, .retry(keysLoaded: true), now: pushedAt)
        XCTAssertEqual(retried.record?.attempts, 0)
        XCTAssertEqual(retried.record?.state, .fetching(attempt: 1))
        XCTAssertEqual(retried.command, .fetchNow)
        XCTAssertEqual(retried.record?.receivedAt, pushedAt)

        let gone = walk(fetching(), .absent, times: WatchPendingFocusRetry.maxAttempts)
        let again = WatchPendingFocusMachine.reduce(gone, .retry(keysLoaded: false), now: pushedAt)
        XCTAssertEqual(again.record?.state, .awaitingKeys)
        XCTAssertNil(again.command)
    }

    func testANewPushReplacesThePreviousRecord() {
        let first = fetching()
        let other = String(repeating: "ab", count: 32)
        let next = WatchPendingFocusMachine.reduce(
            first,
            .receive(eventId: other, recipient: pubkey, at: pushedAt.addingTimeInterval(5), keysLoaded: true),
            now: pushedAt.addingTimeInterval(5)
        )
        XCTAssertEqual(next.record?.eventId, other)
        XCTAssertEqual(next.record?.attempts, 0)
        XCTAssertEqual(next.command, .fetchNow)
    }

    func testFoundRoutesToTheDecisionAndStopsTheRetry() {
        var record = WatchPendingFocusMachine.reduce(fetching(), .absent, now: pushedAt).record
        let found = WatchPendingFocusMachine.reduce(record, .found, now: pushedAt)
        XCTAssertEqual(found.record?.state, .presented)
        XCTAssertEqual(found.record?.attempts, 1)
        XCTAssertNil(found.command)
        XCTAssertEqual(screen(hasCompletedRefresh: false, itemCount: 1, focus: .presented), .decision)
        record = found.record
        let ignored = WatchPendingFocusMachine.reduce(record, .cancelled, now: pushedAt)
        XCTAssertEqual(ignored.record?.state, .presented, "a late cancel must not reopen a request already on screen")
    }

    // MARK: - Helpers

    private func assertTerminal(
        _ event: WatchPendingFocusMachine.Event,
        state: WatchPendingFocus.State,
        screen expected: WatchRootScreen,
        title: String
    ) {
        var record: WatchPendingFocus? = fetching()
        for delay in [5.0, 10, 20, 30] {
            let step = WatchPendingFocusMachine.reduce(record, event, now: pushedAt)
            XCTAssertEqual(step.command, .fetchAfter(delay))
            record = step.record
        }
        let done = WatchPendingFocusMachine.reduce(record, event, now: pushedAt)
        XCTAssertEqual(done.record?.state, state)
        XCTAssertEqual(done.record?.attempts, 5)
        XCTAssertNil(done.command)
        let face: WatchPendingFocusFace = state == .failed ? .failed : .confirmedGone
        XCTAssertEqual(screen(hasCompletedRefresh: true, focus: face), expected)
        XCTAssertEqual(WatchAllowAccessFace.focusTitle(for: expected), title)
        XCTAssertNotEqual(screen(hasCompletedRefresh: true, focus: face), .allClear)
    }

    private func walk(
        _ start: WatchPendingFocus,
        _ event: WatchPendingFocusMachine.Event,
        times: Int
    ) -> WatchPendingFocus {
        var record = start
        for _ in 0..<times {
            record = WatchPendingFocusMachine.reduce(record, event, now: pushedAt).record ?? record
        }
        return record
    }

    private func fetching() -> WatchPendingFocus {
        let step = WatchPendingFocusMachine.reduce(
            nil,
            .receive(eventId: eventId, recipient: pubkey, at: pushedAt, keysLoaded: true),
            now: pushedAt
        )
        return step.record!
    }

    private func screen(
        pairingNeeded: Bool = false,
        hasLoadedIdentities: Bool = true,
        hasCompletedRefresh: Bool = true,
        itemCount: Int = 0,
        outcomeNote: String? = nil,
        focus: WatchPendingFocusFace
    ) -> WatchRootScreen {
        WatchRootRouting.screen(
            pairingNeeded: pairingNeeded,
            hasLoadedIdentities: hasLoadedIdentities,
            hasCompletedRefresh: hasCompletedRefresh,
            itemCount: itemCount,
            outcomeNote: outcomeNote,
            faceNotice: nil,
            focus: focus
        )
    }

    private func makeDefaults() -> UserDefaults {
        let name = "WatchPendingFocusTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

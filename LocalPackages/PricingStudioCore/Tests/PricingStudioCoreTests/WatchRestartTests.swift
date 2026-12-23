import XCTest
@testable import PricingStudioCore

/// Restart drops in-memory Grant Proxy state and still cannot send inside
/// the traffic-guard floor. The register success window from the polling
/// fix stays closed across the reset.
final class WatchRestartTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testClearedMemoryDropsTheFaceTheQueueAndRememberedDecisions() {
        let before = WatchSessionMemory(
            itemCount: 2,
            faceNotice: "Couldn't reach Tollbooth DPYC. Your Watch will try again.",
            outcomeNote: "Granted for 2 hours.",
            submittingEventId: "event-1",
            resolvedEventIds: ["event-1", "event-2"],
            identityCount: 3,
            hasLoadedIdentities: true,
            hasCompletedRefresh: true,
            pairingNeeded: false,
            skippedInvalidCount: 1,
            decisionEpoch: 4
        )
        let after = before.cleared()
        XCTAssertEqual(after.itemCount, 0)
        XCTAssertNil(after.faceNotice)
        XCTAssertNil(after.outcomeNote)
        XCTAssertNil(after.submittingEventId)
        XCTAssertEqual(after.resolvedEventIds, [])
        XCTAssertEqual(after.identityCount, 0)
        XCTAssertFalse(after.hasLoadedIdentities)
        XCTAssertFalse(after.hasCompletedRefresh)
        XCTAssertFalse(after.pairingNeeded)
        XCTAssertEqual(
            WatchRootRouting.screen(
                pairingNeeded: after.pairingNeeded,
                hasLoadedIdentities: after.hasLoadedIdentities,
                hasCompletedRefresh: after.hasCompletedRefresh,
                itemCount: after.itemCount,
                outcomeNote: after.outcomeNote,
                faceNotice: after.faceNotice
            ),
            .loading
        )
        XCTAssertEqual(after.skippedInvalidCount, 0)
        XCTAssertEqual(after.decisionEpoch, 5)
    }

    func testRestartCancelsTheInFlightPollAndDoesNotSendInsideTheFloor() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let hold = Hold()
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])
        let memory = WatchSessionMemory(
            itemCount: 1,
            faceNotice: "Something went wrong. Your Watch will try again.",
            outcomeNote: "Declined.",
            submittingEventId: nil,
            resolvedEventIds: ["event"],
            identityCount: 1,
            hasLoadedIdentities: true,
            hasCompletedRefresh: true,
            pairingNeeded: false,
            skippedInvalidCount: 0,
            decisionEpoch: 2
        )

        let leader = Task {
            await guard_.runPending {
                counter.increment()
                await withTaskCancellationHandler {
                    await hold.wait()
                } onCancel: {
                    hold.release()
                }
                return report
            }
        }
        guard await waitUntil({ counter.value >= 1 }) else {
            hold.release()
            return XCTFail("the in-flight poll did not start")
        }

        await guard_.cancelInFlight()
        let cleared = memory.cleared()
        let cancelled = await waitUntil { hold.isReleased }
        if !cancelled {
            hold.release()
            return XCTFail("cancelInFlight did not cancel the in-flight poll")
        }
        guard case .performed = await leader.value else {
            return XCTFail("the poll Restart cancelled is the one that was already running")
        }

        let immediate = await guard_.runPending {
            counter.increment()
            return report
        }
        guard case .suppressed = immediate else {
            return XCTFail("Restart must not send another GET /pending inside the floor, got \(immediate)")
        }
        XCTAssertEqual(counter.value, 1)
        XCTAssertNil(cleared.faceNotice)
        XCTAssertNil(cleared.outcomeNote)
        XCTAssertEqual(cleared.itemCount, 0)
        XCTAssertEqual(cleared.resolvedEventIds, [])
        XCTAssertEqual(cleared.decisionEpoch, 3)

        clock.advance(by: CourierBridgeDoctrine.minimumPendingSpacing + 0.2)
        let afterFloor = await guard_.runPending {
            counter.increment()
            return report
        }
        guard case .performed = afterFloor else {
            return XCTFail("once the floor has passed, Restart's refresh may send once, got \(afterFloor)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testRestartReregisterRespectsTheSuccessWindow() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let ok = WatchApprovalRoster.RegistrationReport(registeredNpubs: ["npub"], failed: [])

        let first = await guard_.runRegister(key: "token") {
            counter.increment()
            return ok
        }
        guard case .performed = first else {
            return XCTFail("the first registration should send, got \(first)")
        }

        await guard_.cancelInFlight()
        let duringWindow = await guard_.runRegister(key: "token") {
            counter.increment()
            return ok
        }
        guard case .suppressed = duringWindow else {
            return XCTFail("Restart must not POST /register again inside the success window, got \(duringWindow)")
        }
        XCTAssertEqual(counter.value, 1)

        clock.advance(by: CourierBridgeDoctrine.minimumPendingSpacing + 0.2)
        let afterPendingFloor = await guard_.runRegister(key: "token") {
            counter.increment()
            return ok
        }
        guard case .suppressed = afterPendingFloor else {
            return XCTFail("the pending floor is not the register success window, got \(afterPendingFloor)")
        }
        XCTAssertEqual(counter.value, 1)

        clock.advance(by: CourierBridgeDoctrine.minimumRegisterSpacing)
        let afterWindow = await guard_.runRegister(key: "token") {
            counter.increment()
            return ok
        }
        guard case .performed = afterWindow else {
            return XCTFail("after the success window one registration may send, got \(afterWindow)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testCancelInFlightDoesNotResetTransportBackoff() async {
        let origin = start
        let guard_ = WatchTrafficGuard(now: { origin })
        let first = await guard_.notePendingTransportFailure()
        await guard_.cancelInFlight()
        let second = await guard_.notePendingTransportFailure()
        XCTAssertEqual(first, 5)
        XCTAssertEqual(second, 10)
        let registerFirst = await guard_.noteRegisterTransportFailure()
        await guard_.cancelInFlight()
        let registerSecond = await guard_.noteRegisterTransportFailure()
        XCTAssertEqual(registerFirst, 5)
        XCTAssertEqual(registerSecond, 10)
    }

    func testRestartFollowUpWaitsForTheGuardInsteadOfSendingNow() {
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])
        XCTAssertEqual(
            WatchRestartScheduling.followUp(
                WatchCadenceOutcome.performed(report),
                ifSharedWait: CourierBridgeDoctrine.minimumPendingSpacing
            ),
            .none
        )
        let suppressed = WatchCadenceOutcome<WatchApprovalRoster.PollReport>.suppressed(retryAfter: 3.5)
        XCTAssertEqual(
            WatchRestartScheduling.followUp(
                suppressed,
                ifSharedWait: CourierBridgeDoctrine.minimumPendingSpacing
            ),
            .retryAfter(3.5)
        )
        XCTAssertEqual(
            WatchRestartScheduling.followUp(
                .shared(report),
                ifSharedWait: CourierBridgeDoctrine.minimumRegisterSpacing
            ),
            .retryAfter(CourierBridgeDoctrine.minimumRegisterSpacing)
        )
    }
}

private func waitUntil(_ ready: () async -> Bool) async -> Bool {
    for _ in 0..<20_000 {
        if await ready() { return true }
        await Task.yield()
    }
    return false
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date

    init(_ instant: Date) {
        self.instant = instant
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return instant
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        instant.addTimeInterval(seconds)
        lock.unlock()
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class Hold: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isReleased: Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if open {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        open = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending {
            continuation.resume()
        }
    }
}

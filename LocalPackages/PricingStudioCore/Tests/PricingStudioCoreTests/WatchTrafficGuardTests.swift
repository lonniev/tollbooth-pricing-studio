import XCTest
@testable import PricingStudioCore

/// Proves the Watch cannot hammer `GET /pending` or `POST /register` when
/// lifecycle, view, and wake triggers fire together or back to back.
final class WatchTrafficGuardTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testConcurrentPendingCallsShareOneFlight() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let hold = Hold()
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])

        let leader = Task {
            await guard_.runPending {
                counter.increment()
                await hold.wait()
                return report
            }
        }
        guard await waitUntil({ counter.value >= 1 }) else {
            hold.release()
            return XCTFail("the in-flight poll did not start")
        }
        let joiner = Task {
            await guard_.runPending {
                counter.increment()
                await hold.wait()
                return report
            }
        }
        guard await waitUntil({ await guard_.enteredPendingCount() >= 2 }) else {
            hold.release()
            return XCTFail("the second refresh did not join the in-flight poll")
        }
        hold.release()

        let first = await leader.value
        let second = await joiner.value
        guard case .performed = first else {
            return XCTFail("the leader must be the only caller that starts work, got \(first)")
        }
        guard case .shared = second else {
            return XCTFail("the overlapping call must share the in-flight poll, got \(second)")
        }
        XCTAssertEqual(counter.value, 1)
    }

    func testRapidPendingCallsCannotBurst() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])

        for _ in 0..<30 {
            _ = await guard_.runPending {
                counter.increment()
                return report
            }
        }
        XCTAssertEqual(counter.value, 1, "thirty back-to-back refreshes are one GET /pending wave")

        clock.advance(by: 4.5)
        _ = await guard_.runPending {
            counter.increment()
            return report
        }
        XCTAssertEqual(counter.value, 1, "inside the floor, another refresh still sends nothing")

        clock.advance(by: 1)
        let again = await guard_.runPending {
            counter.increment()
            return report
        }
        guard case .performed = again else {
            return XCTFail("once the floor has passed, one new poll is allowed, got \(again)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testPreemptingTheRosterFetchesInsideTheFloor() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let hold = Hold()
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])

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
            return XCTFail("the roster pass did not start")
        }
        let tapped = await guard_.runPending(preemptRoster: true, bypassFloor: true) {
            counter.increment()
            return report
        }
        guard case .performed = await leader.value else {
            return XCTFail("the cancelled roster pass must finish")
        }
        guard case .performed = tapped else {
            return XCTFail("the tap must perform its own GET, not share the resumed roster, got \(tapped)")
        }
        XCTAssertEqual(counter.value, 2, "the recipient fetch is a new call, not the roster's")

        let third = await guard_.runPending {
            counter.increment()
            return report
        }
        guard case .suppressed = third else {
            return XCTFail("preempt does not open the floor for the next caller, got \(third)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testATapWithNoInFlightRosterStillBypassesTheFloorOnce() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])
        _ = await guard_.runPending {
            counter.increment()
            return report
        }
        let tapped = await guard_.runPending(preemptRoster: true, bypassFloor: true) {
            counter.increment()
            return report
        }
        guard case .performed = tapped else {
            return XCTFail("a tap inside the floor still fetches the recipient, got \(tapped)")
        }
        XCTAssertEqual(counter.value, 2)
        let next = await guard_.runPending {
            counter.increment()
            return report
        }
        guard case .suppressed = next else {
            return XCTFail("only the tap skips the floor, got \(next)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testConcurrentRegisterCallsOfTheSameTokenShareOneFlight() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let hold = Hold()
        let report = WatchApprovalRoster.RegistrationReport(registeredNpubs: ["npub"], failed: [])

        let leader = Task {
            await guard_.runRegister(key: "token") {
                counter.increment()
                await hold.wait()
                return report
            }
        }
        guard await waitUntil({ counter.value >= 1 }) else {
            hold.release()
            return XCTFail("the in-flight registration did not start")
        }
        let joiner = Task {
            await guard_.runRegister(key: "token") {
                counter.increment()
                await hold.wait()
                return report
            }
        }
        guard await waitUntil({ await guard_.enteredRegisterCount() >= 2 }) else {
            hold.release()
            return XCTFail("the second registration did not join the in-flight post")
        }
        hold.release()

        guard case .performed = await leader.value else {
            return XCTFail("expected the leader to perform the register")
        }
        guard case .shared = await joiner.value else {
            return XCTFail("expected the overlapping register to share the in-flight post")
        }
        XCTAssertEqual(counter.value, 1)
    }

    func testSameTokenIsNotRegisteredAgainInsideTheSuccessWindow() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let ok = WatchApprovalRoster.RegistrationReport(registeredNpubs: ["npub"], failed: [])

        for _ in 0..<20 {
            _ = await guard_.runRegister(key: "token") {
                counter.increment()
                return ok
            }
        }
        XCTAssertEqual(counter.value, 1)

        clock.advance(by: CourierBridgeDoctrine.minimumPendingSpacing + 0.2)
        _ = await guard_.runRegister(key: "token") {
            counter.increment()
            return ok
        }
        XCTAssertEqual(
            counter.value,
            1,
            "the same token stays registered through the short floor; the success window is longer"
        )

        clock.advance(by: CourierBridgeDoctrine.minimumRegisterSpacing)
        let again = await guard_.runRegister(key: "token") {
            counter.increment()
            return ok
        }
        guard case .performed = again else {
            return XCTFail("after the success window the token may register once more, got \(again)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testADifferentTokenMayRegisterOnceTheFloorPasses() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let ok = WatchApprovalRoster.RegistrationReport(registeredNpubs: ["npub"], failed: [])

        _ = await guard_.runRegister(key: "token-a") {
            counter.increment()
            return ok
        }
        clock.advance(by: CourierBridgeDoctrine.minimumPendingSpacing + 0.2)
        let rotated = await guard_.runRegister(key: "token-b") {
            counter.increment()
            return ok
        }
        guard case .performed = rotated else {
            return XCTFail("a new device token is not the success-window dedup, got \(rotated)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testAFailedRegisterRetriesAfterTheFloorNotImmediately() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let counter = CallCounter()
        let failed = WatchApprovalRoster.RegistrationReport(
            registeredNpubs: [],
            failed: [
                WatchApprovalRoster.IdentityFailure(
                    npub: "npub",
                    message: "The Internet connection appears to be offline.",
                    kind: .transient
                ),
            ]
        )

        _ = await guard_.runRegister(key: "token") {
            counter.increment()
            return failed
        }
        _ = await guard_.runRegister(key: "token") {
            counter.increment()
            return failed
        }
        XCTAssertEqual(counter.value, 1)

        let delay = await guard_.noteRegisterTransportFailure()
        XCTAssertEqual(delay, CourierBridgeDoctrine.minimumPendingSpacing)

        clock.advance(by: CourierBridgeDoctrine.minimumPendingSpacing + 0.2)
        let retry = await guard_.runRegister(key: "token") {
            counter.increment()
            return failed
        }
        guard case .performed = retry else {
            return XCTFail("after the floor the failed token may try once more, got \(retry)")
        }
        XCTAssertEqual(counter.value, 2)
    }

    func testTransportBackoffIsExponentialAndThenStops() async {
        let origin = start
        let guard_ = WatchTrafficGuard(now: { origin })
        var delays: [TimeInterval?] = []
        for _ in 0..<5 {
            delays.append(await guard_.notePendingTransportFailure())
        }
        XCTAssertEqual(delays, [5, 10, 20, 30, nil])
        for delay in delays.compactMap({ $0 }) {
            XCTAssertGreaterThanOrEqual(delay, CourierBridgeDoctrine.minimumPendingSpacing)
        }
        await guard_.resetPendingBackoff()
        let again = await guard_.notePendingTransportFailure()
        XCTAssertEqual(again, 5)
    }

    func testPendingRetryWaitIsNeverShorterThanTheFloor() async {
        let clock = ManualClock(start)
        let guard_ = WatchTrafficGuard(now: { clock.now })
        let report = WatchApprovalRoster.PollReport(batches: [], failed: [])
        _ = await guard_.runPending { report }
        clock.advance(by: 1)
        let delay = await guard_.notePendingTransportFailure()
        XCTAssertGreaterThanOrEqual(delay ?? 0, CourierBridgeDoctrine.minimumPendingSpacing - 1)
        XCTAssertGreaterThanOrEqual(delay ?? 0, 4)
        let suppressed = await guard_.runPending { report }
        guard case .suppressed(let retryAfter) = suppressed else {
            return XCTFail("a retry that has not waited must not send, got \(suppressed)")
        }
        XCTAssertGreaterThan(retryAfter, 0)
    }
}

/// Yields until `ready` or the caller has given the scheduler a long turn.
/// A stuck gate should fail the test, not hang the run.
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

import Foundation

/// How far apart the Watch may call tollbooth-watchifier.
///
/// The numbers that stop a burst live on `CourierBridgeDoctrine`. This policy
/// adds the bounded backoff on top of that floor. A retry is never shorter
/// than the floor, so a scheduled retry cannot sneak under the guard.
public struct WatchTrafficPolicy: Equatable, Sendable {
    public var minimumPendingInterval: TimeInterval
    public var minimumRegisterInterval: TimeInterval
    public var foregroundInterval: TimeInterval
    public var backoffBase: TimeInterval
    public var backoffCap: TimeInterval
    public var maxTransportAttempts: Int

    public init(
        minimumPendingInterval: TimeInterval,
        minimumRegisterInterval: TimeInterval,
        foregroundInterval: TimeInterval,
        backoffBase: TimeInterval,
        backoffCap: TimeInterval,
        maxTransportAttempts: Int
    ) {
        self.minimumPendingInterval = minimumPendingInterval
        self.minimumRegisterInterval = minimumRegisterInterval
        self.foregroundInterval = foregroundInterval
        self.backoffBase = backoffBase
        self.backoffCap = backoffCap
        self.maxTransportAttempts = maxTransportAttempts
    }

    public static let standard = WatchTrafficPolicy(
        minimumPendingInterval: CourierBridgeDoctrine.minimumPendingSpacing,
        minimumRegisterInterval: CourierBridgeDoctrine.minimumRegisterSpacing,
        foregroundInterval: CourierBridgeDoctrine.foregroundPendingSpacing,
        backoffBase: CourierBridgeDoctrine.minimumPendingSpacing,
        backoffCap: 30,
        maxTransportAttempts: 4
    )

    /// Delay before another try after `attempt` consecutive transport failures.
    /// Attempt 1 waits `backoffBase`, then the wait doubles, then it stops
    /// at `backoffCap`. Nil once `maxTransportAttempts` is passed: the
    /// foreground cadence is the only poll after that.
    public func retryDelay(afterAttempt attempt: Int) -> TimeInterval? {
        guard attempt >= 1, attempt <= maxTransportAttempts else { return nil }
        var delay = backoffBase
        var step = 1
        while step < attempt {
            delay *= 2
            step += 1
        }
        return min(backoffCap, delay)
    }
}

/// Result of asking the guard to run one Watchifier call.
public enum WatchCadenceOutcome<Value: Sendable>: Sendable {
    /// This caller started the work and owns the result.
    case performed(Value)
    /// Another caller was already in flight. This is that same result.
    case shared(Value)
    /// The minimum gap has not elapsed. Nothing was sent.
    case suppressed(retryAfter: TimeInterval)
}

extension WatchCadenceOutcome: Equatable where Value: Equatable {}

/// Single-flight gate for every Watchifier call.
///
/// The Watch learns that it is active from more than one place: the Grant
/// Proxy `.task`, `applicationDidBecomeActive`, and a push. Each one used to
/// start its own poll, and each poll wrote published state, which on watchOS
/// made the scene resign and become active again. The in-flight `URLSession`
/// was cancelled and the next poll started at once.
///
/// `GET /pending` and `POST /register` each still share one in-flight task of
/// their own kind. They also share one wire with each other and with
/// `runExclusive` (publish): a register pass and a pending pass do not run
/// at the same time, and a publish does not join either. The tasks are
/// detached, so cancelling the caller's SwiftUI task does not cancel the
/// request Watchifier is already answering. `cancelInFlight` is the explicit
/// stop Restart uses; it does not clear the spacing clocks or the backoff
/// streaks. A finished pending call will not start another until the
/// doctrine gap has elapsed. Registration of the same device token after a
/// success waits the longer register gap.
public actor WatchTrafficGuard {
    /// A sleep that returns a hair early must not be treated as a burst,
    /// and it must not be treated as a reason to spin.
    private static let spacingTolerance: TimeInterval = 0.05

    private let now: @Sendable () -> Date
    private let policy: WatchTrafficPolicy

    private var pendingFlight: Task<WatchApprovalRoster.PollReport, Never>?
    private var lastPendingFinished: Date?
    private var pendingTransientStreak = 0
    private var pendingArrivals = 0

    private var registerFlight: Task<WatchApprovalRoster.RegistrationReport, Never>?
    private var exclusiveBusy = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastRegisterFinished: Date?
    private var lastRegisterKey: String?
    private var lastRegisterSucceeded = false
    private var registerTransientStreak = 0
    private var registerArrivals = 0

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        policy: WatchTrafficPolicy = .standard
    ) {
        self.now = now
        self.policy = policy
    }

    /// `GET /pending` for every identity, once.
    ///
    /// Overlapping callers await the same detached task. A call that arrives
    /// after that task finishes, and before `minimumPendingInterval`, does
    /// not start another.
    ///
    /// `preemptRoster` cancels that in-flight roster pass and waits until it
    /// has left the wire. The caller then starts its own `GET /pending`.
    /// A push tap uses this so the recipient is not queued behind the pass
    /// watchOS just resumed. `bypassFloor` lets that one call start inside
    /// the anti-burst gap. The call after it is suppressed again.
    /// `cancelInFlight` does not bypass the floor: Restart still waits.
    public func runPending(
        preemptRoster: Bool = false,
        bypassFloor: Bool = false,
        _ operation: @escaping @Sendable () async -> WatchApprovalRoster.PollReport
    ) async -> WatchCadenceOutcome<WatchApprovalRoster.PollReport> {
        pendingArrivals += 1
        var skipFloor = bypassFloor
        if preemptRoster, pendingFlight != nil {
            pendingFlight?.cancel()
            skipFloor = true
            while pendingFlight != nil {
                await waitForIdleWire()
            }
        }
        while true {
            if let flight = pendingFlight {
                let value = await flight.value
                return .shared(value)
            }
            if registerFlight != nil || exclusiveBusy {
                await waitForIdleWire()
                continue
            }
            let current = now()
            if !skipFloor, let retryAfter = spacingBlocks(policy.minimumPendingInterval, since: lastPendingFinished, at: current) {
                return .suppressed(retryAfter: retryAfter)
            }
            skipFloor = false
            let task = Task.detached { await operation() }
            pendingFlight = task
            let value = await task.value
            pendingFlight = nil
            lastPendingFinished = now()
            wakeIdleWaiters()
            return .performed(value)
        }
    }

    /// `POST /register` for one device token, once.
    ///
    /// The same token will not be posted again inside `minimumRegisterInterval`
    /// after a success. Any two attempts, including a failure and the next
    /// try, are at least `minimumPendingInterval` apart. A call that arrives
    /// while a post is in flight shares that post instead of starting another.
    /// A different token can post once the floor has passed.
    public func runRegister(
        key: String,
        _ operation: @escaping @Sendable () async -> WatchApprovalRoster.RegistrationReport
    ) async -> WatchCadenceOutcome<WatchApprovalRoster.RegistrationReport> {
        registerArrivals += 1
        while true {
            if let flight = registerFlight {
                let value = await flight.value
                return .shared(value)
            }
            if pendingFlight != nil || exclusiveBusy {
                await waitForIdleWire()
                continue
            }
            let current = now()
            if let retryAfter = registerBlock(key: key, at: current) {
                return .suppressed(retryAfter: retryAfter)
            }
            let task = Task.detached { await operation() }
            registerFlight = task
            let value = await task.value
            registerFlight = nil
            lastRegisterFinished = now()
            lastRegisterKey = key
            if !value.registeredNpubs.isEmpty {
                lastRegisterSucceeded = true
                registerTransientStreak = 0
            } else {
                lastRegisterSucceeded = false
            }
            wakeIdleWaiters()
            return .performed(value)
        }
    }

    /// One Watchifier call that is neither a pending pass nor a register pass.
    ///
    /// Publish uses this. It waits until the wire is free, then holds it for
    /// the duration of `operation`, so it cannot overlap a roster pass.
    public func runExclusive<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        while pendingFlight != nil || registerFlight != nil || exclusiveBusy {
            await waitForIdleWire()
        }
        exclusiveBusy = true
        defer {
            exclusiveBusy = false
            wakeIdleWaiters()
        }
        return try await operation()
    }

    /// The wait before another pending try. Nil when the fast retries are
    /// used up. The wait is never shorter than the pending floor.
    public func notePendingTransportFailure() -> TimeInterval? {
        pendingTransientStreak += 1
        return backoffDelay(attempt: pendingTransientStreak, since: lastPendingFinished, floor: policy.minimumPendingInterval)
    }

    public func resetPendingBackoff() {
        pendingTransientStreak = 0
    }

    /// The wait before another registration try. Nil when the fast retries
    /// are used up.
    public func noteRegisterTransportFailure() -> TimeInterval? {
        registerTransientStreak += 1
        return backoffDelay(attempt: registerTransientStreak, since: lastRegisterFinished, floor: policy.minimumPendingInterval)
    }

    public func resetRegisterBackoff() {
        registerTransientStreak = 0
    }

    /// Cancel `GET /pending` and `POST /register` work that has not finished.
    ///
    /// Spacing clocks and backoff streaks stay. The in-flight call ends as
    /// cancelled when it observes the cancellation, then the clock records
    /// that finish the same way it records any other finish. The next ask
    /// inside the floor is suppressed. Restart uses this so a stuck call can
    /// end without opening a hole in the guard.
    public func cancelInFlight() {
        pendingFlight?.cancel()
        registerFlight?.cancel()
    }

    /// Park until the current pass or exclusive call releases the wire.
    /// The check and the park are one turn on this actor, so a release that
    /// happens before we park cannot be missed.
    private func waitForIdleWire() async {
        if pendingFlight == nil && registerFlight == nil && !exclusiveBusy { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            idleWaiters.append(continuation)
        }
    }

    private func wakeIdleWaiters() {
        let waiting = idleWaiters
        idleWaiters.removeAll()
        for continuation in waiting {
            continuation.resume()
        }
    }

    func enteredPendingCount() -> Int { pendingArrivals }

    func enteredRegisterCount() -> Int { registerArrivals }

    private func backoffDelay(attempt: Int, since last: Date?, floor: TimeInterval) -> TimeInterval? {
        guard let backoff = policy.retryDelay(afterAttempt: attempt) else { return nil }
        let remaining = spacingBlocks(floor, since: last, at: now()) ?? 0
        return max(backoff, remaining)
    }

    /// Nil when a new attempt is allowed. Otherwise the time left in the gap.
    private func spacingBlocks(_ interval: TimeInterval, since last: Date?, at time: Date) -> TimeInterval? {
        guard let last else { return nil }
        let remaining = interval - time.timeIntervalSince(last)
        guard remaining > Self.spacingTolerance else { return nil }
        return remaining
    }

    private func registerBlock(key: String, at time: Date) -> TimeInterval? {
        let floor = spacingBlocks(policy.minimumPendingInterval, since: lastRegisterFinished, at: time)
        let success: TimeInterval?
        if lastRegisterSucceeded, lastRegisterKey == key {
            success = spacingBlocks(policy.minimumRegisterInterval, since: lastRegisterFinished, at: time)
        } else {
            success = nil
        }
        switch (floor, success) {
        case let (left?, right?):
            return max(left, right)
        case let (left?, nil):
            return left
        case let (nil, right?):
            return right
        case (nil, nil):
            return nil
        }
    }
}

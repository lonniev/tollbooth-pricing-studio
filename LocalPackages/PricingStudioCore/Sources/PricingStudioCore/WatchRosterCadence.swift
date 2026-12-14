import Foundation

/// Keys a roster pass has already fetched.
///
/// A pass that stops in the middle keeps this set. The next pass fetches
/// `remaining` in saved order, so it does not start over at the first key and
/// it does not skip the key that was in flight when the pass stopped.
public struct WatchRosterCoverage: Equatable, Sendable {
    public private(set) var order: [String]
    public private(set) var covered: Set<String>

    public init(order: [String] = [], covered: Set<String> = []) {
        self.order = order
        self.covered = covered.intersection(order)
    }

    /// Nothing covered yet, including a center that has not walked keys.
    /// The next decision is a full pass, not a resume of an empty list.
    public var isComplete: Bool {
        order.allSatisfy { covered.contains($0) }
    }

    /// Unfetched keys, in saved order. The interrupted key is first.
    public var remaining: [String] {
        order.filter { !covered.contains($0) }
    }

    public mutating func reset(order newOrder: [String]) {
        order = newOrder
        covered = []
    }

    /// Drop keys that left the roster. Keys already fetched stay fetched.
    public mutating func rebase(order newOrder: [String]) {
        order = newOrder
        covered = covered.intersection(newOrder)
    }

    public mutating func noteCovered(_ npub: String) {
        guard order.contains(npub) else { return }
        covered.insert(npub)
    }
}

/// What the open face should do with the roster right now.
///
/// The 20-second foreground loop, `applicationDidBecomeActive`, and a wake
/// all ask this. One answer, so those triggers cannot each start a full pass.
public enum WatchRosterAction: Equatable, Sendable {
    /// Every key, from the top. The previous full pass finished, and the
    /// foreground interval has elapsed.
    case startFullPass
    /// The keys a partial pass did not fetch, in saved order.
    case resumeRemaining
    /// A pass is already in flight. Do not start another.
    case shareInFlight
    /// An approval is on screen. Do not poll.
    case pausedForApproval
    /// Try again after this many seconds. Not a new pass.
    case wait(TimeInterval)
}

/// When the Watch may walk the roster.
///
/// Full passes are at least `foregroundPendingSpacing` apart, measured from
/// when the previous full pass finished. A partial pass resumes after the
/// anti-burst floor, not from the top and not after another full interval.
/// Grant and Decline hold the roster for that same foreground interval.
public struct WatchRosterCadence: Equatable, Sendable {
    public static var fullPassInterval: TimeInterval { CourierBridgeDoctrine.foregroundPendingSpacing }
    public static var decisionCooldown: TimeInterval { CourierBridgeDoctrine.foregroundPendingSpacing }
    public static var burstFloor: TimeInterval { CourierBridgeDoctrine.minimumPendingSpacing }

    /// A sleep that returns a hair early must not start another pass.
    private static let tolerance: TimeInterval = 0.05

    public var lastFullPassFinishedAt: Date?
    public var lastWireFinishedAt: Date?
    public var coverageComplete: Bool
    public var inFlight: Bool
    public var approvalOnScreen: Bool
    public var decidedAt: Date?

    public init(
        lastFullPassFinishedAt: Date? = nil,
        lastWireFinishedAt: Date? = nil,
        coverageComplete: Bool = true,
        inFlight: Bool = false,
        approvalOnScreen: Bool = false,
        decidedAt: Date? = nil
    ) {
        self.lastFullPassFinishedAt = lastFullPassFinishedAt
        self.lastWireFinishedAt = lastWireFinishedAt
        self.coverageComplete = coverageComplete
        self.inFlight = inFlight
        self.approvalOnScreen = approvalOnScreen
        self.decidedAt = decidedAt
    }

    public func action(now: Date) -> WatchRosterAction {
        if approvalOnScreen { return .pausedForApproval }
        if let decidedAt, let remaining = remaining(Self.decisionCooldown, since: decidedAt, now: now) {
            return .wait(remaining)
        }
        if inFlight { return .shareInFlight }
        if !coverageComplete {
            if let finished = lastWireFinishedAt,
               let remaining = remaining(Self.burstFloor, since: finished, now: now) {
                return .wait(remaining)
            }
            return .resumeRemaining
        }
        if let finished = lastFullPassFinishedAt,
           let remaining = remaining(Self.fullPassInterval, since: finished, now: now) {
            return .wait(remaining)
        }
        return .startFullPass
    }

    private func remaining(_ interval: TimeInterval, since start: Date, now: Date) -> TimeInterval? {
        let left = interval - now.timeIntervalSince(start)
        guard left > Self.tolerance else { return nil }
        return left
    }
}

/// What a push tap does with the wire.
public enum WatchPushWire: Equatable, Sendable {
    /// Cancel the in-flight roster, then one `GET /pending` for the recipient.
    case focusedFetch
    /// The push named no recipient. The roster rules apply.
    case roster
}

/// Decisions the Watch center applies on a tap and when a batch holds the
/// pushed event. Host-free, so the timing tests do not need a watch.
public enum WatchApprovalTiming {

    /// A tap that names a recipient does not walk the roster and does not
    /// resume the pass that was already in flight.
    public static func onPushTap(hasRecipient: Bool) -> WatchPushWire {
        hasRecipient ? .focusedFetch : .roster
    }

    /// The roster pass stops once that event is on the face. It does not
    /// fetch the identities after the one that held it.
    public static let stopRosterWhenEventFound = true

    /// The next roster walk after the approval. Covered keys, including the
    /// recipient when the focused fetch already asked for it, are not repeated.
    public static func resumeOrder(roster: [String], covered: Set<String>) -> [String] {
        WatchRosterCoverage(order: roster, covered: covered).remaining
    }
}

/// Bumped when a push tap must stop the roster before the main-actor hop.
///
/// The suspended pass is a detached task. It can issue the next `GET /pending`
/// as soon as the process resumes, which is before `openFromNotification`
/// runs. The notification callback bumps this first, synchronously, and the
/// pass checks it before starting another identity.
public final class WatchPassInterrupt: @unchecked Sendable {
    public static let shared = WatchPassInterrupt()

    private let lock = NSLock()
    private var token = 0

    public init() {}

    public func cancelRosterPass() {
        lock.lock()
        token += 1
        lock.unlock()
    }

    func value() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return token
    }
}

/// Stop a roster pass after the batch that held the pushed event.
public final class WatchRosterHalt: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    public init() {}

    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}

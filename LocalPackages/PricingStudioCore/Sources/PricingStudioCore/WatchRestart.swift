import Foundation

/// In-memory Grant Proxy state that a force-quit drops and Restart clears.
///
/// Left out on purpose, because a force-quit does not drop them either, or
/// because dropping them would bypass the traffic guard: Keychain identities,
/// UserDefaults relays and Watchifier preferences, and `WatchTrafficGuard`'s
/// spacing clocks and backoff streaks.
public struct WatchSessionMemory: Equatable, Sendable {
    public var itemCount: Int
    public var faceNotice: String?
    public var outcomeNote: String?
    public var submittingEventId: String?
    public var resolvedEventIds: [String]
    public var identityCount: Int
    public var hasLoadedIdentities: Bool
    /// True only after a `GET /pending` pass that is allowed to speak has
    /// heard back. Restart clears it so the face checks again instead of
    /// saying All Clear with an empty queue. A pass that started before a
    /// push, or that spanned a suspension, must not set it. The push itself
    /// is not in this struct: `WatchPendingFocus` is persisted, and Restart
    /// keeps an unresolved record.
    public var hasCompletedRefresh: Bool
    public var pairingNeeded: Bool
    public var skippedInvalidCount: Int
    public var decisionEpoch: Int

    public init(
        itemCount: Int,
        faceNotice: String?,
        outcomeNote: String?,
        submittingEventId: String?,
        resolvedEventIds: [String],
        identityCount: Int,
        hasLoadedIdentities: Bool,
        hasCompletedRefresh: Bool,
        pairingNeeded: Bool,
        skippedInvalidCount: Int,
        decisionEpoch: Int
    ) {
        self.itemCount = itemCount
        self.faceNotice = faceNotice
        self.outcomeNote = outcomeNote
        self.submittingEventId = submittingEventId
        self.resolvedEventIds = resolvedEventIds
        self.identityCount = identityCount
        self.hasLoadedIdentities = hasLoadedIdentities
        self.hasCompletedRefresh = hasCompletedRefresh
        self.pairingNeeded = pairingNeeded
        self.skippedInvalidCount = skippedInvalidCount
        self.decisionEpoch = decisionEpoch
    }

    /// The clean slate. The epoch moves so a poll already in flight cannot
    /// paint its result back onto this slate.
    public func cleared() -> WatchSessionMemory {
        WatchSessionMemory(
            itemCount: 0,
            faceNotice: nil,
            outcomeNote: nil,
            submittingEventId: nil,
            resolvedEventIds: [],
            identityCount: 0,
            hasLoadedIdentities: false,
            hasCompletedRefresh: false,
            pairingNeeded: false,
            skippedInvalidCount: 0,
            decisionEpoch: decisionEpoch + 1
        )
    }
}

/// When Restart should ask the guard again after a call it did not start.
public enum WatchRestartFollowUp: Equatable, Sendable {
    /// The guard ran the call. Nothing further to schedule.
    case none
    /// Ask again after this many seconds. The guard still decides whether
    /// that ask sends.
    case retryAfter(TimeInterval)
}

public enum WatchRestartScheduling {
    /// `.performed` needs no follow-up. `.suppressed` waits out the gap the
    /// guard reported. `.shared` waits `ifSharedWait`, the floor for that
    /// kind of call, so Restart does not send beside the call it joined.
    public static func followUp<Value>(
        _ outcome: WatchCadenceOutcome<Value>,
        ifSharedWait floor: TimeInterval
    ) -> WatchRestartFollowUp {
        switch outcome {
        case .performed(_):
            return .none
        case .suppressed(let retryAfter):
            return .retryAfter(max(retryAfter, 0))
        case .shared(_):
            return .retryAfter(max(floor, 0))
        }
    }
}

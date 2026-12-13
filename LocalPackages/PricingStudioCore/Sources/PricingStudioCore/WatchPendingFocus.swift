import Foundation

/// How long tollbooth-watchifier keeps an unresolved pending wrap.
///
/// A push names one gift-wrap id. The wrist may keep asking for that id only
/// while Watchifier still considers it pending. `WatchResolvedEvents` uses the
/// same window so a grant and the push that named it age out together.
public enum WatchifierPending {
    public static let ttl: TimeInterval = 15 * 60
}

/// Why the Watch just buzzed the wrist, and where that request stands.
///
/// Persisted. A cold launch, a suspension, and a roster pass that was already
/// in flight when the push arrived must not be able to forget it. `idle` is
/// the absence of a record; the store does not write it.
public struct WatchPendingFocus: Equatable, Sendable, Codable {
    public enum State: Equatable, Sendable, Codable {
        case idle
        case awaitingKeys
        case fetching(attempt: Int)
        case presented
        case confirmedGone
        case failed

        private enum Kind: String, Codable {
            case idle
            case awaitingKeys
            case fetching
            case presented
            case confirmedGone
            case failed
        }

        private enum CodingKeys: String, CodingKey {
            case kind
            case attempt
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            switch try container.decode(Kind.self, forKey: .kind) {
            case .idle:
                self = .idle
            case .awaitingKeys:
                self = .awaitingKeys
            case .fetching:
                self = .fetching(attempt: try container.decode(Int.self, forKey: .attempt))
            case .presented:
                self = .presented
            case .confirmedGone:
                self = .confirmedGone
            case .failed:
                self = .failed
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .idle:
                try container.encode(Kind.idle, forKey: .kind)
            case .awaitingKeys:
                try container.encode(Kind.awaitingKeys, forKey: .kind)
            case .fetching(let attempt):
                try container.encode(Kind.fetching, forKey: .kind)
                try container.encode(attempt, forKey: .attempt)
            case .presented:
                try container.encode(Kind.presented, forKey: .kind)
            case .confirmedGone:
                try container.encode(Kind.confirmedGone, forKey: .kind)
            case .failed:
                try container.encode(Kind.failed, forKey: .kind)
            }
        }
    }

    public let eventId: String
    public let recipient: String
    public let receivedAt: Date
    /// Counted misses. A cancellation, a shared roster pass, and a spacing
    /// deferral are not attempts.
    public let attempts: Int
    public let state: State

    public init(eventId: String, recipient: String, receivedAt: Date, attempts: Int, state: State) {
        self.eventId = eventId
        self.recipient = recipient
        self.receivedAt = receivedAt
        self.attempts = attempts
        self.state = state
    }

    /// `awaitingKeys` or `fetching`. All Clear is a lie while this is true.
    /// Restart keeps the record and asks again.
    public var isUnresolved: Bool {
        switch state {
        case .awaitingKeys, .fetching:
            return true
        case .idle, .presented, .confirmedGone, .failed:
            return false
        }
    }

    /// Registration takes the one wire. It waits until this request has a face.
    public var defersRegistration: Bool { isUnresolved }

    /// Failed, gone, and still-opening faces are not All Clear. A presented
    /// request is the decision screen once its row is loaded.
    public var blocksAllClear: Bool {
        switch state {
        case .awaitingKeys, .fetching, .confirmedGone, .failed:
            return true
        case .idle, .presented:
            return false
        }
    }

    public func expired(at now: Date, ttl: TimeInterval = WatchifierPending.ttl) -> Bool {
        now.timeIntervalSince(receivedAt) >= ttl
    }

    func replacing(attempts: Int, state: State) -> WatchPendingFocus {
        WatchPendingFocus(
            eventId: eventId,
            recipient: recipient,
            receivedAt: receivedAt,
            attempts: attempts,
            state: state
        )
    }
}

/// What the face should say about the record. Host-free, so the routing tests
/// can require Opening instead of All Clear without a watch.
public enum WatchPendingFocusFace: Equatable, Sendable {
    case none
    case opening
    case presented
    case confirmedGone
    case failed

    public static func resolve(_ record: WatchPendingFocus?, now: Date = Date()) -> WatchPendingFocusFace {
        guard let record, record.state != .idle, !record.expired(at: now) else { return .none }
        switch record.state {
        case .idle:
            return .none
        case .awaitingKeys, .fetching:
            return .opening
        case .presented:
            return .presented
        case .confirmedGone:
            return .confirmedGone
        case .failed:
            return .failed
        }
    }
}

/// Backoff between focused `GET /pending` tries, and how long the gone face stays.
public enum WatchPendingFocusRetry {
    /// Five tries. The fifth miss is the terminal face; it does not wait again.
    public static let maxAttempts = 5
    /// After attempts 1, 2, 3, and 4. The gap doubles and then holds at 30 s.
    public static let backoff: [TimeInterval] = [5, 10, 20, 30]

    public static func delay(afterAttempt attempt: Int) -> TimeInterval? {
        guard attempt >= 1, attempt < maxAttempts, attempt <= backoff.count else { return nil }
        return backoff[attempt - 1]
    }
}

public enum WatchPendingFocusTiming {
    /// Long enough to read the sentence and tap Retry, then the normal face.
    public static let confirmedGoneHold: TimeInterval = 6
}

/// What the center should do after one transition. `nil` means do not schedule
/// another focused fetch.
public enum WatchPendingFocusCommand: Equatable, Sendable {
    case fetchNow
    case fetchAfter(TimeInterval)
}

public struct WatchPendingFocusTransition: Equatable, Sendable {
    public let record: WatchPendingFocus?
    public let command: WatchPendingFocusCommand?

    public init(record: WatchPendingFocus?, command: WatchPendingFocusCommand?) {
        self.record = record
        self.command = command
    }
}

/// The pending-focus state machine. Pure: no Keychain, no `URLSession`, no clock
/// of its own. The caller passes `now`.
public enum WatchPendingFocusMachine {

    public enum Event: Equatable, Sendable {
        case receive(eventId: String, recipient: String, at: Date, keysLoaded: Bool)
        case keysLoaded
        case keysMissing
        case found
        case absent
        case decryptFailed
        case transportFailed
        case cancelled
        case resolved(eventId: String)
        case retry(keysLoaded: Bool)
        case briefElapsed
        case tick(Date)
        case restart(keysLoaded: Bool)
    }

    public static func reduce(
        _ record: WatchPendingFocus?,
        _ event: Event,
        now: Date = Date()
    ) -> WatchPendingFocusTransition {
        let live: WatchPendingFocus? = {
            guard let record, !record.expired(at: now) else { return nil }
            return record
        }()
        switch event {
        case let .receive(eventId, recipient, at, keysLoaded):
            return receive(live, eventId: eventId, recipient: recipient, at: at, keysLoaded: keysLoaded)
        case .keysLoaded:
            return promote(live)
        case .keysMissing:
            return keysMissing(live)
        case .found:
            return found(live)
        case .absent:
            return miss(live, terminal: .confirmedGone)
        case .decryptFailed, .transportFailed:
            return miss(live, terminal: .failed)
        case .cancelled:
            return cancelled(live)
        case let .resolved(eventId):
            return resolved(live, eventId: eventId)
        case let .retry(keysLoaded):
            return retry(live, keysLoaded: keysLoaded)
        case .briefElapsed:
            return briefElapsed(live)
        case .tick:
            return WatchPendingFocusTransition(record: live, command: nil)
        case let .restart(keysLoaded):
            return restart(live, keysLoaded: keysLoaded)
        }
    }

    private static func receive(
        _ record: WatchPendingFocus?,
        eventId: String,
        recipient: String,
        at: Date,
        keysLoaded: Bool
    ) -> WatchPendingFocusTransition {
        guard let eventId = WatchPushPayload.canonicalEventId(eventId) else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        let recipientHex = recipient.filter { !$0.isWhitespace }.lowercased()
        guard !recipientHex.isEmpty else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        if let record, WatchPushPayload.sameEvent(record.eventId, eventId) {
            return sameRequest(record, keysLoaded: keysLoaded)
        }
        return fresh(eventId: eventId, recipient: recipientHex, at: at, keysLoaded: keysLoaded)
    }

    /// A second delivery of the alert already being opened must not reset the
    /// attempt budget or cancel the fetch that is already running.
    private static func sameRequest(
        _ record: WatchPendingFocus,
        keysLoaded: Bool
    ) -> WatchPendingFocusTransition {
        switch record.state {
        case .awaitingKeys where keysLoaded:
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: record.attempts, state: .fetching(attempt: record.attempts + 1)),
                command: .fetchNow
            )
        case .failed, .confirmedGone:
            let next = record.replacing(attempts: 0, state: keysLoaded ? .fetching(attempt: 1) : .awaitingKeys)
            return WatchPendingFocusTransition(record: next, command: keysLoaded ? .fetchNow : nil)
        case .awaitingKeys, .fetching, .presented, .idle:
            return WatchPendingFocusTransition(record: record, command: nil)
        }
    }

    private static func fresh(
        eventId: String,
        recipient: String,
        at: Date,
        keysLoaded: Bool
    ) -> WatchPendingFocusTransition {
        if keysLoaded {
            let record = WatchPendingFocus(
                eventId: eventId,
                recipient: recipient,
                receivedAt: at,
                attempts: 0,
                state: .fetching(attempt: 1)
            )
            return WatchPendingFocusTransition(record: record, command: .fetchNow)
        }
        let record = WatchPendingFocus(
            eventId: eventId,
            recipient: recipient,
            receivedAt: at,
            attempts: 0,
            state: .awaitingKeys
        )
        return WatchPendingFocusTransition(record: record, command: nil)
    }

    private static func promote(_ record: WatchPendingFocus?) -> WatchPendingFocusTransition {
        guard let record, record.state == .awaitingKeys else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        return WatchPendingFocusTransition(
            record: record.replacing(attempts: record.attempts, state: .fetching(attempt: record.attempts + 1)),
            command: .fetchNow
        )
    }

    /// An empty roster must not drop the push. A fetch that cannot sign goes
    /// back to waiting without spending an attempt.
    private static func keysMissing(_ record: WatchPendingFocus?) -> WatchPendingFocusTransition {
        guard let record else {
            return WatchPendingFocusTransition(record: nil, command: nil)
        }
        if case .fetching = record.state {
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: record.attempts, state: .awaitingKeys),
                command: nil
            )
        }
        return WatchPendingFocusTransition(record: record, command: nil)
    }

    private static func found(_ record: WatchPendingFocus?) -> WatchPendingFocusTransition {
        guard let record, record.state != .idle else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        return WatchPendingFocusTransition(
            record: record.replacing(attempts: record.attempts, state: .presented),
            command: nil
        )
    }

    private static func miss(
        _ record: WatchPendingFocus?,
        terminal: WatchPendingFocus.State
    ) -> WatchPendingFocusTransition {
        guard let record, isFetching(record) else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        let attempts = record.attempts + 1
        if attempts >= WatchPendingFocusRetry.maxAttempts {
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: attempts, state: terminal),
                command: nil
            )
        }
        guard let delay = WatchPendingFocusRetry.delay(afterAttempt: attempts) else {
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: attempts, state: terminal),
                command: nil
            )
        }
        return WatchPendingFocusTransition(
            record: record.replacing(attempts: attempts, state: .fetching(attempt: attempts + 1)),
            command: .fetchAfter(delay)
        )
    }

    /// The guard cancelled the call, or Restart did. The try did not happen.
    private static func cancelled(_ record: WatchPendingFocus?) -> WatchPendingFocusTransition {
        guard let record, isFetching(record) else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        return WatchPendingFocusTransition(
            record: record.replacing(attempts: record.attempts, state: .fetching(attempt: record.attempts + 1)),
            command: .fetchNow
        )
    }

    private static func resolved(
        _ record: WatchPendingFocus?,
        eventId: String
    ) -> WatchPendingFocusTransition {
        guard let record, WatchPushPayload.sameEvent(record.eventId, eventId) else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        return WatchPendingFocusTransition(record: nil, command: nil)
    }

    private static func retry(
        _ record: WatchPendingFocus?,
        keysLoaded: Bool
    ) -> WatchPendingFocusTransition {
        guard let record else {
            return WatchPendingFocusTransition(record: nil, command: nil)
        }
        switch record.state {
        case .failed, .confirmedGone:
            break
        case .idle, .awaitingKeys, .fetching, .presented:
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        if keysLoaded {
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: 0, state: .fetching(attempt: 1)),
                command: .fetchNow
            )
        }
        return WatchPendingFocusTransition(
            record: record.replacing(attempts: 0, state: .awaitingKeys),
            command: nil
        )
    }

    private static func briefElapsed(_ record: WatchPendingFocus?) -> WatchPendingFocusTransition {
        guard let record, record.state == .confirmedGone else {
            return WatchPendingFocusTransition(record: record, command: nil)
        }
        return WatchPendingFocusTransition(record: nil, command: nil)
    }

    /// Restart drops the queue and the face. It does not drop an unresolved
    /// record, and it asks for that request again. A presented request lost
    /// its row when the queue was cleared, so it is opened again too.
    private static func restart(
        _ record: WatchPendingFocus?,
        keysLoaded: Bool
    ) -> WatchPendingFocusTransition {
        guard let record else {
            return WatchPendingFocusTransition(record: nil, command: nil)
        }
        switch record.state {
        case .awaitingKeys where keysLoaded:
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: record.attempts, state: .fetching(attempt: record.attempts + 1)),
                command: .fetchNow
            )
        case .awaitingKeys:
            return WatchPendingFocusTransition(record: record, command: nil)
        case .fetching:
            return WatchPendingFocusTransition(record: record, command: .fetchNow)
        case .presented where keysLoaded:
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: record.attempts, state: .fetching(attempt: record.attempts + 1)),
                command: .fetchNow
            )
        case .presented:
            return WatchPendingFocusTransition(
                record: record.replacing(attempts: record.attempts, state: .awaitingKeys),
                command: nil
            )
        case .failed, .confirmedGone, .idle:
            return WatchPendingFocusTransition(record: record.state == .idle ? nil : record, command: nil)
        }
    }

    private static func isFetching(_ record: WatchPendingFocus) -> Bool {
        if case .fetching = record.state { return true }
        return false
    }
}

/// `UserDefaults` for one focus record. `receive` is synchronous and does no
/// async work, so a notification callback can write it before hopping actors.
public enum WatchPendingFocusStore {
    public static let defaultsKey = "watchifier.pendingFocus"

    public static func load(from defaults: UserDefaults = .standard, now: Date = Date()) -> WatchPendingFocus? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        guard let record = try? decoder().decode(WatchPendingFocus.self, from: data) else {
            defaults.removeObject(forKey: defaultsKey)
            return nil
        }
        if record.state == .idle || record.expired(at: now) {
            defaults.removeObject(forKey: defaultsKey)
            return nil
        }
        return record
    }

    public static func save(_ record: WatchPendingFocus?, to defaults: UserDefaults = .standard) {
        guard let record, record.state != .idle else {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        guard let data = try? encoder().encode(record) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    /// Write the push before any `Task`. A second delivery of the same id
    /// keeps the attempt budget already on disk.
    @discardableResult
    public static func receive(
        eventId: String,
        recipient: String,
        at: Date,
        keysLoaded: Bool,
        defaults: UserDefaults = .standard
    ) -> WatchPendingFocus? {
        let current = load(from: defaults, now: at)
        let transition = WatchPendingFocusMachine.reduce(
            current,
            .receive(eventId: eventId, recipient: recipient, at: at, keysLoaded: keysLoaded),
            now: at
        )
        save(transition.record, to: defaults)
        return transition.record
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

/// One roster pass, stamped when its first `GET /pending` is allowed to start.
public struct WatchRosterPass: Equatable, Sendable {
    public let startedAt: Date
    /// `WatchSuspensionTracker.value` at `startedAt`. A later value means the
    /// pass was suspended and its answer is from before that suspension.
    public let suspensionEpoch: Int

    public init(startedAt: Date, suspensionEpoch: Int) {
        self.startedAt = startedAt
        self.suspensionEpoch = suspensionEpoch
    }
}

/// Scene phases the watch reports. The core stays free of SwiftUI.
public enum WatchScenePhase: Equatable, Sendable {
    case active
    case inactive
    case background
}

/// Bumped once each time the app leaves the active scene. Inactive and
/// background are the same departure: watchOS reports both for one suspension.
public struct WatchSuspensionTracker: Equatable, Sendable {
    public private(set) var value: Int
    private var awayFromActive: Bool

    public init(value: Int = 0, awayFromActive: Bool = false) {
        self.value = value
        self.awayFromActive = awayFromActive
    }

    public mutating func note(_ phase: WatchScenePhase) {
        switch phase {
        case .active:
            awayFromActive = false
        case .inactive, .background:
            guard !awayFromActive else { return }
            awayFromActive = true
            value += 1
        }
    }
}

/// What a finished roster pass is allowed to do to the face.
///
/// A pass never clears the focus record. Presented, confirmed gone, expiry,
/// and Grant or Decline do that. A pass that started before the push, or that
/// spanned a suspension, also must not mark the refresh complete or say All Clear.
public struct WatchRosterPassEffect: Equatable, Sendable {
    public let maySetCompletedRefresh: Bool
    public let mayClearFocus: Bool
    public let mayDriveAllClear: Bool

    public init(maySetCompletedRefresh: Bool, mayClearFocus: Bool, mayDriveAllClear: Bool) {
        self.maySetCompletedRefresh = maySetCompletedRefresh
        self.mayClearFocus = mayClearFocus
        self.mayDriveAllClear = mayDriveAllClear
    }
}

public enum WatchRosterPassAdmission {

    public static func maySettle(
        _ pass: WatchRosterPass,
        focusReceivedAt: Date?,
        currentSuspensionEpoch: Int
    ) -> Bool {
        if pass.suspensionEpoch != currentSuspensionEpoch { return false }
        if let focusReceivedAt, pass.startedAt < focusReceivedAt { return false }
        return true
    }

    public static func effect(
        pass: WatchRosterPass?,
        focus: WatchPendingFocus?,
        currentSuspensionEpoch: Int,
        now: Date
    ) -> WatchRosterPassEffect {
        let live = focus?.expired(at: now) == true ? nil : focus
        let settled: Bool
        if let pass {
            settled = maySettle(
                pass,
                focusReceivedAt: live?.receivedAt,
                currentSuspensionEpoch: currentSuspensionEpoch
            )
        } else {
            settled = false
        }
        let blocks = live?.blocksAllClear == true
        return WatchRosterPassEffect(
            maySetCompletedRefresh: settled,
            mayClearFocus: false,
            mayDriveAllClear: settled && !blocks
        )
    }
}

/// A focused fetch that joined somebody else's `GET /pending` did not ask for
/// its own recipient. `.shared` and `.suppressed` schedule another try. They
/// are not attempts. `.shared` of a focused fetch is the leader's answer.
public enum WatchFocusedFetchDisposition: Equatable, Sendable {
    case apply
    case rearm(after: TimeInterval)
    case ignore

    public static func disposition<Value>(
        _ outcome: WatchCadenceOutcome<Value>,
        leaderWasFocused: Bool,
        sharedWait: TimeInterval
    ) -> WatchFocusedFetchDisposition {
        switch outcome {
        case .performed:
            return .apply
        case .suppressed(let retryAfter):
            return .rearm(after: max(retryAfter, 0))
        case .shared:
            if leaderWasFocused { return .ignore }
            return .rearm(after: max(sharedWait, 0))
        }
    }
}

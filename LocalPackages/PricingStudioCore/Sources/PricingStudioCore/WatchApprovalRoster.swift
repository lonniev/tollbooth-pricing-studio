import Foundation

/// One Keychain identity's Watchifier calls.
///
/// The Watch builds one `WatchifierClient` per identity, each signed with that
/// identity's NIP-98 key. The roster never sees key material. Tests supply fakes.
public protocol WatchIdentityBridge: Sendable {
    var npub: String { get }

    func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws

    func fetchPending() async throws -> [WatchifierWrappedEvent]

    func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt
}

/// `WatchifierClient` as a `WatchIdentityBridge`, bound to one npub.
public struct WatchifierIdentityBridge: WatchIdentityBridge, Sendable {
    public let npub: String
    private let client: WatchifierClient

    public init(npub: String, client: WatchifierClient) {
        self.npub = npub
        self.client = client
    }

    public func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {
        try await client.register(
            deviceToken: deviceToken,
            environment: environment,
            bundleId: bundleId,
            relays: relays
        )
    }

    public func fetchPending() async throws -> [WatchifierWrappedEvent] {
        try await client.fetchPending()
    }

    public func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt {
        try await client.publish(
            signedEventJSON: signedEventJSON,
            relayURL: relayURL,
            resolveEventId: resolveEventId
        )
    }
}

/// Event ids remembered until `lifetime` passes. In memory only.
struct ExpiringEventIds: Equatable, Sendable {
    var lifetime: TimeInterval
    private var expiry: [String: Date]

    /// Explicit because `expiry` is private, which makes the synthesized
    /// memberwise initializer private and unusable from the public wrappers.
    internal init(lifetime: TimeInterval) {
        self.lifetime = lifetime
        self.expiry = [:]
    }

    mutating func insert(_ eventId: String, now: Date) {
        let id = eventId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        expiry[id] = now.addingTimeInterval(lifetime)
    }

    mutating func prune(now: Date) {
        expiry = expiry.filter { $0.value > now }
    }

    func contains(_ eventId: String, now: Date) -> Bool {
        guard let until = expiry[eventId] else { return false }
        return until > now
    }
}

/// Event ids this Watch has already approved or declined.
///
/// In memory only: the process dying drops it. Watchifier's delete of the
/// pending wrap is the durable clear. This set stops a `GET /pending` that is
/// already in flight, or one that returns before that delete is visible, from
/// putting the same `eventId` back on the wrist, and it refuses a second
/// approve of that id while the id is still remembered.
public struct WatchResolvedEvents: Equatable, Sendable {
    /// The Watchifier pending TTL. Long enough to cover the refresh that
    /// races a successful publish, short enough that the set is not a second
    /// copy of Watchifier's queue.
    public static let lifetime: TimeInterval = WatchifierPending.ttl

    private var ids: ExpiringEventIds
    public var lifetime: TimeInterval { ids.lifetime }

    public init(lifetime: TimeInterval = WatchResolvedEvents.lifetime) {
        ids = ExpiringEventIds(lifetime: lifetime)
    }

    public mutating func insert(_ eventId: String, now: Date) {
        ids.insert(eventId, now: now)
    }

    public mutating func prune(now: Date) {
        ids.prune(now: now)
    }

    public func contains(_ eventId: String, now: Date) -> Bool {
        ids.contains(eventId, now: now)
    }
}

/// Why a second approve of the same pending wrap was refused.
public enum WatchApprovalRefusal: Error, Equatable, Sendable {
    case emptyEventId
    case alreadyResolved(String)
    case alreadySubmitting(String)
}

/// Multi-identity register, poll, and approve for the Watch.
///
/// `WatchKeyStore.loadIdentities().first` registered and polled only one key,
/// so a request addressed to a later Patron key never reached the wrist.
/// This type walks every bridge. Pure coordination: no Keychain, no UI.
public enum WatchApprovalRoster {

    /// One identity's pending list, still encrypted.
    public struct Batch: Equatable, Sendable {
        public let ownerNpub: String
        public let events: [WatchifierWrappedEvent]

        public init(ownerNpub: String, events: [WatchifierWrappedEvent]) {
            self.ownerNpub = ownerNpub
            self.events = events
        }
    }

    public struct IdentityFailure: Equatable, Sendable {
        public let npub: String
        public let message: String
        public let kind: WatchKeyFault.Kind

        public init(npub: String, message: String, kind: WatchKeyFault.Kind = .terminal) {
            self.npub = npub
            self.message = message
            self.kind = kind
        }

        public var fault: WatchKeyFault {
            WatchKeyFault(message: message, kind: kind)
        }
    }

    public struct RegistrationReport: Equatable, Sendable {
        public let registeredNpubs: [String]
        public let failed: [IdentityFailure]
        /// Keys whose call was cancelled. Not failures, and not on the face.
        public let cancelledCount: Int

        public init(registeredNpubs: [String], failed: [IdentityFailure], cancelledCount: Int = 0) {
            self.registeredNpubs = registeredNpubs
            self.failed = failed
            self.cancelledCount = cancelledCount
        }
    }

    public struct PollReport: Equatable, Sendable {
        /// Successful fetches, in bridge order. Filtering resolved ids is
        /// `merge`, done by the caller after this returns, so an approve that
        /// landed during the fetches is visible.
        public let batches: [Batch]
        public let failed: [IdentityFailure]
        /// Keys whose call was cancelled. Not failures, and not on the face.
        public let cancelledCount: Int

        public init(batches: [Batch], failed: [IdentityFailure], cancelledCount: Int = 0) {
            self.batches = batches
            self.failed = failed
            self.cancelledCount = cancelledCount
        }
    }

    /// A pending wrap plus the identity whose `GET /pending` returned it.
    /// That identity signs the reply DM and the `POST /publish` NIP-98 header.
    public struct OwnedWrap: Equatable, Sendable {
        public let ownerNpub: String
        public let event: WatchifierWrappedEvent

        public init(ownerNpub: String, event: WatchifierWrappedEvent) {
            self.ownerNpub = ownerNpub
            self.event = event
        }
    }

    /// What the Watch signs and publishes for one tap.
    public struct PreparedApproval: Equatable, Sendable {
        public let eventId: String
        public let ownerNpub: String
        /// Reply JSON with the wrist's duration written into `cache_duration`.
        public let replyContent: String
        /// The pending wrap id. Always `eventId`, and always a string.
        public let resolveEventId: String

        public init(eventId: String, ownerNpub: String, replyContent: String, resolveEventId: String) {
            self.eventId = eventId
            self.ownerNpub = ownerNpub
            self.replyContent = replyContent
            self.resolveEventId = resolveEventId
        }
    }

    /// `POST /register` for every bridge. One failure does not skip the rest.
    /// A cancelled call is not a failure: the next attempt may still register
    /// the other keys, and the face does not treat it as an outage.
    ///
    /// `leadingNpub` is posted first. After the first call, `spacing` elapses
    /// before the next one. When this task is cancelled, the pass stops
    /// instead of starting the identities it has not reached.
    public static func registerAll<Bridge: WatchIdentityBridge>(
        _ bridges: [Bridge],
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL],
        leadingNpub: String? = nil,
        spacing: TimeInterval = CourierBridgeDoctrine.rosterRequestSpacing,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) async -> RegistrationReport {
        var registered: [String] = []
        var failed: [IdentityFailure] = []
        var cancelled = 0
        for (index, bridge) in leadingFirst(bridges, npub: leadingNpub).enumerated() {
            guard await continuePass(index: index, spacing: spacing, sleep: sleep) else {
                cancelled += 1
                break
            }
            do {
                try await bridge.register(
                    deviceToken: deviceToken,
                    environment: environment,
                    bundleId: bundleId,
                    relays: relays
                )
                registered.append(bridge.npub)
            } catch {
                switch WatchWireFault.classify(error) {
                case .cancelled:
                    cancelled += 1
                    if Task.isCancelled { break }
                case .transient(let message):
                    failed.append(IdentityFailure(npub: bridge.npub, message: message, kind: .transient))
                case .terminal(let message):
                    failed.append(IdentityFailure(npub: bridge.npub, message: message, kind: .terminal))
                }
            }
        }
        return RegistrationReport(registeredNpubs: registered, failed: failed, cancelledCount: cancelled)
    }

    /// `GET /pending` for every bridge that is not in `covered`. One failure
    /// does not skip the rest. A cancelled call is counted apart from `failed`,
    /// so it cannot become the outage sentence.
    ///
    /// A cancellation that is not this task ending is the suspension case:
    /// watchOS cancelled the `URLSession` and then resumed this task. That key
    /// is fetched once more. A second cancel stops the pass, so the key is
    /// not skipped and the pass does not spin. The caller leaves it uncovered
    /// and the resume fetches it. Cancelling this task still stops before the
    /// next identity, with no retry.
    ///
    /// `leadingNpub` is fetched first among the keys still to do. `onBatch`
    /// runs as soon as that identity answers, before the gap and the rest.
    /// `halt` and `interrupt` stop the pass before the next identity. The
    /// focused fetch passes `honorsInterrupt: false` so the tap that bumped
    /// the interrupt does not cancel its own `GET /pending`.
    /// `spacing` is the gap before each call after the first.
    public static func poll<Bridge: WatchIdentityBridge>(
        _ bridges: [Bridge],
        leadingNpub: String? = nil,
        spacing: TimeInterval = CourierBridgeDoctrine.rosterRequestSpacing,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        covered: Set<String> = [],
        halt: WatchRosterHalt = WatchRosterHalt(),
        interrupt: WatchPassInterrupt = .shared,
        honorsInterrupt: Bool = true,
        onBatch: (@Sendable (Batch) async -> Void)? = nil
    ) async -> PollReport {
        var batches: [Batch] = []
        var failed: [IdentityFailure] = []
        var cancelled = 0
        let interruptToken = interrupt.value()
        let pending = bridges.filter { !covered.contains($0.npub) }
        // `break` inside the switch only leaves the switch. The label is
        // what stops the pass after a second cancel.
        pass: for (index, bridge) in leadingFirst(pending, npub: leadingNpub).enumerated() {
            if halt.isStopped { break pass }
            if honorsInterrupt, interrupt.value() != interruptToken { break pass }
            if Task.isCancelled {
                cancelled += 1
                break pass
            }
            guard await continuePass(index: index, spacing: spacing, sleep: sleep) else {
                cancelled += 1
                break pass
            }
            if halt.isStopped { break pass }
            if honorsInterrupt, interrupt.value() != interruptToken { break pass }
            switch await fetchAllowingOneResume(bridge) {
            case .events(let events):
                let batch = Batch(ownerNpub: bridge.npub, events: events)
                batches.append(batch)
                await onBatch?(batch)
                if halt.isStopped { break pass }
            case .failure(let failure):
                failed.append(failure)
            case .stopCancelled:
                cancelled += 1
                break pass
            }
        }
        return PollReport(batches: batches, failed: failed, cancelledCount: cancelled)
    }

    private enum FetchStep {
        case events([WatchifierWrappedEvent])
        case failure(IdentityFailure)
        case stopCancelled
    }

    /// One identity. A live task whose request was cancelled tries that
    /// identity once more. The task itself being cancelled does not.
    private static func fetchAllowingOneResume<Bridge: WatchIdentityBridge>(
        _ bridge: Bridge
    ) async -> FetchStep {
        do {
            return .events(try await bridge.fetchPending())
        } catch {
            if case .cancelled = WatchWireFault.classify(error) {
                if Task.isCancelled { return .stopCancelled }
                do {
                    return .events(try await bridge.fetchPending())
                } catch {
                    return step(for: error, npub: bridge.npub)
                }
            }
            return step(for: error, npub: bridge.npub)
        }
    }

    private static func step(for error: Error, npub: String) -> FetchStep {
        switch WatchWireFault.classify(error) {
        case .cancelled:
            return .stopCancelled
        case .transient(let message):
            return .failure(IdentityFailure(npub: npub, message: message, kind: .transient))
        case .terminal(let message):
            return .failure(IdentityFailure(npub: npub, message: message, kind: .terminal))
        }
    }

    /// `npub` moves to the front when it is in the list. An unknown npub
    /// leaves the saved order alone.
    private static func leadingFirst<Bridge: WatchIdentityBridge>(
        _ bridges: [Bridge],
        npub: String?
    ) -> [Bridge] {
        guard let raw = npub?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return bridges
        }
        guard let index = bridges.firstIndex(where: { $0.npub == raw }) else { return bridges }
        var copy = bridges
        let lead = copy.remove(at: index)
        copy.insert(lead, at: 0)
        return copy
    }

    /// False when this task is cancelled, including a gap that was cancelled.
    /// The caller does not start that request.
    private static func continuePass(
        index: Int,
        spacing: TimeInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) async -> Bool {
        if Task.isCancelled { return false }
        guard index > 0, spacing > 0 else { return true }
        do {
            try await sleep(spacing)
        } catch {
            if error is CancellationError || Task.isCancelled { return false }
        }
        return !Task.isCancelled
    }

    /// Merge pending lists. The first bridge that returned an event id owns it.
    /// Ids in `hiding` are dropped so a refresh cannot resurrect them.
    public static func merge(
        _ batches: [Batch],
        hiding resolved: WatchResolvedEvents,
        now: Date
    ) -> [OwnedWrap] {
        var seen: Set<String> = []
        var owned: [OwnedWrap] = []
        for batch in batches {
            for event in batch.events {
                let id = event.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                guard !resolved.contains(id, now: now) else { continue }
                owned.append(OwnedWrap(ownerNpub: batch.ownerNpub, event: event))
            }
        }
        return owned
    }

    /// Apply `duration` to the reply and name the pending event id to clear.
    ///
    /// Throws when this id was already resolved or another submit is in flight,
    /// so the same wrap cannot be approved twice.
    public static func prepare(
        eventId: String,
        ownerNpub: String,
        replyContent: String,
        duration: String,
        resolved: WatchResolvedEvents,
        submittingEventId: String?,
        now: Date
    ) throws -> PreparedApproval {
        let id = eventId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw WatchApprovalRefusal.emptyEventId }
        if let submittingEventId {
            throw WatchApprovalRefusal.alreadySubmitting(submittingEventId)
        }
        if resolved.contains(id, now: now) {
            throw WatchApprovalRefusal.alreadyResolved(id)
        }
        let chosen = duration.trimmingCharacters(in: .whitespacesAndNewlines)
        let applied = ProofApprovalService.applying(
            duration: chosen.isEmpty ? ProofApprovalService.defaultDuration : chosen,
            to: replyContent
        )
        return PreparedApproval(
            eventId: id,
            ownerNpub: ownerNpub,
            replyContent: applied,
            resolveEventId: id
        )
    }

    /// Approve stays disabled while the offer is expired, a submit is in
    /// flight, or this event id was already resolved.
    public static func approveEnabled(
        isExpired: Bool,
        submittingEventId: String?,
        eventId: String,
        resolved: WatchResolvedEvents,
        now: Date
    ) -> Bool {
        guard !isExpired, submittingEventId == nil else { return false }
        return !resolved.contains(eventId, now: now)
    }

    /// Decline stays disabled while a submit is in flight or this event id
    /// was already resolved. An expired offer can still be declined.
    public static func declineEnabled(
        submittingEventId: String?,
        eventId: String,
        resolved: WatchResolvedEvents,
        now: Date
    ) -> Bool {
        guard submittingEventId == nil else { return false }
        return !resolved.contains(eventId, now: now)
    }
}

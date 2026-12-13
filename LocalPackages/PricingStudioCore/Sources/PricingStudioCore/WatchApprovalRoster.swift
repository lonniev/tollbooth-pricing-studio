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
    /// Long enough to cover the refresh that races a successful publish,
    /// short enough that the set is not a second copy of Watchifier's queue.
    public static let lifetime: TimeInterval = 15 * 60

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

/// Event ids that already posted a local Allow Access notification.
///
/// Each post uses the default sound, which is the haptic. A later `refresh`
/// of the same still-pending wrap must not post again. Remembered for the
/// Allow Access offer window, then dropped.
public struct WatchNotifiedEvents: Equatable, Sendable {
    /// Same length as the offer on the wrist (`WatchApprovalCenter.offerSeconds`).
    public static let lifetime: TimeInterval = 2 * 60 * 60

    private var ids: ExpiringEventIds
    public var lifetime: TimeInterval { ids.lifetime }

    public init(lifetime: TimeInterval = WatchNotifiedEvents.lifetime) {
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

        public init(npub: String, message: String) {
            self.npub = npub
            self.message = message
        }
    }

    public struct RegistrationReport: Equatable, Sendable {
        public let registeredNpubs: [String]
        public let failed: [IdentityFailure]

        public init(registeredNpubs: [String], failed: [IdentityFailure]) {
            self.registeredNpubs = registeredNpubs
            self.failed = failed
        }
    }

    public struct PollReport: Equatable, Sendable {
        /// Successful fetches, in bridge order. Filtering resolved ids is
        /// `merge`, done by the caller after this returns, so an approve that
        /// landed during the fetches is visible.
        public let batches: [Batch]
        public let failed: [IdentityFailure]

        public init(batches: [Batch], failed: [IdentityFailure]) {
            self.batches = batches
            self.failed = failed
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
    public static func registerAll<Bridge: WatchIdentityBridge>(
        _ bridges: [Bridge],
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async -> RegistrationReport {
        var registered: [String] = []
        var failed: [IdentityFailure] = []
        for bridge in bridges {
            do {
                try await bridge.register(
                    deviceToken: deviceToken,
                    environment: environment,
                    bundleId: bundleId,
                    relays: relays
                )
                registered.append(bridge.npub)
            } catch {
                failed.append(IdentityFailure(npub: bridge.npub, message: error.localizedDescription))
            }
        }
        return RegistrationReport(registeredNpubs: registered, failed: failed)
    }

    /// `GET /pending` for every bridge. One failure does not skip the rest.
    public static func poll<Bridge: WatchIdentityBridge>(
        _ bridges: [Bridge]
    ) async -> PollReport {
        var batches: [Batch] = []
        var failed: [IdentityFailure] = []
        for bridge in bridges {
            do {
                let events = try await bridge.fetchPending()
                batches.append(Batch(ownerNpub: bridge.npub, events: events))
            } catch {
                failed.append(IdentityFailure(npub: bridge.npub, message: error.localizedDescription))
            }
        }
        return PollReport(batches: batches, failed: failed)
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

    /// Pending event ids that still need a local notification.
    ///
    /// A second call with the same ids, while they are inside `alreadyNotified`,
    /// returns nothing. That is what keeps a refresh from buzzing again.
    public static func eventIdsToNotify(
        _ eventIds: [String],
        alreadyNotified: WatchNotifiedEvents,
        now: Date
    ) -> [String] {
        var fresh: [String] = []
        var seen: Set<String> = []
        for eventId in eventIds {
            let id = eventId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            guard !alreadyNotified.contains(id, now: now) else { continue }
            fresh.append(id)
        }
        return fresh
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

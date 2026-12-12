import Foundation

/// A bounded, expiring set of string tokens, optionally remembered across
/// process launches.
///
/// Background DM drains are fresh processes. An in-memory set starts empty
/// in each one, so a courier copy already counted by the previous launch is
/// counted again. This ledger is the memory those launches share: a token
/// stays counted until it expires or the oldest entries are evicted to keep
/// the store bounded.
public struct ExpiringTokenLedger: Sendable {

    public struct Entry: Codable, Sendable, Equatable {
        public var token: String
        public var recordedAt: Date

        public init(token: String, recordedAt: Date) {
            self.token = token
            self.recordedAt = recordedAt
        }
    }

    /// Cap used by the approval-token and courier-twin stores. A few hundred
    /// nonces covers a long stretch of challenges without letting UserDefaults
    /// grow with every relay replay.
    public static let defaultMaxEntries = 400

    /// How long an Allow Access nonce stays "already posted". Proof challenges
    /// are offered for about two hours; a twin encoding that arrives inside
    /// that window must not raise a second banner.
    public static let approvalTokenTTL: TimeInterval = 2 * 60 * 60

    /// UserDefaults key for approval nonces already given a banner.
    public static let approvalTokenKey = "dm.postedApprovalTokens"

    /// `UserDefaults` is thread-safe — Apple documents the class as such —
    /// but this toolchain does not mark it `Sendable`. The rest of
    /// PricingStudioCore passes a defaults object into a method and does not
    /// store one. This ledger has to keep one, because each insert writes
    /// through. Only the reference is unchecked; the entries stay checked.
    private struct DefaultsBox: @unchecked Sendable {
        let defaults: UserDefaults
    }

    private var entries: [Entry]
    private let ttl: TimeInterval
    private let maxEntries: Int
    private let store: DefaultsBox?
    private let key: String

    /// In-memory ledger. Nothing is written to UserDefaults.
    public init(ttl: TimeInterval, maxEntries: Int = ExpiringTokenLedger.defaultMaxEntries) {
        self.entries = []
        self.ttl = ttl
        self.maxEntries = max(1, maxEntries)
        self.store = nil
        self.key = ""
    }

    /// Ledger that reloads `key` from `defaults`. Expired and overflowed
    /// entries are dropped on load, and the stored form is rewritten to match.
    public init(
        defaults: UserDefaults,
        key: String,
        ttl: TimeInterval,
        maxEntries: Int = ExpiringTokenLedger.defaultMaxEntries,
        now: Date = Date()
    ) {
        self.ttl = ttl
        self.maxEntries = max(1, maxEntries)
        self.store = DefaultsBox(defaults: defaults)
        self.key = key
        let decoded: [Entry]
        if let data = defaults.data(forKey: key),
           let stored = try? JSONDecoder().decode([Entry].self, from: data) {
            decoded = stored
        } else {
            decoded = []
        }
        self.entries = Self.pruned(decoded, ttl: ttl, maxEntries: self.maxEntries, now: now)
        persist()
    }

    /// The approval-nonce store `DMPollingService` posts through. A new
    /// instance reading the same defaults remembers nonces already bannered.
    public static func approvalTokens(
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> ExpiringTokenLedger {
        ExpiringTokenLedger(
            defaults: defaults,
            key: approvalTokenKey,
            ttl: approvalTokenTTL,
            now: now
        )
    }

    /// Record `token` if it is not already counted and still inside the TTL.
    /// Returns true only for the first sight. A repeat does not move the
    /// expiry forward: the original sight owns the window.
    @discardableResult
    public mutating func insert(_ token: String, now: Date = Date()) -> Bool {
        entries = Self.pruned(entries, ttl: ttl, maxEntries: maxEntries, now: now)
        if entries.contains(where: { $0.token == token }) {
            return false
        }
        entries.append(Entry(token: token, recordedAt: now))
        entries = Self.pruned(entries, ttl: ttl, maxEntries: maxEntries, now: now)
        persist()
        return true
    }

    /// Tokens still inside the TTL at `now`, oldest first.
    public func tokens(now: Date = Date()) -> [String] {
        Self.pruned(entries, ttl: ttl, maxEntries: maxEntries, now: now).map(\.token)
    }

    private static func pruned(
        _ entries: [Entry],
        ttl: TimeInterval,
        maxEntries: Int,
        now: Date
    ) -> [Entry] {
        let live = entries.filter { now.timeIntervalSince($0.recordedAt) < ttl }
        // One row per token. The earliest sight owns the TTL, so a later
        // duplicate loaded from a hand-edited store cannot extend it.
        var earliest: [String: Entry] = [:]
        for entry in live {
            if let existing = earliest[entry.token] {
                if entry.recordedAt < existing.recordedAt {
                    earliest[entry.token] = entry
                }
            } else {
                earliest[entry.token] = entry
            }
        }
        var ordered = earliest.values.sorted { $0.recordedAt < $1.recordedAt }
        if ordered.count > maxEntries {
            ordered.removeFirst(ordered.count - maxEntries)
        }
        return ordered
    }

    private func persist() {
        guard let defaults = store?.defaults else { return }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: key)
    }
}

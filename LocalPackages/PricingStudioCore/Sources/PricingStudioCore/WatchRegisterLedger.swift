import Foundation

/// Registrations that already landed, so a launch does not `POST /register`
/// for every identity again.
///
/// One record is a device token, the identity that signed it, and when that
/// post succeeded. A new process reads the same UserDefaults key. The Watch
/// posts again only when the token changed or the record is older than `ttl`.
public enum WatchRegisterLedger {

    /// A day. The APNs token is stable across launches; the 60 s guard window
    /// is not, because it lives in memory and dies with the process.
    public static let ttl: TimeInterval = 24 * 60 * 60

    public struct Record: Equatable, Sendable, Codable {
        public let tokenHex: String
        public let identity: String
        public let registeredAt: Date

        public init(tokenHex: String, identity: String, registeredAt: Date) {
            self.tokenHex = tokenHex
            self.identity = identity
            self.registeredAt = registeredAt
        }
    }

    public static func load(from defaults: UserDefaults = .standard) -> [Record] {
        guard let data = defaults.data(forKey: WatchifierPreferences.registrationLedgerKey) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([Record].self, from: data)) ?? []
    }

    public static func save(_ records: [Record], to defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(records) else { return }
        defaults.set(data, forKey: WatchifierPreferences.registrationLedgerKey)
    }

    /// Identities that still need `POST /register` for `token`. Order follows
    /// `identities`. A token the ledger has not seen is due for every identity.
    public static func due(
        identities: [String],
        token: String,
        now: Date,
        records: [Record]
    ) -> [String] {
        let normalizedToken = normalizeToken(token)
        return identities.filter { identity in
            let id = identity.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return false }
            guard let record = records.first(where: {
                normalizeToken($0.tokenHex) == normalizedToken && $0.identity == id
            }) else { return true }
            return now.timeIntervalSince(record.registeredAt) >= ttl
        }
    }

    /// Remember `identities` as registered for `token` at `now`. Drops records
    /// older than `ttl` and replaces any earlier record for the same pair.
    public static func marking(
        _ identities: [String],
        token: String,
        at now: Date,
        records: [Record]
    ) -> [Record] {
        let normalizedToken = normalizeToken(token)
        var kept = records.filter { now.timeIntervalSince($0.registeredAt) < ttl }
        for identity in identities {
            let id = identity.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            kept.removeAll { normalizeToken($0.tokenHex) == normalizedToken && $0.identity == id }
            kept.append(Record(tokenHex: normalizedToken, identity: id, registeredAt: now))
        }
        return kept
    }

    private static func normalizeToken(_ token: String) -> String {
        token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

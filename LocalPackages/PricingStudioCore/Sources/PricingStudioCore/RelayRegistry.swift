import Foundation

/// DPYC federation relay-registry rules: parse, cache TTL, merge, and
/// Secure Courier rendezvous inclusion.
///
/// The live set comes from `dpyc-community/relays.json`. Pricing Studio
/// caches that set and refreshes it on the same 1-hour TTL
/// `tollbooth-dpyc` uses (`DEFAULT_RELAY_TTL_SECONDS = 3600`).
public enum RelayRegistry: Sendable {

    /// Community registry. Primary-first after parse.
    public static let registryURL = URL(
        string: "https://raw.githubusercontent.com/lonniev/dpyc-community/main/relays.json"
    )!

    /// Matches `tollbooth-dpyc` `DEFAULT_RELAY_TTL_SECONDS`.
    public static let cacheTTL: TimeInterval = 3600

    /// Federation primary as of `relays.json` v1.5.0 (2026-12-24). Used
    /// only when the cache is empty — Watch consent publish, Watchifier
    /// phone registration, consent drain. The live set still comes from
    /// the registry.
    public static let defaultRelay = "wss://relay.tollbooth-dpyc.org"

    /// Previous Watch / Watchifier fallback. Consent drain still queries
    /// it so a wrap published by an older Watch build is not missed.
    public static let legacyFallbackRelay = "wss://relay.primal.net"

    public struct Payload: Codable, Sendable, Equatable {
        public let relays: [Entry]

        public init(relays: [Entry]) {
            self.relays = relays
        }
    }

    public struct Entry: Codable, Sendable, Equatable {
        public let url: String
        public let primary: Bool?

        public init(url: String, primary: Bool? = nil) {
            self.url = url
            self.primary = primary
        }
    }

    /// Decode a registry document and return relay URLs, primary first.
    public static func orderedRelays(from data: Data) throws -> [String] {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return orderedRelays(from: payload.relays)
    }

    /// Primary entries first, then document order. Keeps `wss://` URLs
    /// and drops duplicates — the registry contract is TLS WebSocket.
    public static func orderedRelays(from entries: [Entry]) -> [String] {
        let primary = entries.filter { $0.primary == true }.map(\.url)
        let rest = entries.filter { $0.primary != true }.map(\.url)
        return uniquedRelays(primary + rest, allowWS: false)
    }

    /// Whether a cached fetch is old enough to refresh.
    public static func isStale(
        fetchedAt: Date?,
        now: Date = Date(),
        ttl: TimeInterval = cacheTTL
    ) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= ttl
    }

    /// True when the cache is empty, older than the TTL, or missing the
    /// current federation fallback primary. The last clause picks up a
    /// newly promoted primary such as `wss://relay.tollbooth-dpyc.org`
    /// even when the previous fetch is still inside the TTL window.
    public static func cacheNeedsRefresh(
        relays: [String],
        fetchedAt: Date?,
        now: Date = Date(),
        ttl: TimeInterval = cacheTTL
    ) -> Bool {
        if relays.isEmpty { return true }
        if isStale(fetchedAt: fetchedAt, now: now, ttl: ttl) { return true }
        if !relays.contains(defaultRelay) { return true }
        return false
    }

    /// Registry set first (already primary-first), then any user-added
    /// custom relays the registry does not already list.
    public static func merge(fetched: [String], custom: [String]) -> [String] {
        uniquedRelays(fetched + custom, allowWS: true)
    }

    /// `wss://` or `ws://` with a host. Courier rendezvous may advertise
    /// either scheme; the registry itself lists `wss://` only.
    public static func isRelayURL(_ text: String, allowWS: Bool = true) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else { return false }
        if scheme == "wss" { return true }
        return allowWS && scheme == "ws"
    }

    /// Relays a Secure Courier drain or reply must query. The advertised
    /// rendezvous joins the set even when it is not yet in the cache.
    public static func includingRendezvous(_ cached: [String], rendezvous: String?) -> [String] {
        var urls = uniquedRelays(cached, allowWS: true)
        guard let rendezvous else { return urls }
        let trimmed = rendezvous.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRelayURL(trimmed), !urls.contains(trimmed) else { return urls }
        urls.insert(trimmed, at: 0)
        return urls
    }

    /// True when a courier channel or DM names a relay the cache does not
    /// yet hold, so the caller should refresh the registry.
    public static func needsRegistryRefresh(cached: [String], rendezvous: String?) -> Bool {
        guard let rendezvous else { return false }
        let trimmed = rendezvous.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRelayURL(trimmed) else { return false }
        return !cached.contains(trimmed)
    }

    /// The rendezvous a courier form or its text twin advertised, if any.
    public static func advertisedRendezvous(content: String, tags: [[String]]) -> String? {
        if let payload = CourierPayload.parse(tags: tags, requestId: "") {
            return payload.rendezvousRelay.absoluteString
        }
        if let twin = CourierPayload.twinRendezvousRelay(content: content), isRelayURL(twin) {
            return twin
        }
        return nil
    }

    /// Relays a consent drain must query: the cached set, plus the current
    /// fallback primary, plus the previous Watch fallback.
    public static func consentDrainRelays(cached: [String]) -> [String] {
        uniquedRelays(cached + [defaultRelay, legacyFallbackRelay], allowWS: false)
    }

    private static func uniquedRelays(_ urls: [String], allowWS: Bool) -> [String] {
        var ordered: [String] = []
        for raw in urls {
            let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isRelayURL(url, allowWS: allowWS), !ordered.contains(url) else { continue }
            ordered.append(url)
        }
        return ordered
    }
}

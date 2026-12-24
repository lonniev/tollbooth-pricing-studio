import Foundation
import PricingStudioCore

/// The app's cached view of the DPYC supported-relay set.
///
/// There is NO hardcoded relay list for ordinary messaging. The set comes
/// from the community registry (`dpyc-community/relays.json`, via
/// ``RelayRegistryService``), is cached in UserDefaults, and is refreshed
/// when the cache is older than 1 hour, empty, or missing the current
/// federation fallback primary. User-added custom relays, when present,
/// are kept across a refresh. On a cold first launch the cache is empty
/// until ``refresh()`` completes; `onRelaysChanged` fires once the fetched
/// set arrives so subscribers can (re)connect.
@MainActor @Observable
class RelaySettings {
    static let shared = RelaySettings()

    nonisolated static let storageKey = "nostr.relays"
    nonisolated static let fetchedAtKey = "nostr.relays.fetchedAt"
    nonisolated static let customKey = "nostr.relays.custom"
    nonisolated static let cacheTTL: TimeInterval = RelayRegistry.cacheTTL

    var onRelaysChanged: (([URL]) -> Void)?

    /// The cached relay URLs (primary first, then custom). Empty until the
    /// first fetch lands.
    private(set) var relays: [String] {
        didSet {
            save()
            onRelaysChanged?(relayURLs)
        }
    }

    /// User-added relays that are not (or not yet) in the federation
    /// registry. Empty unless something wrote ``customKey``.
    private(set) var customRelays: [String]

    /// When the cache was last successfully refreshed (nil = never).
    private(set) var fetchedAt: Date?

    var relayURLs: [URL] {
        relays.compactMap { URL(string: $0) }
    }

    var isStale: Bool {
        RelayRegistry.cacheNeedsRefresh(relays: relays, fetchedAt: fetchedAt)
    }

    // MARK: - Init

    private init() {
        relays = UserDefaults.standard.stringArray(forKey: Self.storageKey) ?? []
        customRelays = UserDefaults.standard.stringArray(forKey: Self.customKey) ?? []
        let ts = UserDefaults.standard.double(forKey: Self.fetchedAtKey)
        fetchedAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    // MARK: - Refresh

    /// Refresh the relay set from the community registry when the cache
    /// needs it, or when ``force`` is true. On fetch failure the existing
    /// cached set is kept (stale-if-error). Custom relays stay appended.
    func refresh(force: Bool = false) async {
        if !force && !isStale { return }
        do {
            let fetched = try await RelayRegistryService.fetchRelays()
            guard !fetched.isEmpty else { return }
            let merged = RelayRegistry.merge(fetched: fetched, custom: customRelays)
            if merged != relays {
                relays = merged  // didSet → save + onRelaysChanged
            }
            fetchedAt = Date()
            UserDefaults.standard.set(fetchedAt!.timeIntervalSince1970, forKey: Self.fetchedAtKey)
        } catch {
            // Stale-if-error: keep the last-known-good cached set.
        }
    }

    /// Relays a drain or reply should query, including a courier
    /// rendezvous that is not yet in the cache.
    func relaysIncludingRendezvous(_ rendezvous: String?) -> [URL] {
        RelayRegistry.includingRendezvous(relays, rendezvous: rendezvous)
            .compactMap { URL(string: $0) }
    }

    /// If a courier channel or DM names a relay the cache does not hold,
    /// refresh the registry so a newly promoted primary is picked up
    /// without waiting for the TTL.
    func ensureRendezvous(_ rendezvous: String) async {
        guard RelayRegistry.needsRegistryRefresh(cached: relays, rendezvous: rendezvous) else {
            return
        }
        await refresh(force: true)
    }

    // MARK: - Persistence

    private func save() {
        UserDefaults.standard.set(relays, forKey: Self.storageKey)
    }
}

import DPYCAuthKit
import Foundation
import PricingStudioCore
import Security

/// Patron keys the Watch can sign with.
///
/// The iPhone stores nsecs under `com.tollbooth.dpyc.PricingStudio.nsec`.
/// This Watch reads the shared Keychain group once that group is on both
/// App IDs. `loadIdentities()` stays empty until a pair is stored whose
/// nsec derives the declared npub. Mismatched pairs are skipped, so they
/// never reach Watchifier. Values from this type are signing material:
/// do not log them.
enum WatchKeyStore {

    static let nsecService = "com.tollbooth.dpyc.PricingStudio.nsec"
    /// Same group `KeychainService` writes. Team `JHPQNMW73Z` plus the
    /// suffix named in both entitlements files.
    static let accessGroup = PatronKeychain.sharedAccessGroup

    struct Identity: Equatable, Sendable {
        let npub: String
        let nsec: String
        let publicKeyHex: String
    }

    struct Roster: Equatable, Sendable {
        let identities: [Identity]
        let skippedInvalidCount: Int

        init(identities: [Identity], skippedInvalidCount: Int) {
            self.identities = identities
            self.skippedInvalidCount = skippedInvalidCount
        }
    }

    static func loadRoster() -> Roster {
        let shared = read(accessGroup: accessGroup)
        let chosen = shared.sawItems ? shared : read(accessGroup: nil)
        return Roster(
            identities: chosen.identities,
            skippedInvalidCount: chosen.skippedInvalidCount
        )
    }

    static func loadIdentities() -> [Identity] {
        loadRoster().identities
    }

    static func identity(npub: String) -> Identity? {
        loadIdentities().first { $0.npub == npub }
    }

    /// Public key hex derived from `nsec`, via `NostrKeyService`.
    static func publicKeyHex(fromNsec nsec: String) -> String? {
        guard let derivedNpub = try? NostrKeyService.npubFromNsec(nsec) else { return nil }
        return try? NostrKeyService.publicKeyHexFromNpub(derivedNpub)
    }

    private struct Read {
        let identities: [Identity]
        let skippedInvalidCount: Int
        let sawItems: Bool

        init(identities: [Identity], skippedInvalidCount: Int, sawItems: Bool) {
            self.identities = identities
            self.skippedInvalidCount = skippedInvalidCount
            self.sawItems = sawItems
        }
    }

    private static func read(accessGroup: String?) -> Read {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: nsecService,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let items = result as? [[String: Any]],
              !items.isEmpty else {
            return Read(identities: [], skippedInvalidCount: 0, sawItems: false)
        }
        var candidates: [PatronIdentityCandidate] = []
        var unreadable = 0
        for item in items {
            guard let npub = item[kSecAttrAccount as String] as? String,
                  let data = item[kSecValueData as String] as? Data,
                  let nsec = String(data: data, encoding: .utf8) else {
                unreadable += 1
                continue
            }
            candidates.append(PatronIdentityCandidate(npub: npub, nsec: nsec))
        }
        let selection = PatronIdentityFilter.select(
            candidates,
            publicKeyHexFromNpub: { try? NostrKeyService.publicKeyHexFromNpub($0) },
            publicKeyHexFromNsec: Self.publicKeyHex(fromNsec:)
        )
        let identities = selection.kept.map {
            Identity(npub: $0.npub, nsec: $0.nsec, publicKeyHex: $0.publicKeyHex)
        }
        return Read(
            identities: identities,
            skippedInvalidCount: selection.skippedInvalidCount + unreadable,
            sawItems: true
        )
    }
}

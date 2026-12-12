import DPYCAuthKit
import Foundation
import PricingStudioCore
import Security

/// Patron keys the Watch can sign with.
///
/// The iPhone stores nsecs under `com.tollbooth.dpyc.PricingStudio.nsec`.
/// This Watch reads the shared Keychain group once that group is on both
/// App IDs. Until the iPhone writes into the group, `loadIdentities()` is
/// empty and the UI shows the pairing state. Values from this type are
/// signing material: do not log them.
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

    static func loadIdentities() -> [Identity] {
        let shared = read(accessGroup: accessGroup)
        if !shared.isEmpty { return shared }
        return read(accessGroup: nil)
    }

    static func identity(npub: String) -> Identity? {
        loadIdentities().first { $0.npub == npub }
    }

    private static func read(accessGroup: String?) -> [Identity] {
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
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let npub = item[kSecAttrAccount as String] as? String,
                  let data = item[kSecValueData as String] as? Data,
                  let nsec = String(data: data, encoding: .utf8),
                  let publicKeyHex = try? NostrKeyService.publicKeyHexFromNpub(npub),
                  (try? NostrKeyService.privateKeyHexFromNsec(nsec)) != nil else { return nil }
            return Identity(npub: npub, nsec: nsec, publicKeyHex: publicKeyHex)
        }
    }
}

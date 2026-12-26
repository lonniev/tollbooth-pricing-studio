import Foundation
import PricingStudioCore
import Security

enum KeychainService {

    private static let holderService = "com.tollbooth.dpyc.PricingStudio.holder"
    private static let nsecService = "com.tollbooth.dpyc.PricingStudio.nsec"

    /// Patron nsecs live in the group the Watch entitlements also name.
    static let sharedNsecAccessGroup = PatronKeychain.sharedAccessGroup
    /// Pre-sharing builds stored the nsec in the iOS application-identifier group.
    static let legacyNsecAccessGroup = PatronKeychain.legacyIOSAccessGroup

    // MARK: - Holder Tokens

    /// This device's holder connection to one operator host (see `HolderConnection`).
    static func saveHolderTokens(_ tokens: HolderTokens, forHost host: String) throws {
        try save(data: try JSONEncoder().encode(tokens), service: holderService, account: host)
    }

    static func loadHolderTokens(forHost host: String) -> HolderTokens? {
        guard let data = loadData(service: holderService, account: host) else { return nil }
        return try? JSONDecoder().decode(HolderTokens.self, from: data)
    }

    static func deleteHolderTokens(forHost host: String) {
        delete(service: holderService, account: host)
    }

    // MARK: - nsec Storage

    /// nsecs are stored AfterFirstUnlock + Synchronizable, in the shared group:
    ///   • AfterFirstUnlock (not the WhenUnlocked default) — the Wrist
    ///     Approval notification action must sign a reply on the LOCKED
    ///     iPhone when the user taps Approve on the mirrored watch banner.
    ///   • Synchronizable — iCloud Keychain carries the nsec to the owner's
    ///     other devices (end-to-end encrypted), so a key entered on the iPad
    ///     is usable on the iPhone without re-entry. A ThisDeviceOnly class
    ///     would forbid syncing, which is why it is not used here.
    ///   • The shared access group — the independent Watch reads this group.
    ///     Holder tokens and API keys stay in the default (private) group.
    static func saveNsec(_ nsec: String, forNpub npub: String) throws {
        // Every save logs its outcome: several call sites discard the thrown
        // error (`try?`), which once let a failed paste vanish without a
        // trace. The Traffic Log line is the flight recorder either way.
        do {
            try writeSharedNsec(nsec, forNpub: npub)
            guard loadNsec(in: sharedNsecAccessGroup, forNpub: npub) == nsec else {
                throw KeychainError.sharedReadBackFailed
            }
            // The private copy is removed only after the shared copy reads
            // back. A failed write leaves the pre-sharing item in place.
            deleteLegacyNsecCopies(forNpub: npub)
            Task { @MainActor in
                TrafficLogger.shared.log(.inbound, label: "Nsec Save", detail: "\(npub.prefix(12))… stored (AfterFirstUnlock, iCloud-synced, shared group)", npub: npub)
            }
        } catch {
            Task { @MainActor in
                TrafficLogger.shared.log(.error, label: "Nsec Save", detail: "\(npub.prefix(12))… FAILED: \(error.localizedDescription)")
            }
            throw error
        }
    }

    static func loadNsec(forNpub npub: String) -> String? {
        if let shared = loadNsec(in: sharedNsecAccessGroup, forNpub: npub) {
            return shared
        }
        // Upgrading users still have the key in the private group until
        // migration copies it. Prefer that over reporting the key missing.
        if let legacy = loadNsec(in: legacyNsecAccessGroup, forNpub: npub) {
            return legacy
        }
        return load(service: nsecService, account: npub, synchronizableAny: true)
    }

    static func deleteNsec(forNpub npub: String) {
        delete(service: nsecService, account: npub, synchronizableAny: true, accessGroup: sharedNsecAccessGroup)
        deleteLegacyNsecCopies(forNpub: npub)
        delete(service: nsecService, account: npub, synchronizableAny: true)
    }

    /// Copy Patron nsecs out of the private group into the shared group.
    ///
    /// The private item is deleted only when the shared item already holds
    /// the same value, or after a fresh copy reads back equal. A failed
    /// copy leaves the private item, and `loadNsec` still finds it.
    /// When both groups already hold different values, both are kept: the
    /// shared value is what `loadNsec` returns, and the private value is
    /// not thrown away.
    static func migrateNsecsToSharedAccessGroup() {
        var migrated = 0
        var failed = 0
        var kept = 0
        for snapshot in legacyNsecSnapshots() {
            if let existing = loadNsec(in: sharedNsecAccessGroup, forNpub: snapshot.npub) {
                if existing == snapshot.nsec {
                    delete(service: nsecService, account: snapshot.npub, synchronizableAny: true, accessGroup: snapshot.group)
                    migrated += 1
                } else {
                    kept += 1
                }
                continue
            }
            do {
                try writeSharedNsec(snapshot.nsec, forNpub: snapshot.npub)
                guard loadNsec(in: sharedNsecAccessGroup, forNpub: snapshot.npub) == snapshot.nsec else {
                    failed += 1
                    logMigration("\(snapshot.npub.prefix(12))… shared copy did not read back; private key kept", error: true)
                    continue
                }
                delete(service: nsecService, account: snapshot.npub, synchronizableAny: true, accessGroup: snapshot.group)
                migrated += 1
                logMigration("\(snapshot.npub.prefix(12))… private group → shared group", error: false)
            } catch {
                failed += 1
                logMigration("\(snapshot.npub.prefix(12))… copy failed: \(error.localizedDescription); private key kept", error: true)
            }
        }
        if migrated > 0 || failed > 0 || kept > 0 {
            logMigration("\(migrated) copied, \(kept) kept in both groups, \(failed) failed", error: failed > 0)
        }
    }

    /// Verify — and repair — the storage attributes of every stored nsec.
    /// The target is AfterFirstUnlock + Synchronizable, in the shared group
    /// (see saveNsec). Items from earlier builds sit under WhenUnlocked or
    /// ThisDeviceOnly classes, or in the private access group, which
    /// respectively break locked-phone wrist signing, iCloud Keychain sync,
    /// and the Watch. Re-saving is the only reliable way to change these
    /// attributes (SecItemUpdate can't), and reading the value out requires
    /// the device to be unlocked — call this from foreground startup only.
    /// Runs every launch and logs a summary line: the read-back of each
    /// item's actual attributes is the proof, not a once-latched flag.
    @MainActor
    static func ensureNsecAccessibility() {
        migrateNsecsToSharedAccessGroup()
        let items = nsecItems(accessGroup: sharedNsecAccessGroup)
        if items.isEmpty {
            TrafficLogger.shared.log(.inbound, label: "Keychain Migrate", detail: "no nsec items stored in the shared group")
            return
        }

        let targetAccessible = kSecAttrAccessibleAfterFirstUnlock as String
        var migrated = 0
        var failed = 0
        for item in items {
            guard let npub = item[kSecAttrAccount as String] as? String else { continue }
            let accessible = (item[kSecAttrAccessible as String] as? String) ?? "?"
            let synced = (item[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue ?? false
            if accessible == targetAccessible && synced { continue }
            guard let nsec = loadNsec(in: sharedNsecAccessGroup, forNpub: npub) else {
                failed += 1
                TrafficLogger.shared.log(.error, label: "Keychain Migrate", detail: "\(npub.prefix(12))… \(accessible) unreadable; will retry next launch")
                continue
            }
            do {
                try saveNsec(nsec, forNpub: npub)
                migrated += 1
                TrafficLogger.shared.log(.inbound, label: "Keychain Migrate", detail: "\(npub.prefix(12))… \(accessible)\(synced ? "" : " local-only") → AfterFirstUnlock, iCloud-synced", npub: npub)
            } catch {
                failed += 1
                TrafficLogger.shared.log(.error, label: "Keychain Migrate", detail: "\(npub.prefix(12))… re-save failed: \(error.localizedDescription)")
            }
        }
        TrafficLogger.shared.log(
            failed > 0 ? .error : .inbound,
            label: "Keychain Migrate",
            detail: "\(items.count) nsec\(items.count == 1 ? "" : "s") checked, \(migrated) migrated, \(failed) failed"
        )
    }

    // MARK: - OpenRouter API Key Storage

    private static let openRouterService = "com.tollbooth.dpyc.PricingStudio.openrouter"
    private static let openRouterAccount = "api-key"

    /// Legacy Anthropic / xAI key slots — deleted on first launch after the
    /// OpenRouter cutover (issue #161). Kept private so nothing re-reads them.
    private static let legacyAnthropicService = "com.tollbooth.dpyc.PricingStudio.anthropic"
    private static let legacyXAIService = "com.tollbooth.dpyc.PricingStudio.xai"
    private static let legacyAPIKeyAccount = "api-key"

    static func saveOpenRouterAPIKey(_ key: String) throws {
        try save(data: Data(key.utf8), service: openRouterService, account: openRouterAccount)
    }

    static func loadOpenRouterAPIKey() -> String? {
        load(service: openRouterService, account: openRouterAccount)
    }

    static func deleteOpenRouterAPIKey() {
        delete(service: openRouterService, account: openRouterAccount)
    }

    // MARK: - Horizon API Key Storage

    private static let horizonService = "com.tollbooth.dpyc.PricingStudio.horizon"
    private static let horizonAccount = "api-key"

    static func saveHorizonAPIKey(_ key: String) throws {
        try save(data: Data(key.utf8), service: horizonService, account: horizonAccount)
    }

    static func loadHorizonAPIKey() -> String? {
        load(service: horizonService, account: horizonAccount)
    }

    static func deleteHorizonAPIKey() {
        delete(service: horizonService, account: horizonAccount)
    }

    /// Drop the pre-OpenRouter Anthropic and xAI keys once. Idempotent: a
    /// UserDefaults latch keeps subsequent launches from re-deleting a key the
    /// user might have re-entered under the old account names by accident.
    static func migrateLegacyProviderAPIKeysIfNeeded(defaults: UserDefaults = .standard) {
        let flag = "com.tollbooth.dpyc.PricingStudio.migratedOpenRouterAPIKey.v1"
        guard defaults.bool(forKey: flag) == false else { return }
        delete(service: legacyAnthropicService, account: legacyAPIKeyAccount)
        delete(service: legacyXAIService, account: legacyAPIKeyAccount)
        defaults.set(true, forKey: flag)
    }

    // MARK: - Retired credential cards

    /// Operators no longer issue or redeem credential cards (ncred1…). A card
    /// saved by an earlier Studio is a reusable credential, so it is deleted
    /// once, every account of the service, local and synced copies alike.
    static func removeSavedCredentialCardsIfNeeded(defaults: UserDefaults = .standard) {
        let flag = "com.tollbooth.dpyc.PricingStudio.removedCredentialCards.v1"
        guard defaults.bool(forKey: flag) == false else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.tollbooth.ncred",
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        SecItemDelete(query as CFDictionary)
        defaults.set(true, forKey: flag)
    }

    // MARK: - Generic Keychain Operations

    /// Queries match only non-synchronizable items unless told otherwise, so
    /// the delete-then-add MUST sweep both forms (`kSecAttrSynchronizableAny`)
    /// — otherwise migrating an item flips it back and forth between a local
    /// and a synced copy instead of replacing it.
    private static func save(
        data: Data,
        service: String,
        account: String,
        accessible: CFString? = nil,
        synchronizable: Bool = false,
        accessGroup: String? = nil
    ) throws {
        var deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        deleteQuery[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        if let accessGroup {
            deleteQuery[kSecAttrAccessGroup as String] = accessGroup
        }
        SecItemDelete(deleteQuery as CFDictionary)

        var addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
        ]
        if let accessible {
            addQuery[kSecAttrAccessible as String] = accessible
        }
        if synchronizable {
            addQuery[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
        }
        if let accessGroup {
            addQuery[kSecAttrAccessGroup as String] = accessGroup
        }
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status)
        }
    }

    private static func loadData(
        service: String,
        account: String,
        synchronizableAny: Bool = false,
        accessGroup: String? = nil
    ) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if synchronizableAny {
            query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        }
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return data
    }

    private static func load(
        service: String,
        account: String,
        synchronizableAny: Bool = false,
        accessGroup: String? = nil
    ) -> String? {
        guard let data = loadData(service: service, account: account, synchronizableAny: synchronizableAny, accessGroup: accessGroup) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(
        service: String,
        account: String,
        synchronizableAny: Bool = false,
        accessGroup: String? = nil
    ) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if synchronizableAny {
            query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        }
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        SecItemDelete(query as CFDictionary)
    }

    private static func writeSharedNsec(_ nsec: String, forNpub npub: String) throws {
        try save(
            data: Data(nsec.utf8),
            service: nsecService,
            account: npub,
            accessible: kSecAttrAccessibleAfterFirstUnlock,
            synchronizable: true,
            accessGroup: sharedNsecAccessGroup
        )
    }

    private static func loadNsec(in accessGroup: String, forNpub npub: String) -> String? {
        load(service: nsecService, account: npub, synchronizableAny: true, accessGroup: accessGroup)
    }

    /// Remove a pre-sharing copy without touching the shared item.
    /// An unscoped delete is not used: once the shared group is the default,
    /// that delete would remove the key the Watch just became able to read.
    private static func deleteLegacyNsecCopies(forNpub npub: String) {
        delete(service: nsecService, account: npub, synchronizableAny: true, accessGroup: legacyNsecAccessGroup)
        guard let group = defaultAccessGroup(forNpub: npub), group != sharedNsecAccessGroup else { return }
        delete(service: nsecService, account: npub, synchronizableAny: true, accessGroup: group)
    }

    private static func defaultAccessGroup(forNpub npub: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: nsecService,
            kSecAttrAccount as String: npub,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let attrs = result as? [String: Any] else { return nil }
        return attrs[kSecAttrAccessGroup as String] as? String
    }

    private struct NsecSnapshot {
        let npub: String
        let nsec: String
        let group: String
    }

    /// Private-group nsecs. The explicit legacy group is queried, and so is
    /// the default group, because a pre-sharing item was stored with no
    /// access group and therefore landed in whichever group was then default.
    private static func legacyNsecSnapshots() -> [NsecSnapshot] {
        var snapshots: [NsecSnapshot] = []
        var seen = Set<String>()
        func append(_ items: [[String: Any]], fallbackGroup: String?) {
            for item in items {
                guard let npub = item[kSecAttrAccount as String] as? String,
                      let data = item[kSecValueData as String] as? Data,
                      let nsec = String(data: data, encoding: .utf8) else { continue }
                let group = (item[kSecAttrAccessGroup as String] as? String) ?? fallbackGroup
                guard let group, group != sharedNsecAccessGroup else { continue }
                guard seen.insert(npub + "\u{0}" + group).inserted else { continue }
                snapshots.append(NsecSnapshot(npub: npub, nsec: nsec, group: group))
            }
        }
        append(nsecItems(accessGroup: legacyNsecAccessGroup), fallbackGroup: legacyNsecAccessGroup)
        append(nsecItems(accessGroup: nil), fallbackGroup: nil)
        return snapshots
    }

    private static func nsecItems(accessGroup: String?) -> [[String: Any]] {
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
        return items
    }

    private static func logMigration(_ detail: String, error: Bool) {
        Task { @MainActor in
            TrafficLogger.shared.log(error ? .error : .inbound, label: "Keychain Migrate", detail: detail)
        }
    }
}

enum KeychainError: LocalizedError {
    case saveFailed(OSStatus)
    case sharedReadBackFailed

    var errorDescription: String? {
        switch self {
        case .saveFailed(let status):
            return "Keychain save failed with status \(status)"
        case .sharedReadBackFailed:
            return "Keychain save did not read back from the shared access group"
        }
    }
}

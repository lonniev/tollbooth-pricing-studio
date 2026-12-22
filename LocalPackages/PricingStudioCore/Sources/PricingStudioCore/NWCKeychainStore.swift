#if canImport(Security)
import Foundation
import Security

/// iOS / macOS Keychain storage for NWC entries.
///
/// Each entry is its own generic-password item:
///   service  = `com.tollbooth.dpyc.PricingStudio.nwc`
///   account  = `<patron npub>#<entry id>`
///
/// Items are AfterFirstUnlock and Synchronizable so iCloud Keychain can carry
/// them between the owner's iPhone and iPad, matching patron nsec sync.
/// They are **not** written to `PatronKeychain.sharedAccessGroup`. That group
/// is shared with Pricing Studio Watch, which has no NWC role.
///
/// An existing item is updated in place. The previous value stays until the
/// new value is stored successfully.
public struct NWCKeychainStore: NWCStore, @unchecked Sendable {
    public static let service = "com.tollbooth.dpyc.PricingStudio.nwc"

    var itemAdd: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    var itemUpdate: (CFDictionary, CFDictionary) -> OSStatus = { SecItemUpdate($0, $1) }
    var itemCopy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = {
        SecItemCopyMatching($0, $1)
    }

    public init() {}

    public func list(patronNpub: String) throws -> [NWCEntry] {
        try allRecords()
            .map(\.entry)
            .filter { $0.patronNpub == patronNpub }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func record(patronNpub: String, entryId: String) throws -> (entry: NWCEntry, connectionURI: String)? {
        guard let data = try loadData(account: account(patronNpub, entryId)) else { return nil }
        let stored = try JSONDecoder().decode(NWCStoredRecord.self, from: data)
        return (stored.entry, stored.connectionURI)
    }

    public func save(entry: NWCEntry, connectionURI: String) throws {
        let payload = try JSONEncoder().encode(NWCStoredRecord(entry: entry, connectionURI: connectionURI))
        let account = account(entry.patronNpub, entry.id)
        if try itemExists(account: account) {
            try updateItem(account: account, payload: payload)
        } else {
            try addItem(account: account, payload: payload)
        }
    }

    public func delete(patronNpub: String, entryId: String) throws {
        deleteItem(account: account(patronNpub, entryId))
    }

    /// Attributes of one stored item, for tests that prove the Watch group is unused.
    public func itemAttributes(patronNpub: String, entryId: String) -> [String: Any]? {
        var query = baseQuery(account: account(patronNpub, entryId))
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard copyMatching(query, result: &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    /// True when a copy of this entry exists in the Watch shared access group.
    public func isPresentInSharedWatchGroup(patronNpub: String, entryId: String) -> Bool {
        var query = baseQuery(account: account(patronNpub, entryId))
        query[kSecAttrAccessGroup as String] = PatronKeychain.sharedAccessGroup
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return copyMatching(query, result: nil) == errSecSuccess
    }

    public func deleteAllForTests() {
        var query = baseQuery()
        deleteMatching(query)
    }

    private func allRecords() throws -> [NWCStoredRecord] {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        let status = copyMatching(query, result: &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw NWCKeychainError.loadFailed(status) }
        let blobs: [Data]
        if let many = result as? [Data] {
            blobs = many
        } else if let one = result as? Data {
            blobs = [one]
        } else {
            return []
        }
        return try blobs.map { try JSONDecoder().decode(NWCStoredRecord.self, from: $0) }
    }

    private func loadData(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = copyMatching(query, result: &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NWCKeychainError.loadFailed(status) }
        return result as? Data
    }

    private func itemExists(account: String) throws -> Bool {
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = copyMatching(query, result: nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw NWCKeychainError.loadFailed(status) }
        return true
    }

    private func updateItem(account: String, payload: Data) throws {
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: payload,
        ]
        var status = itemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecParam || status == errSecMissingEntitlement {
            var local = query
            local.removeValue(forKey: kSecAttrSynchronizable as String)
            status = itemUpdate(local as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw NWCKeychainError.saveFailed(status)
        }
    }

    private func addItem(account: String, payload: Data) throws {
        var add = baseQuery(account: account)
        add[kSecValueData as String] = payload
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
        var status = itemAdd(add as CFDictionary)
        // Unsigned `swift test` on macOS has no iCloud Keychain entitlement.
        // Production iPhone and iPad builds keep the synchronizable item.
        if status == errSecMissingEntitlement || status == errSecParam {
            add.removeValue(forKey: kSecAttrSynchronizable as String)
            status = itemAdd(add as CFDictionary)
        }
        if status == errSecDuplicateItem {
            try updateItem(account: account, payload: payload)
            return
        }
        guard status == errSecSuccess else {
            throw NWCKeychainError.saveFailed(status)
        }
    }

    private func deleteItem(account: String) {
        deleteMatching(baseQuery(account: account))
    }

    private func baseQuery(account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        if let account {
            query[kSecAttrAccount as String] = account
        }
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    /// macOS file-based Keychain rejects `kSecAttrSynchronizableAny` with
    /// `errSecParam`. Retry without that attribute so unsigned `swift test`
    /// can still read items saved by the entitlement fallback.
    private func copyMatching(_ query: [String: Any], result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        let status = itemCopy(query as CFDictionary, result)
        guard status == errSecParam || status == errSecMissingEntitlement else { return status }
        var local = query
        local.removeValue(forKey: kSecAttrSynchronizable as String)
        return itemCopy(local as CFDictionary, result)
    }

    private func deleteMatching(_ query: [String: Any]) {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecParam || status == errSecMissingEntitlement else { return }
        var local = query
        local.removeValue(forKey: kSecAttrSynchronizable as String)
        SecItemDelete(local as CFDictionary)
    }

    private func account(_ patronNpub: String, _ entryId: String) -> String {
        "\(patronNpub)#\(entryId)"
    }
}

public enum NWCKeychainError: Error, Equatable, LocalizedError, Sendable {
    case saveFailed(OSStatus)
    case loadFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .saveFailed: return "Could not save the NWC connection"
        case .loadFailed: return "Could not read NWC connections"
        }
    }
}
#endif

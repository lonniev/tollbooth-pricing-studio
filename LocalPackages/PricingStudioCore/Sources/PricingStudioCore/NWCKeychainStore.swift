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
public struct NWCKeychainStore: NWCStore {
    public static let service = "com.tollbooth.dpyc.PricingStudio.nwc"

    public init() {}

    public func list(patronNpub: String) throws -> [NWCEntry] {
        try allRecords()
            .map(\.entry)
            .filter { $0.patronNpub == patronNpub }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func record(patronNpub: String, entryId: String) throws -> (entry: NWCEntry, connectionURI: String)? {
        guard let data = loadData(account: account(patronNpub, entryId)),
              let stored = try? JSONDecoder().decode(NWCStoredRecord.self, from: data) else {
            return nil
        }
        return (stored.entry, stored.connectionURI)
    }

    public func save(entry: NWCEntry, connectionURI: String) throws {
        let payload = try JSONEncoder().encode(NWCStoredRecord(entry: entry, connectionURI: connectionURI))
        let account = account(entry.patronNpub, entry.id)
        deleteItem(account: account)

        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecValueData as String: payload,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NWCKeychainError.saveFailed(status)
        }
    }

    public func delete(patronNpub: String, entryId: String) throws {
        deleteItem(account: account(patronNpub, entryId))
    }

    /// Attributes of one stored item, for tests that prove the Watch group is unused.
    public func itemAttributes(patronNpub: String, entryId: String) -> [String: Any]? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account(patronNpub, entryId),
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    /// True when a copy of this entry exists in the Watch shared access group.
    public func isPresentInSharedWatchGroup(patronNpub: String, entryId: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account(patronNpub, entryId),
            kSecAttrAccessGroup as String: PatronKeychain.sharedAccessGroup,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    public func deleteAllForTests() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func allRecords() throws -> [NWCStoredRecord] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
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
        return blobs.compactMap { try? JSONDecoder().decode(NWCStoredRecord.self, from: $0) }
    }

    private func loadData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private func deleteItem(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        SecItemDelete(query as CFDictionary)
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

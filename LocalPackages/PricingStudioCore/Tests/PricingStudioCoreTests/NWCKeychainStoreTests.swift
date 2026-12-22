#if canImport(Security)
import Security
import XCTest
@testable import PricingStudioCore

final class NWCKeychainStoreTests: XCTestCase {

    private var fake = FakeNWCKeychain()
    private var store = NWCKeychainStore()
    private let patronA = "npub1nwcpatronaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let patronB = "npub1nwcpatronbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    override func setUp() {
        fake = FakeNWCKeychain()
        store = NWCKeychainStore()
        store.itemAdd = { [fake] in fake.add($0) }
        store.itemUpdate = { [fake] in fake.update($0, $1) }
        store.itemCopy = { [fake] in fake.copy($0, $1) }
        store.itemDelete = { [fake] in fake.delete($0) }
    }

    func testSaveListAndIsolatePatrons() throws {
        let uriA = try NWCFixtures.uri()
        let entryA = NWCEntry(patronNpub: patronA, name: "Agent wallet", walletName: "Zeus", lastTestSucceeded: true)
        let entryB = NWCEntry(patronNpub: patronB, name: "Other", walletName: "Alby Hub", lastTestSucceeded: true)
        try store.save(entry: entryA, connectionURI: uriA)
        try store.save(entry: entryB, connectionURI: uriA)

        XCTAssertEqual(try store.list(patronNpub: patronA).map(\.name), ["Agent wallet"])
        XCTAssertEqual(try store.list(patronNpub: patronB).map(\.name), ["Other"])
        XCTAssertEqual(try store.record(patronNpub: patronA, entryId: entryA.id)?.connectionURI, uriA)
    }

    func testRenameReplaceRemoveOneWithoutAffectingOthers() throws {
        var first = NWCEntry(patronNpub: patronA, name: "One")
        let second = NWCEntry(patronNpub: patronA, name: "Two")
        try store.save(entry: first, connectionURI: try NWCFixtures.uri())
        try store.save(entry: second, connectionURI: try NWCFixtures.uri())

        first.name = "Renamed"
        try store.save(entry: first, connectionURI: try NWCFixtures.uri())
        try store.delete(patronNpub: patronA, entryId: second.id)

        let remaining = try store.list(patronNpub: patronA)
        XCTAssertEqual(remaining.map(\.name), ["Renamed"])
        XCTAssertNil(try store.record(patronNpub: patronA, entryId: second.id))
    }

    func testFailedUpdateKeepsPreviousConnection() throws {
        let original = try NWCFixtures.uri()
        let entry = NWCEntry(patronNpub: patronA, name: "Agent wallet")
        try store.save(entry: entry, connectionURI: original)

        store.itemUpdate = { _, _ in errSecAuthFailed }
        XCTAssertThrowsError(try store.save(entry: entry, connectionURI: original + "&lud16=other@example.com"))

        XCTAssertEqual(try store.record(patronNpub: patronA, entryId: entry.id)?.connectionURI, original)
        XCTAssertEqual(try store.list(patronNpub: patronA).map(\.id), [entry.id])
    }

    func testSuccessfulReplaceUpdatesStoredConnection() throws {
        let original = try NWCFixtures.uri()
        let replacement = original + "&lud16=agent@example.com"
        let entry = NWCEntry(patronNpub: patronA, name: "Agent wallet")
        try store.save(entry: entry, connectionURI: original)
        try store.save(entry: entry, connectionURI: replacement)

        XCTAssertEqual(try store.record(patronNpub: patronA, entryId: entry.id)?.connectionURI, replacement)
    }

    func testSavePassesSynchronizableAfterFirstUnlock() throws {
        let entry = NWCEntry(patronNpub: patronA, name: "Synced")
        try store.save(entry: entry, connectionURI: try NWCFixtures.uri())

        let add = try XCTUnwrap(fake.addCalls.first)
        XCTAssertTrue(FakeNWCKeychain.isSynchronizable(add[kSecAttrSynchronizable as String]))
        XCTAssertEqual(
            add[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlock as String
        )
        XCTAssertNil(add[kSecAttrAccessGroup as String])

        let attrs = try XCTUnwrap(store.itemAttributes(patronNpub: patronA, entryId: entry.id))
        XCTAssertEqual((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(
            attrs[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlock as String
        )
        XCTAssertNotEqual(attrs[kSecAttrAccessGroup as String] as? String, PatronKeychain.sharedAccessGroup)
        XCTAssertFalse(store.isPresentInSharedWatchGroup(patronNpub: patronA, entryId: entry.id))
    }

    func testRenameUpdatesTheNameAndKeepsTheConnectionString() throws {
        let uri = try NWCFixtures.uri()
        var entry = NWCEntry(patronNpub: patronA, name: "Original")
        try store.save(entry: entry, connectionURI: uri)

        entry.name = "Renamed"
        try store.save(entry: entry, connectionURI: uri)

        XCTAssertEqual(try store.list(patronNpub: patronA).map(\.name), ["Renamed"])
        XCTAssertEqual(try store.record(patronNpub: patronA, entryId: entry.id)?.connectionURI, uri)
        let attrs = try XCTUnwrap(store.itemAttributes(patronNpub: patronA, entryId: entry.id))
        XCTAssertEqual((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(
            attrs[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlock as String
        )
        XCTAssertFalse(store.isPresentInSharedWatchGroup(patronNpub: patronA, entryId: entry.id))
    }

    func testDeleteRemovesTheStoredConnectionString() throws {
        let uri = try NWCFixtures.uri()
        let entry = NWCEntry(patronNpub: patronA, name: "Drop")
        try store.save(entry: entry, connectionURI: uri)
        try store.delete(patronNpub: patronA, entryId: entry.id)

        XCTAssertNil(try store.record(patronNpub: patronA, entryId: entry.id))
        XCTAssertTrue(try store.list(patronNpub: patronA).isEmpty)
        XCTAssertNil(store.itemAttributes(patronNpub: patronA, entryId: entry.id))
    }

    func testFailedSynchronizableSaveDoesNotRetryWithoutSync() throws {
        fake.failNextAdd = errSecMissingEntitlement
        let entry = NWCEntry(patronNpub: patronA, name: "Synced")

        XCTAssertThrowsError(try store.save(entry: entry, connectionURI: try NWCFixtures.uri())) { error in
            XCTAssertEqual(error as? NWCKeychainError, .saveFailed(errSecMissingEntitlement))
        }
        XCTAssertEqual(fake.addCalls.count, 1)
        XCTAssertTrue(FakeNWCKeychain.isSynchronizable(fake.addCalls[0][kSecAttrSynchronizable as String]))
        XCTAssertTrue(fake.items.isEmpty)
        XCTAssertNil(try store.record(patronNpub: patronA, entryId: entry.id))
    }
}

/// In-memory stand-in for SecItem APIs. Unsigned macOS `swift test` cannot
/// write synchronizable Keychain items, so these tests observe the attributes
/// the store passes rather than the live Keychain.
final class FakeNWCKeychain: @unchecked Sendable {
    struct Item {
        var service: String
        var account: String
        var data: Data
        var accessible: String?
        var synchronizable: Bool
        var accessGroup: String?
    }

    var items: [Item] = []
    var addCalls: [[String: Any]] = []
    var failNextAdd: OSStatus?

    func add(_ dictionary: CFDictionary) -> OSStatus {
        let query = Self.dictionary(dictionary)
        addCalls.append(query)
        if let failNextAdd {
            self.failNextAdd = nil
            return failNextAdd
        }
        guard let service = query[kSecAttrService as String] as? String,
              let account = query[kSecAttrAccount as String] as? String,
              let data = query[kSecValueData as String] as? Data else {
            return errSecParam
        }
        if items.contains(where: { $0.service == service && $0.account == account }) {
            return errSecDuplicateItem
        }
        items.append(
            Item(
                service: service,
                account: account,
                data: data,
                accessible: query[kSecAttrAccessible as String] as? String,
                synchronizable: Self.isTrue(query[kSecAttrSynchronizable as String]),
                accessGroup: query[kSecAttrAccessGroup as String] as? String
            )
        )
        return errSecSuccess
    }

    func update(_ queryDictionary: CFDictionary, _ attributesDictionary: CFDictionary) -> OSStatus {
        let query = Self.dictionary(queryDictionary)
        let attributes = Self.dictionary(attributesDictionary)
        guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
        let matches = matchingIndices(query)
        guard let index = matches.first else { return errSecItemNotFound }
        items[index].data = data
        return errSecSuccess
    }

    func copy(_ dictionary: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        let query = Self.dictionary(dictionary)
        let matches = matchingIndices(query).map { items[$0] }
        guard !matches.isEmpty else { return errSecItemNotFound }

        let wantsData = Self.isTrue(query[kSecReturnData as String])
        let wantsAttrs = Self.isTrue(query[kSecReturnAttributes as String])
        let limitAll = Self.isMatchLimitAll(query[kSecMatchLimit as String])

        if result == nil {
            return errSecSuccess
        }
        if wantsData && !wantsAttrs {
            if limitAll {
                result?.pointee = matches.map(\.data) as AnyObject
            } else {
                result?.pointee = matches[0].data as AnyObject
            }
            return errSecSuccess
        }
        if wantsAttrs {
            result?.pointee = attributes(for: matches[0]) as AnyObject
            return errSecSuccess
        }
        return errSecSuccess
    }

    func delete(_ dictionary: CFDictionary) -> OSStatus {
        let query = Self.dictionary(dictionary)
        let matches = Set(matchingIndices(query))
        guard !matches.isEmpty else { return errSecItemNotFound }
        items = items.enumerated().compactMap { matches.contains($0.offset) ? nil : $0.element }
        return errSecSuccess
    }

    private func matchingIndices(_ query: [String: Any]) -> [Int] {
        items.indices.filter { index in
            let item = items[index]
            if let service = query[kSecAttrService as String] as? String, item.service != service {
                return false
            }
            if let account = query[kSecAttrAccount as String] as? String, item.account != account {
                return false
            }
            if let group = query[kSecAttrAccessGroup as String] as? String, item.accessGroup != group {
                return false
            }
            if let sync = query[kSecAttrSynchronizable as String] {
                if Self.isAny(sync) {
                    return true
                }
                if Self.isTrue(sync) != item.synchronizable {
                    return false
                }
            }
            return true
        }
    }

    private func attributes(for item: Item) -> [String: Any] {
        var attrs: [String: Any] = [
            kSecAttrService as String: item.service,
            kSecAttrAccount as String: item.account,
            kSecAttrSynchronizable as String: item.synchronizable,
        ]
        if let accessible = item.accessible {
            attrs[kSecAttrAccessible as String] = accessible
        }
        if let accessGroup = item.accessGroup {
            attrs[kSecAttrAccessGroup as String] = accessGroup
        }
        return attrs
    }

    private static func dictionary(_ value: CFDictionary) -> [String: Any] {
        (value as NSDictionary) as? [String: Any] ?? [:]
    }

    static func isSynchronizable(_ value: Any?) -> Bool {
        isTrue(value)
    }

    private static func isTrue(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    private static func isAny(_ value: Any) -> Bool {
        if let string = value as? String {
            return string == (kSecAttrSynchronizableAny as String)
        }
        return CFEqual(value as CFTypeRef, kSecAttrSynchronizableAny)
    }

    private static func isMatchLimitAll(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let string = value as? String {
            return string == (kSecMatchLimitAll as String)
        }
        return CFEqual(value as CFTypeRef, kSecMatchLimitAll)
    }
}
#endif

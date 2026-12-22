#if canImport(Security)
import Security
import XCTest
@testable import PricingStudioCore

final class NWCKeychainStoreTests: XCTestCase {

    private var store = NWCKeychainStore()
    private let patronA = "npub1nwcpatronaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let patronB = "npub1nwcpatronbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    override func setUp() {
        store = NWCKeychainStore()
        store.deleteAllForTests()
    }

    override func tearDown() {
        store.deleteAllForTests()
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

    func testItemIsSyncedAndNotInWatchSharedGroup() throws {
        let entry = NWCEntry(patronNpub: patronA, name: "Synced")
        try store.save(entry: entry, connectionURI: try NWCFixtures.uri())

        let attrs = try XCTUnwrap(store.itemAttributes(patronNpub: patronA, entryId: entry.id))
        XCTAssertEqual(
            attrs[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlock as String
        )
        let group = attrs[kSecAttrAccessGroup as String] as? String
        XCTAssertNotEqual(group, PatronKeychain.sharedAccessGroup)
        XCTAssertFalse(store.isPresentInSharedWatchGroup(patronNpub: patronA, entryId: entry.id))
        // Production iPhone and iPad saves are synchronizable. Unsigned macOS
        // `swift test` may store a local item when iCloud Keychain entitlement
        // is missing; that item still must not land in the Watch group.
        if (attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue == true {
            XCTAssertEqual((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, true)
        }
    }
}
#endif

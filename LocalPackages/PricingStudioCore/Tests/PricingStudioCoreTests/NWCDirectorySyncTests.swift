import XCTest
@testable import PricingStudioCore

final class NWCDirectorySyncTests: XCTestCase {

    private let patron = "npub1nwcpatronaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

    func testSyncPayloadContainsOnlyIdsAndNames() throws {
        let entries = [
            NWCDirectoryEntry(id: "b", name: "Second"),
            NWCDirectoryEntry(id: "a", name: "First"),
        ]
        let json = try NWCDirectoryPayload.syncJSON(patronNpub: patron, entries: entries)
        XCTAssertTrue(json.contains("\"id\""))
        XCTAssertTrue(json.contains("\"name\""))
        XCTAssertTrue(json.contains(patron))
        XCTAssertFalse(json.contains("nostr+walletconnect"))
        XCTAssertFalse(json.contains("secret="))
        XCTAssertFalse(json.contains("connectionURI"))
        XCTAssertFalse(NWCDirectoryPayload.containsConnectionMaterial(json))

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["npub", "entries"])
        let rows = try XCTUnwrap(object["entries"] as? [[String: Any]])
        for row in rows {
            XCTAssertEqual(Set(row.keys), ["id", "name"])
        }
    }

    func testPayloadRefusesAConnectionString() throws {
        let uri = try NWCFixtures.uri()
        XCTAssertThrowsError(
            try NWCDirectoryPayload.syncJSON(
                patronNpub: patron,
                entries: [NWCDirectoryEntry(id: "1", name: uri)]
            )
        )
        XCTAssertThrowsError(
            try NWCDirectoryPayload.decodeList(
                "{\"success\":true,\"entries\":[{\"id\":\"1\",\"name\":\"\(uri)\"}],\"removed_ids\":[]}"
            )
        )
    }

    func testDecodeListReadsEntriesAndRemovedIds() throws {
        let snapshot = try NWCDirectoryPayload.decodeList(
            """
            {"success":true,"entries":[{"id":"keep","name":"Desk wallet"}],"removed_ids":["gone"]}
            """
        )
        XCTAssertEqual(snapshot.entries, [NWCDirectoryEntry(id: "keep", name: "Desk wallet")])
        XCTAssertEqual(snapshot.removedIds, ["gone"])
    }

    func testOpenAppliesFrontendRenameAndKeepsTheConnectionString() async throws {
        let store = InMemoryNWCStore()
        let uri = try NWCFixtures.uri()
        let entry = NWCEntry(id: "entry-1", patronNpub: patron, name: "Old name")
        try store.save(entry: entry, connectionURI: uri)

        let client = FakeNWCDirectoryClient(
            snapshot: NWCDirectorySnapshot(
                entries: [NWCDirectoryEntry(id: "entry-1", name: "Desk wallet")]
            )
        )
        let pending = pendingStore()
        pending.recordSuccess(entries: [NWCDirectoryEntry(id: "entry-1", name: "Old name")], patronNpub: patron)

        let log = LogSink()
        let sync = NWCDirectorySync(store: store, client: client, pending: pending, log: { log.append($0) })
        let outcome = await sync.refreshOnOpen(patronNpub: patron)

        XCTAssertFalse(outcome.pendingUpload)
        XCTAssertEqual(outcome.entries.map(\.name), ["Desk wallet"])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: "entry-1"), uri)
        XCTAssertEqual(client.synced.last?.map(\.name), ["Desk wallet"])
        XCTAssertFalse(log.joined.contains(uri))
        XCTAssertFalse(log.joined.contains(NWCFixtures.clientSecret))
        XCTAssertFalse(client.logged.contains(uri))
    }

    func testOpenDeletesEntriesTheFrontendRemovedIncludingTheConnectionString() async throws {
        let store = InMemoryNWCStore()
        let keepURI = try NWCFixtures.uri()
        let dropURI = try NWCFixtures.uri()
        try store.save(entry: NWCEntry(id: "keep", patronNpub: patron, name: "Keep"), connectionURI: keepURI)
        try store.save(entry: NWCEntry(id: "drop", patronNpub: patron, name: "Drop"), connectionURI: dropURI)

        let client = FakeNWCDirectoryClient(
            snapshot: NWCDirectorySnapshot(
                entries: [NWCDirectoryEntry(id: "keep", name: "Keep")],
                removedIds: ["drop"]
            )
        )
        let sync = NWCDirectorySync(store: store, client: client, pending: pendingStore())
        let outcome = await sync.refreshOnOpen(patronNpub: patron)

        XCTAssertEqual(outcome.entries.map(\.id), ["keep"])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: "keep"), keepURI)
        XCTAssertNil(store.storedURI(patronNpub: patron, entryId: "drop"))
        XCTAssertEqual(Set(client.synced.last?.map(\.id) ?? []), ["keep"])
    }

    func testFailedUploadKeepsTheLocalChangeAndRetriesOnTheNextOpen() async throws {
        let store = InMemoryNWCStore()
        let uri = try NWCFixtures.uri()
        try store.save(entry: NWCEntry(id: "entry-1", patronNpub: patron, name: "Local rename"), connectionURI: uri)

        let client = FakeNWCDirectoryClient(
            snapshot: NWCDirectorySnapshot(
                entries: [NWCDirectoryEntry(id: "entry-1", name: "Old name")]
            )
        )
        client.failSync = true
        let pending = pendingStore()
        pending.recordSuccess(entries: [NWCDirectoryEntry(id: "entry-1", name: "Old name")], patronNpub: patron)

        let sync = NWCDirectorySync(store: store, client: client, pending: pending)
        let failed = await sync.syncAfterLocalChange(patronNpub: patron)
        XCTAssertTrue(failed.pendingUpload)
        XCTAssertEqual(try store.list(patronNpub: patron).map(\.name), ["Local rename"])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: "entry-1"), uri)
        XCTAssertTrue(pending.isPending(patronNpub: patron))

        client.failSync = false
        let retried = await sync.refreshOnOpen(patronNpub: patron)
        XCTAssertFalse(retried.pendingUpload)
        XCTAssertEqual(retried.entries.map(\.name), ["Local rename"])
        XCTAssertEqual(client.synced.last?.map(\.name), ["Local rename"])
        XCTAssertFalse(pending.isPending(patronNpub: patron))
    }

    func testFailedListDoesNotUploadAndKeepsLocalEntries() async throws {
        let store = InMemoryNWCStore()
        let uri = try NWCFixtures.uri()
        try store.save(entry: NWCEntry(id: "entry-1", patronNpub: patron, name: "Local"), connectionURI: uri)

        let client = FakeNWCDirectoryClient(snapshot: NWCDirectorySnapshot(entries: []))
        client.failList = true
        let pending = pendingStore()
        let sync = NWCDirectorySync(store: store, client: client, pending: pending)

        let outcome = await sync.refreshOnOpen(patronNpub: patron)
        XCTAssertTrue(outcome.pendingUpload)
        XCTAssertEqual(outcome.entries.map(\.name), ["Local"])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: "entry-1"), uri)
        XCTAssertTrue(client.synced.isEmpty)
        XCTAssertTrue(pending.isPending(patronNpub: patron))
    }

    func testUnknownRemoteIdsAreNotCreatedLocally() async throws {
        let store = InMemoryNWCStore()
        let client = FakeNWCDirectoryClient(
            snapshot: NWCDirectorySnapshot(
                entries: [NWCDirectoryEntry(id: "remote-only", name: "From the site")]
            )
        )
        let sync = NWCDirectorySync(store: store, client: client, pending: pendingStore())
        let outcome = await sync.refreshOnOpen(patronNpub: patron)

        XCTAssertTrue(outcome.entries.isEmpty)
        XCTAssertEqual(client.synced.last, [])
    }

    func testLocalAddUploadsTheFullIdAndNameSet() async throws {
        let store = InMemoryNWCStore()
        try store.save(
            entry: NWCEntry(id: "one", patronNpub: patron, name: "One"),
            connectionURI: try NWCFixtures.uri()
        )
        try store.save(
            entry: NWCEntry(id: "two", patronNpub: patron, name: "Two"),
            connectionURI: try NWCFixtures.uri()
        )
        let client = FakeNWCDirectoryClient(snapshot: NWCDirectorySnapshot(entries: []))
        let sync = NWCDirectorySync(store: store, client: client, pending: pendingStore())

        let outcome = await sync.syncAfterLocalChange(patronNpub: patron)
        XCTAssertFalse(outcome.pendingUpload)
        XCTAssertEqual(Set(client.synced.last?.map(\.id) ?? []), ["one", "two"])
        XCTAssertEqual(Set(client.synced.last?.map(\.name) ?? []), ["One", "Two"])
        let encoded = try NWCDirectoryPayload.syncJSON(
            patronNpub: patron,
            entries: client.synced.last ?? []
        )
        XCTAssertFalse(encoded.contains("nostr+walletconnect"))
        XCTAssertFalse(encoded.contains(NWCFixtures.clientSecret))
    }

    private func pendingStore() -> NWCDirectoryPendingStore {
        let suite = "NWCDirectorySyncTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return NWCDirectoryPendingStore(defaults: defaults)
    }
}

final class FakeNWCDirectoryClient: NWCDirectoryClient, @unchecked Sendable {
    var snapshot: NWCDirectorySnapshot
    var failList = false
    var failSync = false
    var synced: [[NWCDirectoryEntry]] = []
    var logged = ""

    init(snapshot: NWCDirectorySnapshot) {
        self.snapshot = snapshot
    }

    func list(patronNpub: String) async throws -> NWCDirectorySnapshot {
        logged += patronNpub
        if failList { throw NWCDirectoryFailure.rejected("unreachable") }
        return snapshot
    }

    func sync(patronNpub: String, entries: [NWCDirectoryEntry]) async throws {
        logged += patronNpub
        for entry in entries {
            logged += entry.id + entry.name
        }
        if failSync { throw NWCDirectoryFailure.rejected("unreachable") }
        synced.append(entries)
        snapshot = NWCDirectorySnapshot(entries: entries, removedIds: [])
    }
}

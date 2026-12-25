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
                "{\"success\":true,\"total\":1,\"limit\":20,\"offset\":0,\"rows\":[{\"id\":\"1\",\"name\":\"\(uri)\",\"updated_at\":1}],\"removed_ids\":[]}"
            )
        )
    }

    func testDecodeListReadsAgenticPayRowsAndRemovedIds() throws {
        let page = try NWCDirectoryPayload.decodeListPage(
            """
            {"success":true,"total":1,"limit":20,"offset":0,"rows":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"Desk wallet","updated_at":1734890000}],"removed_ids":["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"],"removed_total":1,"removed_limit":20,"removed_offset":0}
            """
        )
        XCTAssertEqual(page.total, 1)
        XCTAssertEqual(page.limit, 20)
        XCTAssertEqual(page.offset, 0)
        XCTAssertEqual(page.removedTotal, 1)
        XCTAssertEqual(page.removedLimit, 20)
        XCTAssertEqual(page.removedOffset, 0)
        XCTAssertEqual(
            page.entries,
            [NWCDirectoryEntry(id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", name: "Desk wallet")]
        )
        XCTAssertEqual(page.removedIds, ["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"])
    }

    func testDecodeListDoesNotTreatMissingRowsAsEmpty() {
        XCTAssertThrowsError(
            try NWCDirectoryPayload.decodeList(
                #"{"success":true,"entries":[{"id":"keep","name":"Desk wallet"}],"removed_ids":[]}"#
            )
        )
    }

    func testDecodeListUnwrapsResultAndMCPTextWrappers() throws {
        let body = #"{"success":true,"total":1,"limit":100,"offset":0,"rows":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"Desk wallet","updated_at":9}],"removed_ids":[]}"#
        let wrapped = try NWCDirectoryPayload.decodeList(#"{"result":\#(body)}"#)
        XCTAssertEqual(wrapped.entries.map(\.name), ["Desk wallet"])

        let quoted = String(data: try JSONEncoder().encode(body), encoding: .utf8)!
        let content = try NWCDirectoryPayload.decodeList(
            #"[{"type":"text","text":\#(quoted)}]"#
        )
        XCTAssertEqual(content.entries.map(\.name), ["Desk wallet"])
    }

    func testCollectPagesReadsEveryAgenticPayPage() throws {
        let first = try NWCDirectoryPayload.decodeListPage(
            """
            {"success":true,"total":3,"limit":2,"offset":0,"rows":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"One","updated_at":1},{"id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","name":"Two","updated_at":2}],"removed_ids":["cccccccc-cccc-4ccc-8ccc-cccccccccccc"]}
            """
        )
        let second = try NWCDirectoryPayload.decodeListPage(
            """
            {"success":true,"total":3,"limit":2,"offset":2,"rows":[{"id":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","name":"Three","updated_at":3}],"removed_ids":["cccccccc-cccc-4ccc-8ccc-cccccccccccc"]}
            """
        )
        XCTAssertTrue(NWCDirectoryPayload.hasMorePages(after: first, collected: first.entries.count))
        XCTAssertFalse(NWCDirectoryPayload.hasMorePages(after: second, collected: 3))

        let snapshot = NWCDirectoryPayload.collectPages([first, second])
        XCTAssertEqual(snapshot.entries.map(\.name), ["One", "Two", "Three"])
        XCTAssertEqual(snapshot.removedIds, ["cccccccc-cccc-4ccc-8ccc-cccccccccccc"])
    }

    func testPagerCollectsEveryRemovedIdPage() async throws {
        let source = FakeNWCDirectoryPageSource(
            entries: [
                NWCDirectoryEntry(id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", name: "Keep"),
            ],
            removedIds: (0..<5).map { String(format: "bbbbbbbb-bbbb-4bbb-8bbb-%012d", $0) },
            pageSize: 2
        )
        let snapshot = try await NWCDirectoryPager.collectAll(
            patronNpub: patron,
            source: source,
            pageSize: 2
        )
        XCTAssertEqual(snapshot.entries.map(\.name), ["Keep"])
        XCTAssertEqual(snapshot.removedIds, source.removedIds)
        XCTAssertGreaterThan(source.calls.count, 1)
        XCTAssertTrue(source.calls.contains { $0.removedOffset == 2 })
        XCTAssertTrue(source.calls.contains { $0.removedOffset == 4 })
    }

    func testOpenDeletesEveryFrontendRemovalAcrossRemovedIdPages() async throws {
        let store = InMemoryNWCStore()
        let keepURI = try NWCFixtures.uri()
        let keepId = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
        try store.save(entry: NWCEntry(id: keepId, patronNpub: patron, name: "Keep"), connectionURI: keepURI)

        var dropIds: [String] = []
        for index in 0..<5 {
            let id = String(format: "BBBBBBBB-BBBB-4BBB-8BBB-%012d", index)
            dropIds.append(id)
            try store.save(
                entry: NWCEntry(id: id, patronNpub: patron, name: "Drop \(index)"),
                connectionURI: try NWCFixtures.uri()
            )
        }

        let source = FakeNWCDirectoryPageSource(
            entries: [NWCDirectoryEntry(id: keepId.lowercased(), name: "Keep")],
            removedIds: dropIds.map { $0.lowercased() },
            pageSize: 2
        )
        let snapshot = try await NWCDirectoryPager.collectAll(
            patronNpub: patron,
            source: source,
            pageSize: 2
        )
        let client = FakeNWCDirectoryClient(snapshot: snapshot)
        let sync = NWCDirectorySync(store: store, client: client, pending: pendingStore())
        let outcome = await sync.refreshOnOpen(patronNpub: patron)

        XCTAssertEqual(outcome.entries.map(\.id), [keepId])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: keepId), keepURI)
        for id in dropIds {
            XCTAssertNil(store.storedURI(patronNpub: patron, entryId: id))
        }
        XCTAssertEqual(client.synced.last?.map(\.id), [keepId])
    }

    func testOpenAppliesAFrontendRenameFromALaterPage() async throws {
        let store = InMemoryNWCStore()
        let uri = try NWCFixtures.uri()
        let firstId = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
        let secondId = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"
        try store.save(entry: NWCEntry(id: firstId, patronNpub: patron, name: "First"), connectionURI: uri)
        try store.save(entry: NWCEntry(id: secondId, patronNpub: patron, name: "Old second"), connectionURI: uri)

        let first = try NWCDirectoryPayload.decodeListPage(
            """
            {"success":true,"total":2,"limit":1,"offset":0,"rows":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"First","updated_at":1}],"removed_ids":[]}
            """
        )
        let second = try NWCDirectoryPayload.decodeListPage(
            """
            {"success":true,"total":2,"limit":1,"offset":1,"rows":[{"id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","name":"Desk wallet","updated_at":2}],"removed_ids":[]}
            """
        )
        let client = FakeNWCDirectoryClient(
            snapshot: NWCDirectoryPayload.collectPages([first, second])
        )
        let pending = pendingStore()
        pending.recordSuccess(
            entries: [
                NWCDirectoryEntry(id: firstId, name: "First"),
                NWCDirectoryEntry(id: secondId, name: "Old second"),
            ],
            patronNpub: patron
        )

        let sync = NWCDirectorySync(store: store, client: client, pending: pending)
        let outcome = await sync.refreshOnOpen(patronNpub: patron)

        XCTAssertFalse(outcome.pendingUpload)
        XCTAssertEqual(Set(outcome.entries.map(\.name)), ["First", "Desk wallet"])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: secondId), uri)
        XCTAssertEqual(Set(client.synced.last?.map(\.name) ?? []), ["First", "Desk wallet"])
    }

    func testOpenDeletesAFrontendRemovalWhenIdsDifferOnlyByCase() async throws {
        let store = InMemoryNWCStore()
        let keepURI = try NWCFixtures.uri()
        let dropURI = try NWCFixtures.uri()
        let keepId = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
        let dropId = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"
        try store.save(entry: NWCEntry(id: keepId, patronNpub: patron, name: "Keep"), connectionURI: keepURI)
        try store.save(entry: NWCEntry(id: dropId, patronNpub: patron, name: "Drop"), connectionURI: dropURI)

        let page = try NWCDirectoryPayload.decodeListPage(
            """
            {"success":true,"total":1,"limit":20,"offset":0,"rows":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"Keep","updated_at":1}],"removed_ids":["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"]}
            """
        )
        let client = FakeNWCDirectoryClient(snapshot: page.snapshot)
        let sync = NWCDirectorySync(store: store, client: client, pending: pendingStore())
        let outcome = await sync.refreshOnOpen(patronNpub: patron)

        XCTAssertEqual(outcome.entries.map(\.id), [keepId])
        XCTAssertEqual(store.storedURI(patronNpub: patron, entryId: keepId), keepURI)
        XCTAssertNil(store.storedURI(patronNpub: patron, entryId: dropId))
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

    // MARK: - lud16 (Lightning address for zaps)

    private func rows(_ json: String) throws -> [[String: Any]] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return try XCTUnwrap(object["entries"] as? [[String: Any]])
    }

    func testSyncPayloadIncludesLud16WhenPresent() throws {
        let json = try NWCDirectoryPayload.syncJSON(
            patronNpub: patron,
            entries: [NWCDirectoryEntry(id: "a", name: "Alby", lud16: "me@coinos.io")]
        )
        let row = try XCTUnwrap(rows(json).first)
        XCTAssertEqual(Set(row.keys), ["id", "name", "lud16"])
        XCTAssertEqual(row["lud16"] as? String, "me@coinos.io")
    }

    func testSyncPayloadOmitsLud16WhenAbsentOrInvalid() throws {
        let json = try NWCDirectoryPayload.syncJSON(
            patronNpub: patron,
            entries: [
                NWCDirectoryEntry(id: "a", name: "None"),
                NWCDirectoryEntry(id: "b", name: "Blank", lud16: "   "),
                NWCDirectoryEntry(id: "c", name: "Bad", lud16: "not-an-address"),
            ]
        )
        XCTAssertFalse(json.contains("lud16"))
        for row in try rows(json) {
            XCTAssertEqual(Set(row.keys), ["id", "name"])
        }
    }

    func testSyncPayloadNormalizesLud16() throws {
        let json = try NWCDirectoryPayload.syncJSON(
            patronNpub: patron,
            entries: [
                NWCDirectoryEntry(id: "a", name: "Trim", lud16: "  Me@CoinOS.io "),
                NWCDirectoryEntry(id: "b", name: "Prefix", lud16: "lightning:You@GetAlby.com"),
            ]
        )
        let byId = Dictionary(uniqueKeysWithValues: try rows(json).map { ($0["id"] as? String ?? "", $0) })
        XCTAssertEqual(byId["a"]?["lud16"] as? String, "me@coinos.io")
        XCTAssertEqual(byId["b"]?["lud16"] as? String, "you@getalby.com")
    }

    func testLud16IsReadFromTheStoredConnectionURIWithoutTheSecret() throws {
        let base = try NWCFixtures.uri()
        XCTAssertEqual(
            NWCDirectoryPayload.lud16(fromConnectionURI: base + "&lud16=Wallet%40GetAlby.com"),
            "wallet@getalby.com"
        )
        XCTAssertNil(NWCDirectoryPayload.lud16(fromConnectionURI: base))
        XCTAssertNil(NWCDirectoryPayload.lud16(fromConnectionURI: base + "&lud16=garbage"))
        XCTAssertNil(NWCDirectoryPayload.lud16(fromConnectionURI: nil))
        XCTAssertNil(NWCDirectoryPayload.lud16(fromConnectionURI: "not a uri"))
    }

    func testUploadCarriesEachConnectionsLud16AndNeverTheURI() async throws {
        let store = InMemoryNWCStore()
        let base = try NWCFixtures.uri()
        try store.save(
            entry: NWCEntry(id: "one", patronNpub: patron, name: "One"),
            connectionURI: base + "&lud16=one@coinos.io"
        )
        try store.save(
            entry: NWCEntry(id: "two", patronNpub: patron, name: "Two"),
            connectionURI: base
        )
        let client = FakeNWCDirectoryClient(snapshot: NWCDirectorySnapshot(entries: []))
        let sync = NWCDirectorySync(store: store, client: client, pending: pendingStore())

        _ = await sync.syncAfterLocalChange(patronNpub: patron)
        let sent = client.synced.last ?? []
        let byId = Dictionary(uniqueKeysWithValues: sent.map { ($0.id, $0) })
        XCTAssertEqual(byId["one"]?.lud16, "one@coinos.io")
        XCTAssertNil(byId["two"]?.lud16)
        let encoded = try NWCDirectoryPayload.syncJSON(patronNpub: patron, entries: sent)
        XCTAssertTrue(encoded.contains("\"lud16\":\"one@coinos.io\""))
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

final class FakeNWCDirectoryPageSource: NWCDirectoryPageSource, @unchecked Sendable {
    struct Call: Equatable {
        var offset: Int
        var removedOffset: Int
    }

    let entries: [NWCDirectoryEntry]
    let removedIds: [String]
    let pageSize: Int
    var calls: [Call] = []

    init(entries: [NWCDirectoryEntry], removedIds: [String], pageSize: Int) {
        self.entries = entries
        self.removedIds = removedIds
        self.pageSize = pageSize
    }

    func fetchPage(
        patronNpub: String,
        limit: Int,
        offset: Int,
        removedLimit: Int,
        removedOffset: Int
    ) async throws -> NWCDirectoryPage {
        calls.append(Call(offset: offset, removedOffset: removedOffset))
        let rowEnd = min(offset + limit, entries.count)
        let removedEnd = min(removedOffset + removedLimit, removedIds.count)
        let rows = offset < entries.count ? Array(entries[offset..<rowEnd]) : []
        let removed = removedOffset < removedIds.count ? Array(removedIds[removedOffset..<removedEnd]) : []
        return NWCDirectoryPage(
            entries: rows,
            removedIds: removed,
            total: entries.count,
            limit: limit,
            offset: offset,
            removedTotal: removedIds.count,
            removedLimit: removedLimit,
            removedOffset: removedOffset
        )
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

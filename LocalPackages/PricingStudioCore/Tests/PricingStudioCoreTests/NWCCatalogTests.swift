import XCTest
@testable import PricingStudioCore

final class NWCCatalogTests: XCTestCase {

    private let patronA = "npub1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let patronB = "npub1bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    private func catalog(
        store: InMemoryNWCStore = InMemoryNWCStore(),
        log: LogSink = LogSink()
    ) -> (NWCCatalog, InMemoryNWCStore, LogSink) {
        let relay = MockNWCRelay(mode: .answering(
            encryption: "nip04",
            alias: "Alby Hub",
            methods: ["get_info", "pay_invoice"],
            refuse: false
        ))
        let catalog = NWCCatalog(store: store, client: makeClient(relay), log: { log.append($0) })
        return (catalog, store, log)
    }

    func testAddSavesAfterWalletAnswers() async throws {
        let (catalog, store, log) = catalog()
        let uri = try NWCFixtures.uri()
        let entry = try await catalog.add(patronNpub: patronA, name: "Agent wallet for BeesKnees", connectionURI: uri)
        XCTAssertEqual(entry.name, "Agent wallet for BeesKnees")
        XCTAssertEqual(entry.walletName, "Alby Hub")
        XCTAssertTrue(entry.lastTestSucceeded)
        XCTAssertEqual(try catalog.entries(forPatron: patronA).count, 1)
        XCTAssertEqual(store.storedURI(patronNpub: patronA, entryId: entry.id), uri)
        XCTAssertFalse(log.joined.contains(NWCFixtures.clientSecret))
        XCTAssertFalse(log.joined.contains(uri))
    }

    func testDoesNotSaveWhenStringIsInvalid() async throws {
        let (catalog, _, _) = catalog()
        do {
            _ = try await catalog.add(patronNpub: patronA, name: "Bad", connectionURI: "not-a-uri")
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .invalidConnectionString)
        }
        XCTAssertTrue(try catalog.entries(forPatron: patronA).isEmpty)
    }

    func testMultipleEntriesAndPatronIsolation() async throws {
        let store = InMemoryNWCStore()
        let (catalog, _, _) = catalog(store: store)
        let first = try await catalog.add(patronNpub: patronA, name: "One", connectionURI: try NWCFixtures.uri())
        let second = try await catalog.add(patronNpub: patronA, name: "Two", connectionURI: try NWCFixtures.uri())
        _ = try await catalog.add(patronNpub: patronB, name: "Other patron", connectionURI: try NWCFixtures.uri())

        XCTAssertEqual(Set(try catalog.entries(forPatron: patronA).map(\.id)), [first.id, second.id])
        XCTAssertEqual(try catalog.entries(forPatron: patronB).map(\.name), ["Other patron"])
    }

    func testRenameReplaceAndRemoveOneEntry() async throws {
        let store = InMemoryNWCStore()
        let (catalog, _, log) = catalog(store: store)
        let keep = try await catalog.add(patronNpub: patronA, name: "Keep", connectionURI: try NWCFixtures.uri())
        let drop = try await catalog.add(patronNpub: patronA, name: "Drop", connectionURI: try NWCFixtures.uri())

        let renamed = try catalog.rename(patronNpub: patronA, entryId: keep.id, name: "Renamed")
        XCTAssertEqual(renamed.name, "Renamed")

        let replaced = try await catalog.replaceConnection(
            patronNpub: patronA,
            entryId: keep.id,
            connectionURI: try NWCFixtures.uri()
        )
        XCTAssertEqual(replaced.id, keep.id)
        XCTAssertTrue(replaced.lastTestSucceeded)

        try catalog.remove(patronNpub: patronA, entryId: drop.id)
        let remaining = try catalog.entries(forPatron: patronA)
        XCTAssertEqual(remaining.map(\.id), [keep.id])
        XCTAssertEqual(remaining.first?.name, "Renamed")
        XCTAssertNil(store.storedURI(patronNpub: patronA, entryId: drop.id))
        XCTAssertFalse(log.joined.contains(NWCFixtures.clientSecret))
    }

    func testFailedReplaceLeavesOriginalURI() async throws {
        let store = InMemoryNWCStore()
        let uri = try NWCFixtures.uri()
        let (okCatalog, _, _) = catalog(store: store)
        let entry = try await okCatalog.add(patronNpub: patronA, name: "Wallet", connectionURI: uri)

        let failing = NWCCatalog(
            store: store,
            client: makeClient(MockNWCRelay(mode: .unreachable)),
            log: { _ in }
        )
        do {
            _ = try await failing.replaceConnection(
                patronNpub: patronA,
                entryId: entry.id,
                connectionURI: try NWCFixtures.uri()
            )
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .relayUnreachable)
        }
        XCTAssertEqual(store.storedURI(patronNpub: patronA, entryId: entry.id), uri)
    }

    func testFailedSaveLeavesOriginalURI() async throws {
        let inner = InMemoryNWCStore()
        let uri = try NWCFixtures.uri()
        let (okCatalog, _, _) = catalog(store: inner)
        let entry = try await okCatalog.add(patronNpub: patronA, name: "Wallet", connectionURI: uri)

        let failing = FailingSaveNWCStore(inner: inner)
        failing.failNextSave = true
        let catalog = NWCCatalog(
            store: failing,
            client: makeClient(MockNWCRelay(mode: .answering(
                encryption: "nip04",
                alias: "Alby Hub",
                methods: ["get_info", "pay_invoice"],
                refuse: false
            ))),
            log: { _ in }
        )
        do {
            _ = try await catalog.replaceConnection(
                patronNpub: patronA,
                entryId: entry.id,
                connectionURI: try NWCFixtures.uri()
            )
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCKeychainError, .saveFailed(-1))
        }
        XCTAssertEqual(inner.storedURI(patronNpub: patronA, entryId: entry.id), uri)
    }

    func testListFailureIsNotTreatedAsEmpty() {
        let catalog = NWCCatalog(
            store: FailingListNWCStore(),
            client: makeClient(MockNWCRelay(mode: .unreachable)),
            log: { _ in }
        )
        XCTAssertThrowsError(try catalog.entries(forPatron: patronA))
    }

    /// Pins the public list shape the Agentic Pay sync will later send:
    /// ids and names only. The connection string stays in the store.
    func testListedEntriesCarryIdAndNameWithoutTheConnectionString() async throws {
        let (catalog, store, log) = catalog()
        let uri = try NWCFixtures.uri()
        let entry = try await catalog.add(patronNpub: patronA, name: "Agent wallet", connectionURI: uri)

        let listed = try catalog.entries(forPatron: patronA)
        XCTAssertEqual(listed.map(\.id), [entry.id])
        XCTAssertEqual(listed.map(\.name), ["Agent wallet"])
        let encoded = try JSONEncoder().encode(listed)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains(uri))
        XCTAssertFalse(json.contains(NWCFixtures.clientSecret))
        XCTAssertFalse(json.contains("nostr+walletconnect"))
        XCTAssertEqual(store.storedURI(patronNpub: patronA, entryId: entry.id), uri)
        XCTAssertFalse(log.joined.contains(uri))
        XCTAssertFalse(log.joined.contains(NWCFixtures.clientSecret))
    }

    func testRenameKeepsTheStoredConnectionString() async throws {
        let store = InMemoryNWCStore()
        let (catalog, _, log) = catalog(store: store)
        let uri = try NWCFixtures.uri()
        let entry = try await catalog.add(patronNpub: patronA, name: "Original", connectionURI: uri)

        let renamed = try catalog.rename(patronNpub: patronA, entryId: entry.id, name: "Renamed")
        XCTAssertEqual(renamed.id, entry.id)
        XCTAssertEqual(renamed.name, "Renamed")
        XCTAssertEqual(store.storedURI(patronNpub: patronA, entryId: entry.id), uri)
        XCTAssertFalse(log.joined.contains(uri))
        XCTAssertFalse(log.joined.contains(NWCFixtures.clientSecret))
    }

    func testRemoveDeletesTheConnectionStringWithTheEntry() async throws {
        let store = InMemoryNWCStore()
        let (catalog, _, _) = catalog(store: store)
        let uri = try NWCFixtures.uri()
        let entry = try await catalog.add(patronNpub: patronA, name: "Drop", connectionURI: uri)

        try catalog.remove(patronNpub: patronA, entryId: entry.id)
        XCTAssertTrue(try catalog.entries(forPatron: patronA).isEmpty)
        XCTAssertNil(store.storedURI(patronNpub: patronA, entryId: entry.id))
    }
}

final class FailingSaveNWCStore: NWCStore, @unchecked Sendable {
    let inner: InMemoryNWCStore
    var failNextSave = false

    init(inner: InMemoryNWCStore) {
        self.inner = inner
    }

    func list(patronNpub: String) throws -> [NWCEntry] {
        try inner.list(patronNpub: patronNpub)
    }

    func record(patronNpub: String, entryId: String) throws -> (entry: NWCEntry, connectionURI: String)? {
        try inner.record(patronNpub: patronNpub, entryId: entryId)
    }

    func save(entry: NWCEntry, connectionURI: String) throws {
        if failNextSave {
            failNextSave = false
            throw NWCKeychainError.saveFailed(-1)
        }
        try inner.save(entry: entry, connectionURI: connectionURI)
    }

    func delete(patronNpub: String, entryId: String) throws {
        try inner.delete(patronNpub: patronNpub, entryId: entryId)
    }
}

final class FailingListNWCStore: NWCStore, @unchecked Sendable {
    func list(patronNpub: String) throws -> [NWCEntry] {
        throw NWCKeychainError.loadFailed(-1)
    }

    func record(patronNpub: String, entryId: String) throws -> (entry: NWCEntry, connectionURI: String)? {
        throw NWCKeychainError.loadFailed(-1)
    }

    func save(entry: NWCEntry, connectionURI: String) throws {}
    func delete(patronNpub: String, entryId: String) throws {}
}

final class LogSink: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var joined: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

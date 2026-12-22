import Foundation

/// Persistence for NWC entries. Tests use the in-memory store; the app uses Keychain.
public protocol NWCStore: Sendable {
    func list(patronNpub: String) throws -> [NWCEntry]
    func record(patronNpub: String, entryId: String) throws -> (entry: NWCEntry, connectionURI: String)?
    func save(entry: NWCEntry, connectionURI: String) throws
    func delete(patronNpub: String, entryId: String) throws
}

/// In-memory store for unit tests. Isolation is by patron npub, same as Keychain.
public final class InMemoryNWCStore: NWCStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: NWCStoredRecord] = [:]

    public init() {}

    public func list(patronNpub: String) throws -> [NWCEntry] {
        lock.lock()
        defer { lock.unlock() }
        return records.values
            .map(\.entry)
            .filter { $0.patronNpub == patronNpub }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func record(patronNpub: String, entryId: String) throws -> (entry: NWCEntry, connectionURI: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = records[key(patronNpub, entryId)] else { return nil }
        return (stored.entry, stored.connectionURI)
    }

    public func save(entry: NWCEntry, connectionURI: String) throws {
        lock.lock()
        defer { lock.unlock() }
        records[key(entry.patronNpub, entry.id)] = NWCStoredRecord(entry: entry, connectionURI: connectionURI)
    }

    public func delete(patronNpub: String, entryId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        records.removeValue(forKey: key(patronNpub, entryId))
    }

    /// Test helper: the stored URI, which production UI never reads back for display.
    public func storedURI(patronNpub: String, entryId: String) -> String? {
        try? record(patronNpub: patronNpub, entryId: entryId)?.connectionURI
    }

    private func key(_ patronNpub: String, _ entryId: String) -> String {
        patronNpub + "\u{0}" + entryId
    }
}

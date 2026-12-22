import Foundation

/// Add, test, rename, replace, and remove a patron's NWC entries.
/// Saving happens only after the wallet answers `get_info`.
public struct NWCCatalog: Sendable {
    private let store: any NWCStore
    private let client: NWCClient
    private let log: @Sendable (String) -> Void

    public init(
        store: any NWCStore,
        client: NWCClient,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.store = store
        self.client = client
        self.log = log
    }

    public func entries(forPatron npub: String) throws -> [NWCEntry] {
        try store.list(patronNpub: npub)
    }

    public func add(patronNpub: String, name: String, connectionURI: String) async throws -> NWCEntry {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw NWCFailure.emptyName }
        let info = try await probe(connectionURI)
        var entry = NWCEntry(patronNpub: patronNpub, name: trimmedName)
        apply(info, to: &entry)
        try store.save(entry: entry, connectionURI: connectionURI.trimmingCharacters(in: .whitespacesAndNewlines))
        log(NWCLogRedaction.redact("Saved NWC entry \(trimmedName) for \(patronNpub.prefix(12))…"))
        return entry
    }

    public func test(patronNpub: String, entryId: String) async throws -> NWCEntry {
        guard var stored = try store.record(patronNpub: patronNpub, entryId: entryId) else {
            throw NWCFailure.invalidConnectionString
        }
        do {
            let info = try await probe(stored.connectionURI)
            apply(info, to: &stored.entry)
            try store.save(entry: stored.entry, connectionURI: stored.connectionURI)
            log(NWCLogRedaction.redact("NWC test succeeded for \(stored.entry.name)"))
            return stored.entry
        } catch {
            stored.entry.lastTestSucceeded = false
            stored.entry.lastTestedAt = Date()
            try? store.save(entry: stored.entry, connectionURI: stored.connectionURI)
            log(NWCLogRedaction.redact("NWC test failed for \(stored.entry.name): \(error.localizedDescription)"))
            throw error
        }
    }

    public func rename(patronNpub: String, entryId: String, name: String) throws -> NWCEntry {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw NWCFailure.emptyName }
        guard var stored = try store.record(patronNpub: patronNpub, entryId: entryId) else {
            throw NWCFailure.invalidConnectionString
        }
        stored.entry.name = trimmed
        try store.save(entry: stored.entry, connectionURI: stored.connectionURI)
        log(NWCLogRedaction.redact("Renamed NWC entry to \(trimmed)"))
        return stored.entry
    }

    public func replaceConnection(patronNpub: String, entryId: String, connectionURI: String) async throws -> NWCEntry {
        guard var stored = try store.record(patronNpub: patronNpub, entryId: entryId) else {
            throw NWCFailure.invalidConnectionString
        }
        let info = try await probe(connectionURI)
        apply(info, to: &stored.entry)
        try store.save(
            entry: stored.entry,
            connectionURI: connectionURI.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        log(NWCLogRedaction.redact("Replaced NWC connection for \(stored.entry.name)"))
        return stored.entry
    }

    public func remove(patronNpub: String, entryId: String) throws {
        let name = (try? store.record(patronNpub: patronNpub, entryId: entryId))?.entry.name ?? entryId
        try store.delete(patronNpub: patronNpub, entryId: entryId)
        log(NWCLogRedaction.redact("Removed NWC entry \(name)"))
    }

    /// Validate the URI and ask the wallet. Does not save.
    public func probe(_ connectionURI: String) async throws -> NWCWalletInfo {
        let parsed: NWCConnectionURI
        do {
            parsed = try NWCConnectionURIParser.parse(connectionURI)
        } catch {
            throw NWCFailure.invalidConnectionString
        }
        do {
            return try await client.getInfo(parsed)
        } catch let failure as NWCFailure {
            throw failure
        } catch {
            throw NWCFailure.timeout
        }
    }

    private func apply(_ info: NWCWalletInfo, to entry: inout NWCEntry) {
        entry.walletName = info.alias
        entry.methods = info.methods
        entry.payInvoiceAllowed = info.payInvoiceAllowed
        entry.lastTestSucceeded = true
        entry.lastTestedAt = Date()
    }
}

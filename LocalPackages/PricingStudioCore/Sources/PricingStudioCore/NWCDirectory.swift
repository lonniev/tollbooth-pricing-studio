import Foundation

/// One NWC entry as Agentic Pay stores it: an id and a name, plus the wallet's
/// public Lightning address (`lud16`) when its connection string carries one.
/// The connection string and its secret never leave the Keychain.
public struct NWCDirectoryEntry: Equatable, Sendable, Codable {
    public var id: String
    public var name: String
    /// Normalized Lightning address for receiving zaps, or nil when the
    /// connection has none. nil is left out of the sync upload, so an address
    /// the patron set on Agentic Pay is kept.
    public var lud16: String?

    public init(id: String, name: String, lud16: String? = nil) {
        self.id = id
        self.name = name
        self.lud16 = lud16
    }
}

/// What `agentic_pay_list_nwc_entries` returns for one patron.
public struct NWCDirectorySnapshot: Equatable, Sendable {
    public var entries: [NWCDirectoryEntry]
    public var removedIds: [String]

    public init(entries: [NWCDirectoryEntry], removedIds: [String] = []) {
        self.entries = entries
        self.removedIds = removedIds
    }
}

/// One page of `agentic_pay_list_nwc_entries`, matching Agentic Pay's
/// paginated list body: rows plus one page of `removed_ids`.
public struct NWCDirectoryPage: Equatable, Sendable {
    public var entries: [NWCDirectoryEntry]
    public var removedIds: [String]
    public var total: Int
    public var limit: Int
    public var offset: Int
    public var removedTotal: Int
    public var removedLimit: Int
    public var removedOffset: Int

    public init(
        entries: [NWCDirectoryEntry],
        removedIds: [String],
        total: Int,
        limit: Int,
        offset: Int,
        removedTotal: Int? = nil,
        removedLimit: Int? = nil,
        removedOffset: Int = 0
    ) {
        self.entries = entries
        self.removedIds = removedIds
        self.total = total
        self.limit = limit
        self.offset = offset
        self.removedTotal = removedTotal ?? removedIds.count
        self.removedLimit = removedLimit ?? removedIds.count
        self.removedOffset = removedOffset
    }

    public var snapshot: NWCDirectorySnapshot {
        NWCDirectorySnapshot(entries: entries, removedIds: removedIds)
    }
}

public enum NWCDirectoryFailure: Error, Equatable, LocalizedError, Sendable {
    case invalidResponse
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Agentic Pay returned an unreadable NWC list"
        case .rejected(let message): return message
        }
    }
}

/// Builds and reads the id-and-name payloads. Connection strings are refused
/// if a caller ever tries to put one on the wire.
public enum NWCDirectoryPayload {
    public static let listTool = "agentic_pay_list_nwc_entries"
    public static let syncTool = "agentic_pay_sync_nwc_entries"
    public static let endpoint = URL(string: "https://agentic-pay-mcp.fastmcp.app/mcp")!
    /// Agentic Pay's maximum page size for `agentic_pay_list_nwc_entries`.
    public static let maxPageSize = 100

    public static func entries(from local: [NWCEntry]) -> [NWCDirectoryEntry] {
        local.map { NWCDirectoryEntry(id: $0.id, name: $0.name) }
            .sorted { $0.id < $1.id }
    }

    /// Entries for a sync upload, each carrying the `lud16` read from that
    /// connection's stored URI when it is a valid Lightning address. Only the
    /// address is taken; the URI and its secret stay on the device.
    public static func entries(
        from local: [NWCEntry],
        connectionURI: (NWCEntry) -> String?
    ) -> [NWCDirectoryEntry] {
        local.map { entry in
            NWCDirectoryEntry(
                id: entry.id,
                name: entry.name,
                lud16: lud16(fromConnectionURI: connectionURI(entry))
            )
        }
        .sorted { $0.id < $1.id }
    }

    /// The `lud16` of a stored NWC connection string, normalized, or nil when
    /// the URI is missing, unreadable, has no `lud16`, or has a malformed one.
    public static func lud16(fromConnectionURI uri: String?) -> String? {
        guard let uri, let parsed = try? NWCConnectionURIParser.parse(uri) else { return nil }
        return normalizedLud16(parsed.lud16)
    }

    /// A Lightning address trimmed and lowercased, or nil when blank or not
    /// `user@domain`. A leading `lightning:` is dropped. Matches what Agentic
    /// Pay accepts, so a synced address is never refused there.
    public static func normalizedLud16(_ value: String?) -> String? {
        guard var text = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if text.lowercased().hasPrefix("lightning:") {
            text = String(text.dropFirst("lightning:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        text = text.lowercased()
        guard text.count <= 320,
              text.range(of: lud16Pattern, options: .regularExpression) != nil else { return nil }
        return text
    }

    static let lud16Pattern =
        "^[a-z0-9._+-]{1,64}@[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*\\.[a-z]{2,63}$"

    public static func listArguments(patronNpub: String) -> [String: String] {
        ["npub": patronNpub]
    }

    /// JSON object for `agentic_pay_sync_nwc_entries`. Keys are only `npub`
    /// and `entries`; each entry is `id` and `name`, plus `lud16` when the
    /// connection has a valid Lightning address.
    public static func syncJSON(patronNpub: String, entries: [NWCDirectoryEntry]) throws -> String {
        let payload: [String: Any] = [
            "npub": patronNpub,
            "entries": entries.map { entry -> [String: String] in
                var row = ["id": entry.id, "name": entry.name]
                if let lud16 = normalizedLud16(entry.lud16) {
                    row["lud16"] = lud16
                }
                return row
            },
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let text = String(data: data, encoding: .utf8) ?? ""
        try rejectConnectionMaterial(text)
        return text
    }

    /// Reads one Agentic Pay list page. The body uses `rows`, not `entries`.
    /// A missing `rows` array is an error, so a mismatched shape is not
    /// treated as an empty list.
    public static func decodeListPage(_ text: String) throws -> NWCDirectoryPage {
        let json = try directoryObject(from: text)
        try throwIfRejected(json)
        guard let rows = json["rows"] as? [[String: Any]] else {
            throw NWCDirectoryFailure.invalidResponse
        }
        let entries = try rows.map { row -> NWCDirectoryEntry in
            guard let id = row["id"] as? String, !id.isEmpty,
                  let name = row["name"] as? String else {
                throw NWCDirectoryFailure.invalidResponse
            }
            try rejectConnectionMaterial(id)
            try rejectConnectionMaterial(name)
            return NWCDirectoryEntry(id: id, name: name)
        }
        let removed = stringList(json["removed_ids"]) ?? []
        for id in removed {
            try rejectConnectionMaterial(id)
        }
        let total = intValue(json["total"]) ?? entries.count
        let limit = intValue(json["limit"]) ?? entries.count
        let offset = intValue(json["offset"]) ?? 0
        let removedTotal = intValue(json["removed_total"]) ?? removed.count
        let removedLimit = intValue(json["removed_limit"]) ?? removed.count
        let removedOffset = intValue(json["removed_offset"]) ?? 0
        return NWCDirectoryPage(
            entries: entries,
            removedIds: removed,
            total: total,
            limit: limit,
            offset: offset,
            removedTotal: removedTotal,
            removedLimit: removedLimit,
            removedOffset: removedOffset
        )
    }

    /// Joins every list page into one snapshot. Row pages and removed-id
    /// pages are independent; ids from every page are unioned.
    public static func collectPages(_ pages: [NWCDirectoryPage]) -> NWCDirectorySnapshot {
        var entries: [NWCDirectoryEntry] = []
        var seen = Set<String>()
        var removed: [String] = []
        var removedSeen = Set<String>()
        for page in pages {
            for entry in page.entries {
                let key = entry.id.lowercased()
                if seen.insert(key).inserted {
                    entries.append(entry)
                }
            }
            for id in page.removedIds {
                let key = id.lowercased()
                if removedSeen.insert(key).inserted {
                    removed.append(id)
                }
            }
        }
        return NWCDirectorySnapshot(entries: entries, removedIds: removed)
    }

    public static func decodeList(_ text: String) throws -> NWCDirectorySnapshot {
        try decodeListPage(text).snapshot
    }

    /// Sync returns the same list shape as list, with `limit` set to the
    /// maximum page size. Success is enough; the next open lists again.
    public static func decodeSync(_ text: String) throws {
        let json = try directoryObject(from: text)
        try throwIfRejected(json)
        if json["rows"] != nil {
            _ = try decodeListPage(text)
        }
    }

    /// True when another row page is needed after `page`.
    public static func hasMorePages(after page: NWCDirectoryPage, collected: Int) -> Bool {
        if page.entries.isEmpty { return false }
        return collected < page.total
    }

    /// True when another removed-id page is needed after `page`.
    public static func hasMoreRemovedPages(after page: NWCDirectoryPage, collected: Int) -> Bool {
        if page.removedIds.isEmpty { return false }
        return collected < page.removedTotal
    }

    public static func containsConnectionMaterial(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("nostr+walletconnect://")
            || lowered.contains("nostrwalletconnect://")
            || lowered.contains("secret=")
    }

    public static func rejectConnectionMaterial(_ text: String) throws {
        if containsConnectionMaterial(text) {
            throw NWCDirectoryFailure.rejected("NWC connection strings stay on this device")
        }
    }

    /// Pricing Studio's MCP client returns the tool's text body. FastMCP
    /// normally puts the JSON object there. If the text is a JSON string, a
    /// `{result: ...}` wrapper, or an MCP content array, unwrap to the object
    /// Agentic Pay returned.
    static func directoryObject(from text: String) throws -> [String: Any] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw NWCDirectoryFailure.invalidResponse
        }
        let parsed = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try unwrap(parsed)
    }

    private static func unwrap(_ value: Any) throws -> [String: Any] {
        if let text = value as? String {
            return try directoryObject(from: text)
        }
        if let rows = value as? [[String: Any]] {
            for row in rows {
                if let nested = row["text"] as? String {
                    return try directoryObject(from: nested)
                }
            }
            throw NWCDirectoryFailure.invalidResponse
        }
        guard let json = value as? [String: Any] else {
            throw NWCDirectoryFailure.invalidResponse
        }
        if json["rows"] != nil || json["success"] != nil || json["removed_ids"] != nil {
            return json
        }
        if let result = json["result"] {
            return try unwrap(result)
        }
        if let structured = json["structuredContent"] {
            return try unwrap(structured)
        }
        if let content = json["content"] {
            return try unwrap(content)
        }
        throw NWCDirectoryFailure.invalidResponse
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private static func throwIfRejected(_ json: [String: Any]) throws {
        if let success = json["success"] as? Bool, success == false {
            let message = (json["error"] as? String) ?? "Agentic Pay refused the NWC list"
            throw NWCDirectoryFailure.rejected(message)
        }
    }

    private static func stringList(_ value: Any?) -> [String]? {
        if let strings = value as? [String] { return strings }
        if let rows = value as? [[String: Any]] {
            return rows.compactMap { $0["id"] as? String }
        }
        return nil
    }
}

/// Applies Agentic Pay names and frontend removals to the local store.
public enum NWCDirectoryReconcile {
    /// Deletes Keychain records whose ids the frontend removed, including
    /// the connection string. Applies a frontend rename when the local name
    /// still matches the last name Agentic Pay accepted. An unsynced local
    /// rename is kept so a failed upload is not overwritten on the next open.
    public static func apply(
        snapshot: NWCDirectorySnapshot,
        patronNpub: String,
        store: any NWCStore,
        lastSyncedNames: [String: String],
        pendingUpload: Bool
    ) throws {
        // Agentic Pay lowercases UUID entry ids. Local Keychain ids keep the
        // case Pricing Studio stored, so matching ignores case.
        let removed = Set(snapshot.removedIds.map { $0.lowercased() })
        for entry in try store.list(patronNpub: patronNpub) where removed.contains(entry.id.lowercased()) {
            try store.delete(patronNpub: patronNpub, entryId: entry.id)
        }

        var remoteNames: [String: String] = [:]
        for remote in snapshot.entries {
            remoteNames[remote.id.lowercased()] = remote.name
        }
        for entry in try store.list(patronNpub: patronNpub) {
            guard !removed.contains(entry.id.lowercased()) else { continue }
            guard let remoteName = remoteNames[entry.id.lowercased()] else { continue }
            let trimmed = remoteName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != entry.name else { continue }

            if pendingUpload, lastSyncedNames[entry.id] != entry.name {
                continue
            }

            guard var stored = try store.record(patronNpub: patronNpub, entryId: entry.id) else { continue }
            stored.entry.name = trimmed
            try store.save(entry: stored.entry, connectionURI: stored.connectionURI)
        }
    }
}

/// Remembers whether the last upload for a patron failed, and the names
/// Agentic Pay last accepted. UserDefaults holds ids and names only.
public struct NWCDirectoryPendingStore: @unchecked Sendable {
    public static let pendingKeyPrefix = "nwc.directory.pending."
    public static let syncedKeyPrefix = "nwc.directory.synced."

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func isPending(patronNpub: String) -> Bool {
        defaults.bool(forKey: Self.pendingKeyPrefix + patronNpub)
    }

    public func setPending(_ pending: Bool, patronNpub: String) {
        defaults.set(pending, forKey: Self.pendingKeyPrefix + patronNpub)
    }

    public func lastSyncedNames(patronNpub: String) -> [String: String] {
        defaults.dictionary(forKey: Self.syncedKeyPrefix + patronNpub) as? [String: String] ?? [:]
    }

    public func setLastSyncedNames(_ names: [String: String], patronNpub: String) {
        defaults.set(names, forKey: Self.syncedKeyPrefix + patronNpub)
    }

    public func recordSuccess(entries: [NWCDirectoryEntry], patronNpub: String) {
        var names: [String: String] = [:]
        for entry in entries {
            names[entry.id] = entry.name
        }
        setLastSyncedNames(names, patronNpub: patronNpub)
        setPending(false, patronNpub: patronNpub)
    }
}

/// Talks to Agentic Pay. The app implementation uses `MCPService`.
public protocol NWCDirectoryClient: Sendable {
    func list(patronNpub: String) async throws -> NWCDirectorySnapshot
    func sync(patronNpub: String, entries: [NWCDirectoryEntry]) async throws
}

/// One list call. Row pages and removed-id pages are requested separately
/// through `offset` and `removed_offset`.
public protocol NWCDirectoryPageSource: Sendable {
    func fetchPage(
        patronNpub: String,
        limit: Int,
        offset: Int,
        removedLimit: Int,
        removedOffset: Int
    ) async throws -> NWCDirectoryPage
}

/// Walks every row page and every removed-id page. Agentic Pay paginates
/// both collections; there is no fetch-all tool.
public enum NWCDirectoryPager {
    public static func collectAll(
        patronNpub: String,
        source: any NWCDirectoryPageSource,
        pageSize: Int = NWCDirectoryPayload.maxPageSize
    ) async throws -> NWCDirectorySnapshot {
        var pages: [NWCDirectoryPage] = []
        var rowOffset = 0
        var removedOffset = 0
        var collectedRows = 0
        var collectedRemoved = 0
        var rowsDone = false
        var removedDone = false

        while !rowsDone || !removedDone {
            let page = try await source.fetchPage(
                patronNpub: patronNpub,
                limit: pageSize,
                offset: rowOffset,
                removedLimit: pageSize,
                removedOffset: removedOffset
            )
            pages.append(page)

            if !rowsDone {
                collectedRows += page.entries.count
                if !NWCDirectoryPayload.hasMorePages(after: page, collected: collectedRows) {
                    rowsDone = true
                } else {
                    rowOffset += page.entries.count
                }
            }

            if !removedDone {
                collectedRemoved += page.removedIds.count
                if !NWCDirectoryPayload.hasMoreRemovedPages(after: page, collected: collectedRemoved) {
                    removedDone = true
                } else {
                    removedOffset += page.removedIds.count
                }
            }
        }

        return NWCDirectoryPayload.collectPages(pages)
    }
}

/// Result of opening the NWC section or uploading after a local change.
public struct NWCDirectorySyncOutcome: Equatable, Sendable {
    public var entries: [NWCEntry]
    public var pendingUpload: Bool

    public init(entries: [NWCEntry], pendingUpload: Bool) {
        self.entries = entries
        self.pendingUpload = pendingUpload
    }
}

/// Reads Agentic Pay when the NWC section opens, then uploads the local
/// id-and-name set. A failed call keeps the Keychain change.
public struct NWCDirectorySync: Sendable {
    private let store: any NWCStore
    private let client: any NWCDirectoryClient
    private let pending: NWCDirectoryPendingStore
    private let log: @Sendable (String) -> Void

    public init(
        store: any NWCStore,
        client: any NWCDirectoryClient,
        pending: NWCDirectoryPendingStore = NWCDirectoryPendingStore(),
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.store = store
        self.client = client
        self.pending = pending
        self.log = log
    }

    /// Called when the patron opens the NWC section. Lists remote entries,
    /// applies frontend renames and removals, then uploads the current set.
    public func refreshOnOpen(patronNpub: String) async -> NWCDirectorySyncOutcome {
        do {
            let snapshot = try await client.list(patronNpub: patronNpub)
            try NWCDirectoryReconcile.apply(
                snapshot: snapshot,
                patronNpub: patronNpub,
                store: store,
                lastSyncedNames: pending.lastSyncedNames(patronNpub: patronNpub),
                pendingUpload: pending.isPending(patronNpub: patronNpub)
            )
            log(NWCLogRedaction.redact("Listed \(snapshot.entries.count) NWC names from Agentic Pay"))
        } catch {
            pending.setPending(true, patronNpub: patronNpub)
            log(NWCLogRedaction.redact("Agentic Pay NWC list failed: \(error.localizedDescription)"))
            return outcome(patronNpub: patronNpub, pendingUpload: true)
        }
        return await upload(patronNpub: patronNpub)
    }

    /// Called after a successful add, rename, connection replacement, or removal.
    public func syncAfterLocalChange(patronNpub: String) async -> NWCDirectorySyncOutcome {
        await upload(patronNpub: patronNpub)
    }

    private func upload(patronNpub: String) async -> NWCDirectorySyncOutcome {
        do {
            let local = try store.list(patronNpub: patronNpub)
            let store = self.store
            let payload = NWCDirectoryPayload.entries(from: local) { entry in
                (try? store.record(patronNpub: patronNpub, entryId: entry.id))?.connectionURI
            }
            let encoded = try NWCDirectoryPayload.syncJSON(patronNpub: patronNpub, entries: payload)
            try NWCDirectoryPayload.rejectConnectionMaterial(encoded)
            try await client.sync(patronNpub: patronNpub, entries: payload)
            pending.recordSuccess(entries: payload, patronNpub: patronNpub)
            log(NWCLogRedaction.redact("Sent \(payload.count) NWC names to Agentic Pay"))
            return NWCDirectorySyncOutcome(entries: local, pendingUpload: false)
        } catch {
            pending.setPending(true, patronNpub: patronNpub)
            log(NWCLogRedaction.redact("Agentic Pay NWC sync failed: \(error.localizedDescription)"))
            return outcome(patronNpub: patronNpub, pendingUpload: true)
        }
    }

    private func outcome(patronNpub: String, pendingUpload: Bool) -> NWCDirectorySyncOutcome {
        let entries = (try? store.list(patronNpub: patronNpub)) ?? []
        return NWCDirectorySyncOutcome(entries: entries, pendingUpload: pendingUpload)
    }
}

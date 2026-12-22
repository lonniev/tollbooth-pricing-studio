import Foundation

/// One NWC entry as Agentic Pay stores it: an id and a name. The connection
/// string never leaves the Keychain.
public struct NWCDirectoryEntry: Equatable, Sendable, Codable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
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

    public static func entries(from local: [NWCEntry]) -> [NWCDirectoryEntry] {
        local.map { NWCDirectoryEntry(id: $0.id, name: $0.name) }
            .sorted { $0.id < $1.id }
    }

    public static func listArguments(patronNpub: String) -> [String: String] {
        ["npub": patronNpub]
    }

    /// JSON object for `agentic_pay_sync_nwc_entries`. Keys are only `npub`
    /// and `entries`; each entry is only `id` and `name`.
    public static func syncJSON(patronNpub: String, entries: [NWCDirectoryEntry]) throws -> String {
        let payload: [String: Any] = [
            "npub": patronNpub,
            "entries": entries.map { ["id": $0.id, "name": $0.name] },
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let text = String(data: data, encoding: .utf8) ?? ""
        try rejectConnectionMaterial(text)
        return text
    }

    public static func decodeList(_ text: String) throws -> NWCDirectorySnapshot {
        let json = try object(from: text)
        try throwIfRejected(json)
        let rows = json["entries"] as? [[String: Any]] ?? []
        let entries = try rows.map { row -> NWCDirectoryEntry in
            guard let id = row["id"] as? String, !id.isEmpty,
                  let name = row["name"] as? String else {
                throw NWCDirectoryFailure.invalidResponse
            }
            try rejectConnectionMaterial(id)
            try rejectConnectionMaterial(name)
            return NWCDirectoryEntry(id: id, name: name)
        }
        let removed = stringList(json["removed_ids"])
            ?? stringList(json["removedIds"])
            ?? stringList(json["removed"])
            ?? []
        for id in removed {
            try rejectConnectionMaterial(id)
        }
        return NWCDirectorySnapshot(entries: entries, removedIds: removed)
    }

    public static func decodeSync(_ text: String) throws {
        let json = try object(from: text)
        try throwIfRejected(json)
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

    private static func object(from text: String) throws -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NWCDirectoryFailure.invalidResponse
        }
        return json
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
        let removed = Set(snapshot.removedIds)
        for id in removed {
            try store.delete(patronNpub: patronNpub, entryId: id)
        }

        let remoteNames = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0.name) })
        for entry in try store.list(patronNpub: patronNpub) {
            guard !removed.contains(entry.id) else { continue }
            guard let remoteName = remoteNames[entry.id] else { continue }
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
            let payload = NWCDirectoryPayload.entries(from: local)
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

import Foundation
import PricingStudioCore

/// Agentic Pay directory calls through the existing `MCPService`.
struct MCPNWCDirectoryClient: NWCDirectoryClient {
    func list(patronNpub: String) async throws -> NWCDirectorySnapshot {
        let text = try await MCPService().callListNWCEntries(patronNpub: patronNpub)
        return try NWCDirectoryPayload.decodeList(text)
    }

    func sync(patronNpub: String, entries: [NWCDirectoryEntry]) async throws {
        let text = try await MCPService().callSyncNWCEntries(patronNpub: patronNpub, entries: entries)
        try NWCDirectoryPayload.decodeSync(text)
    }
}

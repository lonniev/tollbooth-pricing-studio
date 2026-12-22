import Foundation
import PricingStudioCore

/// Agentic Pay directory calls through the existing `MCPService`.
struct MCPNWCDirectoryClient: NWCDirectoryClient {
    func list(patronNpub: String) async throws -> NWCDirectorySnapshot {
        try await NWCDirectoryPager.collectAll(
            patronNpub: patronNpub,
            source: MCPNWCDirectoryPageSource()
        )
    }

    func sync(patronNpub: String, entries: [NWCDirectoryEntry]) async throws {
        let text = try await MCPService().callSyncNWCEntries(patronNpub: patronNpub, entries: entries)
        try NWCDirectoryPayload.decodeSync(text)
    }
}

private struct MCPNWCDirectoryPageSource: NWCDirectoryPageSource {
    func fetchPage(
        patronNpub: String,
        limit: Int,
        offset: Int,
        removedLimit: Int,
        removedOffset: Int
    ) async throws -> NWCDirectoryPage {
        let text = try await MCPService().callListNWCEntries(
            patronNpub: patronNpub,
            limit: limit,
            offset: offset,
            removedLimit: removedLimit,
            removedOffset: removedOffset
        )
        return try NWCDirectoryPayload.decodeListPage(text)
    }
}

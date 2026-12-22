import Foundation
import PricingStudioCore

/// Agentic Pay directory calls through the existing `MCPService`.
struct MCPNWCDirectoryClient: NWCDirectoryClient {
    func list(patronNpub: String) async throws -> NWCDirectorySnapshot {
        var pages: [NWCDirectoryPage] = []
        var offset = 0
        var collected = 0
        while true {
            let text = try await MCPService().callListNWCEntries(
                patronNpub: patronNpub,
                limit: NWCDirectoryPayload.maxPageSize,
                offset: offset
            )
            let page = try NWCDirectoryPayload.decodeListPage(text)
            pages.append(page)
            collected += page.entries.count
            if !NWCDirectoryPayload.hasMorePages(after: page, collected: collected) {
                break
            }
            offset += page.entries.count
        }
        return NWCDirectoryPayload.collectPages(pages)
    }

    func sync(patronNpub: String, entries: [NWCDirectoryEntry]) async throws {
        let text = try await MCPService().callSyncNWCEntries(patronNpub: patronNpub, entries: entries)
        try NWCDirectoryPayload.decodeSync(text)
    }
}

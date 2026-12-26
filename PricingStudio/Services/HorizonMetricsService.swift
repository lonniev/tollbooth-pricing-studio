import Foundation
import PricingStudioCore

/// App-facing Horizon metrics reads. Loads the Keychain API key and delegates
/// wire work to `HorizonMetricsClient` in PricingStudioCore.
enum HorizonMetricsService {
    static var isConfigured: Bool {
        let key = KeychainService.loadHorizonAPIKey()?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !key.isEmpty
    }

    static func makeClient(apiKey: String? = nil) throws -> HorizonMetricsClient {
        let key = (apiKey ?? KeychainService.loadHorizonAPIKey() ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return try HorizonMetricsClient(apiKey: key)
    }

    /// `GET /me/organizations` — used by Settings to confirm the saved key.
    static func testConnection(apiKey: String? = nil) async throws -> HorizonOrganization? {
        let client = try makeClient(apiKey: apiKey)
        let page = try await client.listOrganizations(limit: 25)
        return page.items.first
    }

    /// Resolve the operator MCP URL onto a Horizon target and fetch a snapshot.
    static func snapshot(
        forEndpoint endpointURL: String,
        window: HorizonMetricsWindow = .lastHours(24)
    ) async throws -> HorizonTargetSnapshot? {
        let client = try makeClient()
        guard let resolved = try await client.resolveTarget(endpointURL: endpointURL) else {
            return nil
        }
        return try await client.fetchSnapshot(
            organizationId: resolved.organizationId,
            projectId: resolved.project.id,
            targetId: resolved.target.id,
            window: window,
            project: resolved.project,
            target: resolved.target
        )
    }
}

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

    /// Shared org / project / target catalog. Concurrent callers wait on the
    /// same in-flight load so topology does not re-walk Horizon per operator.
    static func loadCatalog(force: Bool = false) async throws -> HorizonCatalog {
        try await catalogCache.catalog(force: force) {
            let client = try makeClient()
            return try await client.loadCatalog()
        }
    }

    static func invalidateCatalog() async {
        await catalogCache.invalidate()
    }

    /// Resolve the operator MCP URL onto a Horizon target and fetch a snapshot.
    static func snapshot(
        forEndpoint endpointURL: String,
        window: HorizonMetricsWindow = .lastHours(24)
    ) async throws -> HorizonTargetSnapshot? {
        let catalog = try await loadCatalog()
        guard let resolved = HorizonTopology.resolve(endpointURL: endpointURL, catalog: catalog) else {
            return nil
        }
        let client = try makeClient()
        return try await client.fetchSnapshot(
            organizationId: resolved.organizationId,
            projectId: resolved.project.id,
            targetId: resolved.target.id,
            window: window,
            project: resolved.project,
            target: resolved.target
        )
    }

    private static let catalogCache = HorizonCatalogCache()
}

/// Session cache for the Horizon catalog. One load serves topology matching
/// and operator observability until the API key changes or Refresh forces it.
actor HorizonCatalogCache {
    private var catalog: HorizonCatalog?
    private var inFlight: Task<HorizonCatalog, Error>?

    func catalog(
        force: Bool,
        loader: @Sendable @escaping () async throws -> HorizonCatalog
    ) async throws -> HorizonCatalog {
        if !force, let catalog {
            return catalog
        }
        if let inFlight {
            let loaded = try await inFlight.value
            if !force {
                return loaded
            }
        }
        let task = Task {
            try await loader()
        }
        inFlight = task
        do {
            let loaded = try await task.value
            catalog = loaded
            inFlight = nil
            return loaded
        } catch {
            inFlight = nil
            throw error
        }
    }

    func invalidate() {
        catalog = nil
        inFlight?.cancel()
        inFlight = nil
    }
}

/// Posted when the Horizon API key is saved or cleared in Settings so
/// Network Topology can reload hosting edges without waiting for a poll.
enum HorizonCatalogInvalidation {
    static let notification = Notification.Name("dpyc.horizonCredentialsChanged")

    static func noteChanged() {
        Task {
            await HorizonMetricsService.invalidateCatalog()
            await MainActor.run {
                NotificationCenter.default.post(name: notification, object: nil)
            }
        }
    }
}

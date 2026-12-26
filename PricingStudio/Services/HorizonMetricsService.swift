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

    static func invalidateSnapshots() async {
        await snapshotCache.invalidate()
        await billingCache.invalidate()
    }

    /// Resolve the operator MCP URL onto a Horizon target and fetch a snapshot.
    static func snapshot(
        forEndpoint endpointURL: String,
        window: HorizonMetricsWindow = .lastHours(24),
        force: Bool = false
    ) async throws -> HorizonTargetSnapshot? {
        let catalog = try await loadCatalog()
        guard let resolved = HorizonTopology.resolve(endpointURL: endpointURL, catalog: catalog) else {
            return nil
        }
        return try await snapshot(for: resolved, window: window, force: force)
    }

    static func snapshot(
        for resolved: HorizonResolvedTarget,
        window: HorizonMetricsWindow = .lastHours(24),
        force: Bool = false
    ) async throws -> HorizonTargetSnapshot {
        try await snapshotCache.snapshot(for: resolved, force: force) {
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
    }

    /// Concurrent snapshots for matched operators. Reuses cached per-target
    /// reads and keeps at most `HorizonFleetAggregator.defaultConcurrency`
    /// snapshot fetches in flight.
    static func fleetSnapshots(
        matches: [HorizonOperatorMatch],
        displayNames: [String: String],
        billedUsdByOperatorId: [String: Double] = [:],
        window: HorizonMetricsWindow = .lastHours(24),
        force: Bool = false
    ) async -> [HorizonOperatorSnapshotResult] {
        await HorizonConcurrentFetch.map(matches) { match in
            let name = displayNames[match.operatorId] ?? match.operatorId
            do {
                let snapshot = try await snapshot(for: match.resolved, window: window, force: force)
                return HorizonOperatorSnapshotResult(
                    operatorId: match.operatorId,
                    displayName: name,
                    snapshot: snapshot,
                    billedUsd: billedUsdByOperatorId[match.operatorId]
                )
            } catch {
                return HorizonOperatorSnapshotResult(
                    operatorId: match.operatorId,
                    displayName: name,
                    error: HorizonMetricsErrorCopy.display(error),
                    billedUsd: billedUsdByOperatorId[match.operatorId]
                )
            }
        }
    }

    /// Org subscription and upcoming invoice. Partial failures stay on the
    /// snapshot as friendly copy.
    static func accountBilling(
        organizationId: String,
        force: Bool = false
    ) async -> HorizonAccountSnapshot {
        await billingCache.account(organizationId: organizationId, force: force) {
            let client = try makeClient()
            async let subscriptionResult = captureBilling(invoice: false) {
                try await client.fetchCurrentSubscription(organizationId: organizationId)
            }
            async let invoiceResult = captureBilling(invoice: true) {
                try await client.fetchUpcomingInvoice(organizationId: organizationId)
            }
            let subscription = await subscriptionResult
            let invoice = await invoiceResult
            return HorizonAccountSnapshot(
                organizationId: organizationId,
                subscription: subscription.value,
                invoice: invoice.value,
                subscriptionError: subscription.error,
                invoiceError: invoice.error
            )
        }
    }

    private static func captureBilling<T: Sendable>(
        invoice: Bool,
        _ work: @Sendable () async throws -> T
    ) async -> (value: T?, error: String?) {
        do {
            return (try await work(), nil)
        } catch {
            return (nil, HorizonMetricsErrorCopy.billingDisplay(error, invoice: invoice))
        }
    }

    private static let catalogCache = HorizonCatalogCache()
    private static let snapshotCache = HorizonSnapshotCache()
    private static let billingCache = HorizonBillingCache()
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

/// Per-target Horizon snapshots shared by the operator inspector and the
/// Prefect Horizon fleet rollup. A short TTL avoids refetching the same
/// 24h window when the steward selects a vendor after an MCP.
actor HorizonSnapshotCache {
    private struct Entry {
        var snapshot: HorizonTargetSnapshot
        var storedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<HorizonTargetSnapshot, Error>] = [:]
    private let ttl: TimeInterval = 90

    func snapshot(
        for resolved: HorizonResolvedTarget,
        force: Bool,
        loader: @Sendable @escaping () async throws -> HorizonTargetSnapshot
    ) async throws -> HorizonTargetSnapshot {
        let key = Self.key(for: resolved)
        if !force, let entry = entries[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return entry.snapshot
        }
        if let existing = inFlight[key] {
            return try await existing.value
        }
        let task = Task {
            try await loader()
        }
        inFlight[key] = task
        do {
            let loaded = try await task.value
            entries[key] = Entry(snapshot: loaded, storedAt: Date())
            inFlight[key] = nil
            return loaded
        } catch {
            inFlight[key] = nil
            throw error
        }
    }

    func invalidate() {
        entries.removeAll()
        for task in inFlight.values {
            task.cancel()
        }
        inFlight.removeAll()
    }

    private static func key(for resolved: HorizonResolvedTarget) -> String {
        "\(resolved.organizationId)|\(resolved.project.id)|\(resolved.target.id)"
    }
}

actor HorizonBillingCache {
    private var entries: [String: HorizonAccountSnapshot] = [:]
    private var inFlight: [String: Task<HorizonAccountSnapshot, Never>] = [:]

    func account(
        organizationId: String,
        force: Bool,
        loader: @Sendable @escaping () async throws -> HorizonAccountSnapshot
    ) async -> HorizonAccountSnapshot {
        if !force, let cached = entries[organizationId] {
            return cached
        }
        if let existing = inFlight[organizationId] {
            return await existing.value
        }
        let task = Task<HorizonAccountSnapshot, Never> {
            do {
                return try await loader()
            } catch {
                return HorizonAccountSnapshot(
                    organizationId: organizationId,
                    subscriptionError: HorizonMetricsErrorCopy.billingDisplay(error),
                    invoiceError: HorizonMetricsErrorCopy.billingDisplay(error, invoice: true)
                )
            }
        }
        inFlight[organizationId] = task
        let loaded = await task.value
        entries[organizationId] = loaded
        inFlight[organizationId] = nil
        return loaded
    }

    func invalidate() {
        entries.removeAll()
        inFlight.removeAll()
    }
}

/// Posted when the Horizon API key is saved or cleared in Settings so
/// Network Topology can reload hosting edges without waiting for a poll.
enum HorizonCatalogInvalidation {
    static let notification = Notification.Name("dpyc.horizonCredentialsChanged")

    static func noteChanged() {
        Task {
            await HorizonMetricsService.invalidateCatalog()
            await HorizonMetricsService.invalidateSnapshots()
            await MainActor.run {
                NotificationCenter.default.post(name: notification, object: nil)
            }
        }
    }
}

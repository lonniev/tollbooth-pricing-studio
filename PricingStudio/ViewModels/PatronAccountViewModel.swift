import Foundation
import PricingStudioCore
import SwiftData

@MainActor
@Observable
final class PatronAccountViewModel {

    // MARK: - State

    enum State: Sendable {
        case idle
        case loading
        case loaded
        case error(String)
    }

    private(set) var state: State = .idle
    var operatorBalances: [OperatorBalance] = []

    // MARK: - Per-Operator Balance

    struct OperatorBalance: Identifiable {
        let id: String  // operator npub
        let operatorName: String
        let endpoint: String
        var balanceState: BalanceState
    }

    enum BalanceState {
        case loading
        case loaded(BalanceResult)
        case error(String)
    }

    struct BalanceResult {
        let balanceApiSats: Int
        let totalDeposited: Int
        let totalConsumed: Int
        let totalExpired: Int
        let activeTranches: Int
        let expiringWithin24h: Int
        let nextExpiration: Date?
        var tranches: [TrancheDetail] = []
        var pendingInvoiceCount: Int = 0
        var pendingInvoiceIds: [String] = []
        var invoiceSummary: InvoiceSummary?
    }

    struct InvoiceSummary {
        let totalInvoices: Int
        let settledCount: Int
        let pendingCount: Int
        let totalRealSats: Int
        let totalApiSatsCredited: Int
    }

    struct TrancheDetail: Identifiable {
        let id: String
        let amountSats: Int
        let remainingSats: Int
        let expiresAt: Date?
        let createdAt: Date?
    }

    // MARK: - Invoice History

    enum InvoiceHistoryState {
        case idle
        case loading
        case loaded([MCPService.InvoiceLineItem])
        case error(String)
    }

    /// Per-operator invoice history, keyed by operator npub
    var invoiceHistoryStates: [String: InvoiceHistoryState] = [:]
    /// The paying actor whose invoices currently occupy `invoiceHistoryStates`.
    /// Invoice rows are keyed by cashier, so this is what tells the Invoices
    /// tab whether those rows belong to the patron on screen.
    private(set) var invoiceHistoryNpub: String?

    /// Whose balances and invoices the pane is allowed to show.
    private var loadGate = PatronAccountLoadGate()

    func fetchInvoiceHistory(for patron: Patron, operator op: Operator) async {
        guard let endpointString = op.mcpEndpointURL,
              let endpointURL = URL(string: endpointString) else { return }

        guard claimDisplay(for: patron.npub) else { return }
        let token = loadGate.generation
        invoiceHistoryStates[op.npub] = .loading

        do {
            let result = try await mcpService.callAccountStatement(
                endpointURL: endpointURL,
                patronNpub: patron.npub
            )
            guard loadGate.accepts(npub: patron.npub, generation: token) else { return }
            invoiceHistoryStates[op.npub] = .loaded(result.invoiceItems)
            invoiceHistoryNpub = patron.npub
        } catch {
            guard loadGate.accepts(npub: patron.npub, generation: token) else { return }
            invoiceHistoryStates[op.npub] = .error(error.localizedDescription)
            invoiceHistoryNpub = patron.npub
        }
    }

    func loadAllInvoiceHistory(forNpub npub: String, sources: [InvoiceSource]) async {
        guard claimDisplay(for: npub) else { return }
        await _loadAllInvoiceHistory(patronNpub: npub, sources: sources)
    }

    func loadAllInvoiceHistory(for patron: Patron, sources: [InvoiceSource]) async {
        await loadAllInvoiceHistory(forNpub: patron.npub, sources: sources)
    }

    private func _loadAllInvoiceHistory(patronNpub: String, sources: [InvoiceSource]) async {
        guard loadGate.npub == patronNpub else { return }
        let token = loadGate.generation
        let opInfos: [(npub: String, endpoint: String)] = sources.compactMap { src in
            guard let endpoint = src.mcpEndpointURL else { return nil }
            return (src.npub, endpoint)
        }
        await withTaskGroup(
            of: (npub: String, outcome: Result<[MCPService.InvoiceLineItem], Error>).self
        ) { group in
            for info in opInfos {
                group.addTask {
                    guard let endpointURL = URL(string: info.endpoint) else {
                        return (info.npub, .failure(MCPError.connectionFailed("Invalid endpoint URL")))
                    }
                    do {
                        let result = try await self.mcpService.callAccountStatement(
                            endpointURL: endpointURL,
                            patronNpub: patronNpub
                        )
                        return (info.npub, .success(result.invoiceItems))
                    } catch {
                        return (info.npub, .failure(error))
                    }
                }
            }
            for await (npub, outcome) in group {
                guard loadGate.accepts(npub: patronNpub, generation: token) else { continue }
                switch outcome {
                case .success(let items):
                    invoiceHistoryStates[npub] = .loaded(items)
                    invoiceHistoryNpub = patronNpub
                case .failure(let error):
                    // A transient refresh failure (network, MCP hiccup,
                    // session blip) must not destroy already-loaded data
                    // for THIS actor. Prior rows from a different patron
                    // are never kept — those cashiers are shared, so the
                    // leftover invoices would look like the new patron's.
                    if invoiceHistoryNpub == patronNpub,
                       case .loaded = invoiceHistoryStates[npub] {
                        TrafficLogger.shared.log(
                            .error,
                            label: "Invoice History Refresh",
                            detail: "Refresh failed for \(npub.prefix(16))… — keeping prior data: \(error.localizedDescription)",
                            npub: npub
                        )
                    } else {
                        TrafficLogger.shared.log(
                            .error,
                            label: "Invoice History Load",
                            detail: "Initial load failed for \(npub.prefix(16))…: \(error.localizedDescription)",
                            npub: npub
                        )
                        invoiceHistoryStates[npub] = .error(error.localizedDescription)
                        invoiceHistoryNpub = patronNpub
                    }
                }
            }
        }
        if loadGate.accepts(npub: patronNpub, generation: token), invoiceHistoryNpub != patronNpub {
            // No cashier returned a row (or every source lacked an endpoint).
            // Stamp the actor anyway so the Invoices tab stops treating the
            // pane as still belonging to the previous selection.
            invoiceHistoryNpub = patronNpub
        }
    }

    // MARK: - Cache

    private var balanceCache: [String: CachedBalance] = [:]
    private static let cacheDuration: TimeInterval = 120

    private struct CachedBalance {
        let balances: [OperatorBalance]
        let fetchedAt: Date
    }

    // MARK: - Infographic

    enum InfographicState: Equatable {
        case idle
        case loading
        case loaded(InfographicContent)
        case error(String)

        var isError: Bool {
            if case .error = self { return true }
            return false
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.loading, .loading): return true
            case (.error(let a), .error(let b)): return a == b
            case (.loaded(let a), .loaded(let b)): return a == b
            default: return false
            }
        }
    }

    enum InfographicContent: Equatable {
        case svg(String)
        case png(Data)
    }

    /// Per-operator infographic state, keyed by operator npub
    var infographicStates: [String: InfographicState] = [:]

    func fetchInfographic(for patron: Patron, operator op: Operator) async {
        guard let endpoint = op.mcpEndpointURL else { return }
        await fetchInfographic(patronNpub: patron.npub, serviceNpub: op.npub, endpoint: endpoint)
    }

    func fetchInfographic(patronNpub: String, serviceNpub: String, endpoint: String) async {
        guard let endpointURL = URL(string: endpoint) else { return }

        guard claimDisplay(for: patronNpub) else { return }
        let token = loadGate.generation
        infographicStates[serviceNpub] = .loading

        do {
            let result = try await mcpService.callAccountStatementInfographic(
                endpointURL: endpointURL,
                patronNpub: patronNpub
            )
            guard loadGate.accepts(npub: patronNpub, generation: token) else { return }

            if let svg = result.svgContent {
                infographicStates[serviceNpub] = .loaded(.svg(svg))
            } else if let pngBase64 = result.pngBase64,
                      let data = Data(base64Encoded: pngBase64) {
                infographicStates[serviceNpub] = .loaded(.png(data))
            } else {
                infographicStates[serviceNpub] = .error("No image data in response")
            }
        } catch {
            guard loadGate.accepts(npub: patronNpub, generation: token) else { return }
            infographicStates[serviceNpub] = .error(error.localizedDescription)
        }
    }

    // MARK: - Services

    private let mcpService = MCPService()

    // MARK: - Load

    func loadBalances(for patron: Patron, sources: [InvoiceSource]) async {
        guard claimDisplay(for: patron.npub) else { return }
        let token = loadGate.generation
        let mcpSources = sources.filter { $0.mcpEndpointURL != nil }

        guard !mcpSources.isEmpty else {
            guard loadGate.accepts(npub: patron.npub, generation: token) else { return }
            operatorBalances = []
            state = .loaded
            return
        }

        // Check cache
        if let cached = balanceCache[patron.npub],
           Date().timeIntervalSince(cached.fetchedAt) < Self.cacheDuration {
            guard loadGate.accepts(npub: patron.npub, generation: token) else { return }
            operatorBalances = cached.balances
            state = .loaded
            return
        }

        await _loadBalances(patronNpub: patron.npub, sources: sources)
    }

    private func _loadBalances(patronNpub: String, sources: [InvoiceSource]) async {
        guard loadGate.npub == patronNpub else { return }
        let token = loadGate.generation
        let mcpSources = sources.filter { $0.mcpEndpointURL != nil }

        guard !mcpSources.isEmpty else {
            guard loadGate.accepts(npub: patronNpub, generation: token) else { return }
            operatorBalances = []
            state = .loaded
            return
        }

        // Initialize with loading states
        guard loadGate.accepts(npub: patronNpub, generation: token) else { return }
        operatorBalances = mcpSources.map { src in
            OperatorBalance(
                id: src.npub,
                operatorName: src.displayName,
                endpoint: src.mcpEndpointURL ?? "",
                balanceState: .loading
            )
        }
        state = .loading

        // Fetch all balances in parallel
        let opEndpoints: [(npub: String, endpoint: String)] = mcpSources.compactMap { src in
            guard let ep = src.mcpEndpointURL else { return nil }
            return (src.npub, ep)
        }
        var fetched: [OperatorBalance] = operatorBalances
        await withTaskGroup(of: (String, BalanceState).self) { group in
            for info in opEndpoints {
                group.addTask {
                    guard let endpointURL = URL(string: info.endpoint) else {
                        return (info.npub, .error("Invalid endpoint URL"))
                    }
                    let result = await self.fetchBalance(
                        patronNpub: patronNpub,
                        operatorNpub: info.npub,
                        endpointURL: endpointURL
                    )
                    return (info.npub, result)
                }
            }
            for await (npub, result) in group {
                if let idx = fetched.firstIndex(where: { $0.id == npub }) {
                    fetched[idx].balanceState = result
                }
            }
        }

        // Cache even if the pane has moved on — the cache is keyed by
        // patron — but never paint another patron's balances on screen.
        balanceCache[patronNpub] = CachedBalance(
            balances: fetched,
            fetchedAt: Date()
        )
        guard loadGate.accepts(npub: patronNpub, generation: token) else { return }
        operatorBalances = fetched
        state = .loaded
    }

    func forceRefresh(forNpub npub: String, sources: [InvoiceSource]) async {
        guard claimDisplay(for: npub) else { return }
        let token = loadGate.generation
        balanceCache.removeValue(forKey: npub)

        // Both methods are internally parallelized across sources,
        // so sequential dispatch here avoids Sendable issues.
        await _loadBalances(patronNpub: npub, sources: sources)
        guard loadGate.accepts(npub: npub, generation: token) else { return }
        await _loadAllInvoiceHistory(patronNpub: npub, sources: sources)
    }

    func forceRefresh(for patron: Patron, sources: [InvoiceSource]) async {
        await forceRefresh(forNpub: patron.npub, sources: sources)
    }

    // MARK: - Invoice Reconciliation

    struct ReconcileResult {
        let settled: Int
        let expired: Int
        let stillPending: Int
        let creditsGained: Int
    }

    func reconcilePendingInvoices(
        patronNpub: String,
        operatorEndpoint: String,
        pendingInvoiceIds: [String]
    ) async throws -> ReconcileResult {
        guard let endpointURL = URL(string: operatorEndpoint) else {
            throw MCPError.connectionFailed("Invalid endpoint URL")
        }

        var settled = 0, expired = 0, stillPending = 0, creditsGained = 0

        for invoiceId in pendingInvoiceIds {
            do {
                let result = try await mcpService.callCheckPayment(
                    endpointURL: endpointURL,
                    invoiceId: invoiceId,
                    npub: patronNpub
                )
                switch result.status {
                case "Settled":
                    settled += 1
                    creditsGained += result.creditsGranted
                case "Expired", "Invalid":
                    expired += 1
                default:
                    stillPending += 1
                }
            } catch {
                stillPending += 1
            }
        }

        // Invalidate cache so next balance load picks up changes
        balanceCache.removeAll()

        return ReconcileResult(
            settled: settled,
            expired: expired,
            stillPending: stillPending,
            creditsGained: creditsGained
        )
    }

    func reset() {
        selectActor(nil)
    }

    /// Point the shared account pane at `npub` and drop the previous
    /// actor's balances, invoices, and infographics. Call this when the
    /// sidebar selection changes so a late load for the old actor cannot
    /// claim the pane again.
    func selectActor(_ npub: String?) {
        if PatronDetailReload.selectionChanged(from: loadGate.npub, to: npub) {
            operatorBalances = []
            invoiceHistoryStates = [:]
            invoiceHistoryNpub = nil
            infographicStates = [:]
            state = .idle
        }
        loadGate.activate(npub: npub)
    }

    /// A load may fill the pane only for the actor currently selected.
    /// The first load is allowed to claim an empty pane; a stale load for
    /// a previous actor is refused so it cannot paint over the new one.
    private func claimDisplay(for npub: String) -> Bool {
        if loadGate.npub == nil {
            selectActor(npub)
        }
        return loadGate.npub == npub
    }

    // MARK: - Private

    private func fetchBalance(
        patronNpub: String,
        operatorNpub: String,
        endpointURL: URL
    ) async -> BalanceState {
        do {
            let result = try await mcpService.callCheckBalance(
                endpointURL: endpointURL,
                patronNpub: patronNpub
            )
            return .loaded(result)
        } catch {
            return .error(error.localizedDescription)
        }
    }

}

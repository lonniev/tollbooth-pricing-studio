import Foundation
import PricingStudioCore
import SwiftUI

// MARK: - Topology Data Structures

enum NetworkTier: String, Sendable {
    case oracle
    case primeAuthority
    case authority
    case `operator`
    case vendor

    var color: Color {
        switch self {
        case .oracle: return .teal
        case .primeAuthority: return .purple
        case .authority: return .blue
        case .operator: return .orange
        case .vendor: return .mint
        }
    }

    var iconName: String {
        switch self {
        case .oracle: return "owl"  // SF Symbols — fallback handled in view
        case .primeAuthority: return "building.columns.fill"
        case .authority: return "building.columns"
        case .operator: return "server.rack"
        case .vendor: return "cloud.fill"
        }
    }

    var nodeRadius: CGFloat {
        switch self {
        case .oracle: return 22
        case .primeAuthority: return 24
        case .authority: return 20
        case .operator: return 16
        case .vendor: return 14
        }
    }

    var depthIndex: Int {
        switch self {
        case .oracle: return -1  // pinned, outside hierarchy
        case .primeAuthority: return 0
        case .authority: return 1
        case .operator: return 2
        case .vendor: return 3
        }
    }
}

struct TopologyNode: Identifiable, Sendable {
    let id: String  // npub
    let displayName: String
    let tier: NetworkTier
    var children: [TopologyNode]
}

// MARK: - ViewModel

@MainActor
@Observable
final class TopologyViewModel {

    private(set) var roots: [TopologyNode] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// In-memory vitals keyed by operator npub. Never written to SwiftData.
    private(set) var vitalsByNpub: [String: NodeVitals] = [:]
    private(set) var fleetSnapshot = FleetTelemetry.aggregate([])
    /// Layer 2 Authority vendor-billed snapshot. Nil until a live read or fixture lands.
    private(set) var vendorSpend: VendorSpendSnapshot?
    /// Calm when the Authority wheel predates `network_vendor_spend`.
    private(set) var vendorSpendUnavailable = false
    /// True while a user-initiated topology Refresh is in flight.
    private(set) var isRefreshing = false
    /// Local Horizon catalog after a successful org/target load.
    private(set) var horizonCatalog: HorizonCatalog?
    /// Operators whose MCP URLs matched a Horizon target in `horizonCatalog`.
    private(set) var horizonMatches: [HorizonOperatorMatch] = []
    /// True after the local Horizon API key resolved the org/target catalog.
    private(set) var horizonCatalogResolved = false
    /// Calm Horizon catalog failure copy. Never raw JSON.
    private(set) var horizonCatalogFailure: String?
    /// Bumped when Horizon catalog or metrics caches are force-refreshed so
    /// the vendor inspector reloads billing and fleet snapshots.
    private(set) var horizonInspectorEpoch = 0
    private var pollGeneration = 0
    private var lastOperators: [Operator] = []
    private let vitalsSurvey = TopologyVitalsSurvey()
    private let vitalsFetcher: any TopologyVitalsFetching

    init(vitalsFetcher: any TopologyVitalsFetching = MCPTopologyVitalsFetcher()) {
        self.vitalsFetcher = vitalsFetcher
    }

    func buildTopology(
        authorities: [Authority],
        operators: [Operator]
    ) async {
        isLoading = true
        errorMessage = nil
        lastOperators = operators

        do {
            let entries = try await RegistryService.fetchRegistry()
            roots = Self.deduped(buildTree(authorities: authorities, operators: operators, entries: entries))
        } catch {
            // Fallback: build from local data only
            roots = Self.deduped(buildTreeFromLocalData(authorities: authorities, operators: operators))
        }

        isLoading = false
        seedPreviewVitalsIfNeeded(operators: operators)
        await refreshHorizonCatalog(operators: operators, force: false)
    }

    /// Poll `service_status` while the topology canvas is visible.
    /// Cancel the surrounding `.task` to stop; nothing is persisted.
    func pollVitals(operators: [Operator], authorities: [Authority]) async {
        pollGeneration += 1
        let generation = pollGeneration
        while !Task.isCancelled && generation == pollGeneration {
            // A courier delivery that landed while this canvas was off-screen
            // still needs one cache-busting vendor-spend read. Later polls
            // honor the Authority's hourly snapshot.
            let forceVendorRefresh = AuthorityReadInvalidation.shared.consumePendingForceVendorRefresh()
            await refreshVitals(
                operators: operators,
                authorities: authorities,
                forceVendorRefresh: forceVendorRefresh
            )
            await refreshHorizonCatalog(operators: operators, force: false)
            try? await Task.sleep(for: .seconds(20))
        }
    }

    func stopPolling() {
        pollGeneration += 1
        vitalsSurvey.invalidate()
    }

    func refreshVitals(
        operators: [Operator],
        authorities: [Authority],
        forceVendorRefresh: Bool = false
    ) async {
        lastOperators = operators
        let generation = pollGeneration
        let probes = Self.vitalsProbes(operators: operators, authorities: authorities)
        let previewing = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        let vendorTarget = previewing ? nil : Self.vendorSpendTarget(authorities: authorities)

        await vitalsSurvey.refresh(
            probes: probes,
            vendorSpendTarget: vendorTarget,
            forceVendorRefresh: forceVendorRefresh,
            fetcher: vitalsFetcher
        ) { [weak self] in
            guard let self, generation == self.pollGeneration, !Task.isCancelled else { return }
            self.publishSurvey()
        }

        guard generation == pollGeneration, !Task.isCancelled else { return }

        // Previews (and fixture canvases) overlay example telemetry when no
        // operator is self-sensing yet, so Phase 1C UX is visible before 1B.
        if previewing {
            if vitalsSurvey.vitalsByNpub.values.allSatisfy({ !$0.selfSensing }) {
                vitalsSurvey.mergeVitals(SampleFleetVitals.sampleVitalsByNpub(operators: operators))
            }
            vitalsSurvey.applyVendorSpend(SampleFleetVitals.sampleVendorSpend)
        }

        publishSurvey()
    }

    /// Owner-gated Layer 2 read. A missing tool stays calm: Layer 1 telemetry
    /// continues, and the bar keeps its sats labels.
    func refreshVendorSpend(authorities: [Authority], forceRefresh: Bool) async {
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            vendorSpend = SampleFleetVitals.sampleVendorSpend
            vendorSpendUnavailable = false
            vitalsSurvey.applyVendorSpend(SampleFleetVitals.sampleVendorSpend)
            return
        }

        guard let target = Self.vendorSpendTarget(authorities: authorities) else {
            return
        }

        let generation = pollGeneration
        await vitalsSurvey.refreshVendorSpend(
            target: target,
            forceRefresh: forceRefresh,
            fetcher: vitalsFetcher
        ) { [weak self] in
            guard let self, generation == self.pollGeneration, !Task.isCancelled else { return }
            self.publishSurvey()
        }
    }

    func forceRefreshVendorSpend(authorities: [Authority]) async {
        await refreshVendorSpend(
            authorities: authorities,
            forceRefresh: AuthorityReadRefresh.forceRefresh(for: .manual)
        )
    }

    /// User tapped Refresh on Network Topology. Rebuilds the tree and
    /// re-reads vitals plus vendor spend with `force_refresh: true`.
    func refreshFromUser(operators: [Operator], authorities: [Authority]) async {
        isRefreshing = true
        defer { isRefreshing = false }
        AuthorityReadInvalidation.shared.clearPendingForceVendorRefresh()
        await buildTopology(authorities: authorities, operators: operators)
        await refreshVitals(
            operators: operators,
            authorities: authorities,
            forceVendorRefresh: AuthorityReadRefresh.forceRefresh(for: .manual)
        )
        await HorizonMetricsService.invalidateSnapshots()
        horizonInspectorEpoch += 1
        await refreshHorizonCatalog(operators: operators, force: true)
    }

    /// Secrets just landed (or were forgotten). Skip the hourly vendor-spend
    /// cache so newly configured vendors stop showing `configured: false`.
    func refreshAfterCredentialsChanged(operators: [Operator], authorities: [Authority]) async {
        AuthorityReadInvalidation.shared.clearPendingForceVendorRefresh()
        await refreshVitals(
            operators: operators,
            authorities: authorities,
            forceVendorRefresh: AuthorityReadRefresh.forceRefresh(for: .credentialsChanged)
        )
        await refreshHorizonCatalog(operators: operators, force: false)
    }

    /// Horizon API key saved or cleared. Drop the cached catalog and rematch.
    func refreshAfterHorizonCredentialsChanged(operators: [Operator]) async {
        lastOperators = operators
        await HorizonMetricsService.invalidateCatalog()
        await HorizonMetricsService.invalidateSnapshots()
        horizonInspectorEpoch += 1
        await refreshHorizonCatalog(operators: operators, force: true)
    }

    /// Load or reuse the Horizon catalog, then match operators locally.
    func refreshHorizonCatalog(operators: [Operator], force: Bool) async {
        lastOperators = operators
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return
        }
        guard HorizonMetricsService.isConfigured else {
            horizonCatalog = nil
            horizonMatches = []
            horizonCatalogResolved = false
            horizonCatalogFailure = nil
            return
        }

        do {
            let catalog = try await HorizonMetricsService.loadCatalog(force: force)
            horizonCatalog = catalog
            horizonMatches = HorizonTopology.matches(
                operators: operators.map {
                    HorizonTopologyOperator(id: $0.npub, endpointURL: $0.mcpEndpointURL)
                },
                catalog: catalog
            )
            horizonCatalogResolved = true
            horizonCatalogFailure = nil
            if force {
                await HorizonMetricsService.invalidateSnapshots()
                horizonInspectorEpoch += 1
            }
        } catch {
            let copy = HorizonMetricsErrorCopy.display(error)
            horizonCatalogFailure = copy
            if isHorizonAuthFailure(error) {
                horizonCatalog = nil
                horizonMatches = []
                horizonCatalogResolved = false
            } else if horizonCatalog == nil {
                horizonMatches = []
                horizonCatalogResolved = false
            } else if let catalog = horizonCatalog {
                horizonMatches = HorizonTopology.matches(
                    operators: operators.map {
                        HorizonTopologyOperator(id: $0.npub, endpointURL: $0.mcpEndpointURL)
                    },
                    catalog: catalog
                )
            }
        }
    }

    private func isHorizonAuthFailure(_ error: Error) -> Bool {
        guard let horizon = error as? HorizonMetricsError else { return false }
        switch horizon {
        case .missingApiKey, .unauthorized, .forbidden:
            return true
        default:
            return false
        }
    }

    private func seedPreviewVitalsIfNeeded(operators: [Operator]) {
        guard vitalsByNpub.isEmpty else { return }
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            vitalsSurvey.replaceVitals(SampleFleetVitals.sampleVitalsByNpub(operators: operators))
            vitalsSurvey.applyVendorSpend(SampleFleetVitals.sampleVendorSpend)
            publishSurvey()
        }
    }

    func applyFixtureVitals(_ fixtures: [String: NodeVitals]) {
        vitalsSurvey.replaceVitals(fixtures)
        vitalsSurvey.applyVendorSpend(SampleFleetVitals.sampleVendorSpend)
        publishSurvey()
    }

    private func publishSurvey() {
        vitalsByNpub = vitalsSurvey.vitalsByNpub
        fleetSnapshot = vitalsSurvey.fleetSnapshot
        vendorSpend = vitalsSurvey.vendorSpend
        vendorSpendUnavailable = vitalsSurvey.vendorSpendUnavailable
    }

    private static func vitalsProbes(
        operators: [Operator],
        authorities: [Authority]
    ) -> [TopologyVitalsProbe] {
        var probes: [TopologyVitalsProbe] = operators.map { op in
            let url = op.mcpEndpointURL.flatMap(URL.init(string:))
            return TopologyVitalsProbe(nodeId: op.npub, endpointURL: url, role: .operator)
        }
        for auth in authorities where !auth.isPrime {
            guard let urlStr = auth.mcpEndpointURL, let url = URL(string: urlStr) else { continue }
            probes.append(TopologyVitalsProbe(nodeId: auth.npub, endpointURL: url, role: .authority))
        }
        return probes
    }

    private static func vendorSpendTarget(authorities: [Authority]) -> TopologyVendorSpendTarget? {
        guard let authority = authorities.first(where: { !$0.isPrime && $0.mcpEndpointURL != nil }),
              let urlStr = authority.mcpEndpointURL,
              let url = URL(string: urlStr) else {
            return nil
        }
        return TopologyVendorSpendTarget(authorityNpub: authority.npub, authorityURL: url)
    }

    var vendorNodes: [TopologyNode] {
        let observations = layer1VendorObservations
        if let vendorSpend {
            var nodes = vendorSpend.orderedVendors.map { row in
                TopologyNode(
                    id: row.topologyId,
                    displayName: row.name,
                    tier: .vendor,
                    children: []
                )
            }
            let existing = Set(nodes.map(\.id))
            for extra in VendorEdgeFilter.extraVendorNodes(
                observations: observations,
                existingIds: existing,
                canonicalize: true
            ) {
                nodes.append(TopologyNode(
                    id: extra.id,
                    displayName: extra.displayName,
                    tier: .vendor,
                    children: []
                ))
            }
            if HorizonTopology.shouldIncludeHorizonVendorNode(
                existingIds: Set(nodes.map(\.id)),
                catalogResolved: horizonCatalogResolved
            ) {
                nodes.append(TopologyNode(
                    id: HorizonTopology.topologyVendorId,
                    displayName: VendorSpend.displayName(for: HorizonTopology.vendorKey),
                    tier: .vendor,
                    children: []
                ))
            }
            return nodes
        }
        var seen: [String: TopologyNode] = [:]
        for observation in observations {
            let id = VendorEdgeFilter.resolvedVendorId(
                host: observation.host,
                name: observation.name,
                canonicalize: false
            )
            if seen[id] == nil {
                seen[id] = TopologyNode(
                    id: id,
                    displayName: observation.name,
                    tier: .vendor,
                    children: []
                )
            }
        }
        if HorizonTopology.shouldIncludeHorizonVendorNode(
            existingIds: Set(seen.keys),
            catalogResolved: horizonCatalogResolved
        ) {
            seen[HorizonTopology.topologyVendorId] = TopologyNode(
                id: HorizonTopology.topologyVendorId,
                displayName: VendorSpend.displayName(for: HorizonTopology.vendorKey),
                tier: .vendor,
                children: []
            )
        }
        return seen.values.sorted { $0.displayName < $1.displayName }
    }

    var layer2VendorEdges: [VendorEdge] {
        guard let vendorSpend else { return [] }
        return VendorSpend.vendorEdges(
            snapshot: vendorSpend,
            operatorIdsBySlug: operatorIdsBySlug
        )
    }

    var vendorEdges: [VendorEdge] {
        let observations = layer1VendorObservations
        let horizon = HorizonTopology.edges(from: horizonMatches)
        if vendorSpend != nil {
            let merged = VendorEdgeFilter.mergedEdges(
                layer2: layer2VendorEdges,
                layer1: observations,
                canonicalize: true
            )
            return HorizonTopology.mergeEdges(
                existing: merged,
                horizon: horizon,
                layer2: layer2VendorEdges
            )
        }
        return HorizonTopology.mergeEdges(
            existing: VendorEdgeFilter.layer1Edges(observations: observations, canonicalize: false),
            horizon: horizon,
            layer2: []
        )
    }

    private var layer1VendorObservations: [VendorEdgeFilter.Layer1VendorObservation] {
        var observations: [VendorEdgeFilter.Layer1VendorObservation] = []
        for (npub, vitals) in vitalsByNpub {
            for vendor in vitals.vendors {
                observations.append(VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: npub,
                    host: vendor.host,
                    name: vendor.name,
                    costSats: vendor.costSats,
                    durationSeconds: vendor.durationSeconds
                ))
            }
        }
        return observations
    }

    var operatorIdsBySlug: [String: String] {
        var map: [String: String] = [:]
        for op in lastOperators {
            for slug in VendorSpend.candidateSlugs(
                slug: vitalsByNpub[op.npub]?.slug,
                displayName: op.displayName
            ) {
                if map[slug] == nil { map[slug] = op.npub }
            }
        }
        for (npub, vitals) in vitalsByNpub {
            if let slug = vitals.slug {
                let normalized = VendorSpend.normalizeOperatorSlug(slug)
                if map[normalized] == nil { map[normalized] = npub }
            }
        }
        return map
    }

    func vendorSpendRow(forTopologyId id: String) -> VendorSpendRow? {
        guard let vendorId = VendorSpend.vendorId(fromTopologyId: id) else { return nil }
        let authority = vendorSpend?.vendor(id: vendorId)
            ?? vendorSpend?.orderedVendors.first(where: { $0.topologyId == id })
        if vendorId == HorizonTopology.vendorKey {
            return HorizonTopology.overlayVendorRow(
                authority: authority,
                catalogResolved: horizonCatalogResolved,
                matchCount: horizonMatches.count,
                organizationLabel: horizonCatalog?.organizationLabel
            )
        }
        return authority
    }

    var horizonVendorInspectorStatus: HorizonVendorInspectorStatus {
        HorizonTopology.inspectorStatus(
            catalogResolved: horizonCatalogResolved,
            catalog: horizonCatalog,
            matchCount: horizonMatches.count,
            failureMessage: horizonCatalogFailure,
            matches: horizonMatches
        )
    }

    var operatorDisplayNames: [String: String] {
        var names: [String: String] = [:]
        for operatorNode in lastOperators {
            names[operatorNode.npub] = operatorNode.displayName
        }
        return names
    }

    func billedHorizonUsdByOperatorId() -> [String: Double] {
        let row = vendorSpend?.vendor(id: HorizonTopology.vendorKey)
        let operators = lastOperators.map { op in
            (
                id: op.npub,
                slug: vitalsByNpub[op.npub]?.slug,
                displayName: op.displayName
            )
        }
        return HorizonFleetAggregator.billedUsdByOperatorId(
            byOperator: row?.byOperator ?? [:],
            operators: operators
        )
    }

    func attributedVendorSpend(forOperator npub: String, displayName: String) -> Double {
        vendorSpend?.attributedDailyUsd(
            slug: vitalsByNpub[npub]?.slug,
            displayName: displayName
        ) ?? 0
    }

    var fleetMaxBurn: Double {
        if vendorSpend != nil {
            let attributed = lastOperators.map {
                attributedVendorSpend(forOperator: $0.npub, displayName: $0.displayName)
            }.max() ?? 0
            return max(attributed, 1)
        }
        return vitalsByNpub.values.map(\.burnSatsPerDay).max() ?? 1
    }

    /// Collapse any npub that appears more than once in the forest to its first
    /// occurrence. A CloudKit import can momentarily surface duplicate entities,
    /// and a repeated id in the rendered tree corrupts SwiftUI's diff (a
    /// duplicate-id `ForEach`, or a `List`/`OutlineGroup` batch-update abort).
    /// Depth-first so the shallowest placement wins.
    private static func deduped(_ nodes: [TopologyNode], seen: inout Set<String>) -> [TopologyNode] {
        var result: [TopologyNode] = []
        for node in nodes {
            guard seen.insert(node.id).inserted else { continue }
            let kids = deduped(node.children, seen: &seen)
            result.append(TopologyNode(id: node.id, displayName: node.displayName, tier: node.tier, children: kids))
        }
        return result
    }

    private static func deduped(_ nodes: [TopologyNode]) -> [TopologyNode] {
        var seen = Set<String>()
        return deduped(nodes, seen: &seen)
    }

    // MARK: - Tree Building

    private func buildTree(
        authorities: [Authority],
        operators: [Operator],
        entries: [RegistryService.RegistryEntry]
    ) -> [TopologyNode] {
        // Tolerant of duplicate npubs: synced entities can hold transient
        // duplicates between CloudKit import and the dedupe pass.
        let entryByNpub = Dictionary(entries.map { ($0.npub, $0) }, uniquingKeysWith: { first, _ in first })

        // Find Prime Authority from registry
        let primeEntries = entries.filter { $0.role == "prime_authority" }

        // While we have the registry in hand, persist each local Authority's
        // upstream certifier and backfill its tollbooth-authority MCP
        // endpoint. The Certification Chain's parent-of-Authority relationship is
        // discovered here, not stored separately.
        //
        // Skip Prime: Prime hosts the Oracle, not a tollbooth-authority
        // service. mcpEndpointURL on an Authority means "the authority MCP
        // service URL" — writing the Oracle URL there would cause callers
        // (like InvoiceListView) to issue check_balance / account_statement
        // against the Oracle, which has no such tools.
        for auth in authorities where !auth.isPrime {
            let entry = entryByNpub[auth.npub]
            if let upstream = entry?.upstream_authority_npub,
               auth.parentAuthorityNpub != upstream {
                auth.parentAuthorityNpub = upstream
            }
            if auth.mcpEndpointURL == nil,
               let url = entry?.services?.first?.url {
                auth.mcpEndpointURL = url
            }
        }

        // Build known authority npubs set (from local + registry)
        let localAuthNpubs = Set(authorities.map(\.npub))
        let registryAuthNpubs = Set(entries.filter { $0.role == "authority" || $0.role == "prime_authority" }.map(\.npub))
        let allAuthNpubs = localAuthNpubs.union(registryAuthNpubs)

        // Build operator nodes
        let operatorNodes: [String: TopologyNode] = Dictionary(
            operators.map { op in
                let node = TopologyNode(
                    id: op.npub,
                    displayName: op.displayName,
                    tier: .operator,
                    children: []
                )
                return (op.npub, node)
            },
            uniquingKeysWith: { first, _ in first }
        )

        // Helper: resolve an authority's parent npub from registry, falling back
        // to local SwiftData. Prime entries have no parent (returns nil).
        func parentOf(_ authNpub: String) -> String? {
            if let entry = entryByNpub[authNpub], entry.role != "prime_authority" {
                return entry.upstream_authority_npub
            }
            return authorities.first(where: { $0.npub == authNpub })?.parentAuthorityNpub
        }

        // Resolve display name for an authority — local store wins, then
        // registry, then truncated npub fallback.
        func displayNameFor(_ authNpub: String) -> String {
            if let local = authorities.first(where: { $0.npub == authNpub }) {
                return local.displayName
            }
            if let entry = entryByNpub[authNpub] {
                return entry.display_name ?? "Authority"
            }
            return "Authority \(authNpub.prefix(12))…"
        }

        // Build authority nodes recursively so a registered upstream chain
        // (Prime → NA → NE) actually renders as a chain instead of being
        // flattened under Prime. Includes operator children for each
        // authority. Cycle-guard via a visited set so a malformed registry
        // can't infinite-loop.
        let nonPrimeAuthNpubs = allAuthNpubs.subtracting(primeEntries.map(\.npub))

        func buildAuthorityNode(_ authNpub: String, visited: Set<String>) -> TopologyNode {
            let nextVisited = visited.union([authNpub])
            let operatorChildren = operators
                .filter { $0.authorityNpub == authNpub }
                .compactMap { operatorNodes[$0.npub] }
            let subAuthorityChildren = nonPrimeAuthNpubs
                .filter { !nextVisited.contains($0) && parentOf($0) == authNpub }
                .map { buildAuthorityNode($0, visited: nextVisited) }
            return TopologyNode(
                id: authNpub,
                displayName: displayNameFor(authNpub),
                tier: .authority,
                children: subAuthorityChildren + operatorChildren
            )
        }

        // Authorities whose upstream is unknown (no registry entry, no local
        // parent) hang directly off Prime so they remain visible while their
        // chain pointer is being resolved.
        let primeNpubs = Set(primeEntries.map(\.npub))
        let orphanedAuthNpubs = nonPrimeAuthNpubs.filter { authNpub in
            guard let parent = parentOf(authNpub) else { return true }
            return parent.isEmpty || !primeNpubs.contains(parent) && !nonPrimeAuthNpubs.contains(parent)
        }

        // Unattached operators (no authorityNpub or authority not known)
        let attachedNpubs = Set(operators.filter { op in
            guard let authNpub = op.authorityNpub else { return false }
            return allAuthNpubs.contains(authNpub)
        }.map(\.npub))
        let unattachedOps = operators
            .filter { !attachedNpubs.contains($0.npub) }
            .compactMap { operatorNodes[$0.npub] }

        // Build Prime node(s) — children are authorities whose upstream IS
        // Prime, recursively expanded, plus any orphans. Unattached operators
        // do NOT hang under Prime (would misleadingly suggest Prime adopted
        // them); they go in a sibling virtual "Unregistered Operators" node.
        var primeNodes: [TopologyNode] = primeEntries.map { entry in
            let directChildren = nonPrimeAuthNpubs
                .filter { parentOf($0) == entry.npub }
                .map { buildAuthorityNode($0, visited: [entry.npub]) }
            let orphanChildren = orphanedAuthNpubs
                .map { buildAuthorityNode($0, visited: [entry.npub]) }
            return TopologyNode(
                id: entry.npub,
                displayName: entry.display_name ?? "Prime Authority",
                tier: .primeAuthority,
                children: directChildren + orphanChildren
            )
        }

        if primeNodes.isEmpty {
            // No Prime in registry — create a virtual root containing every
            // top-level authority (any authority without a known parent in
            // this set), recursively built.
            let topLevelAuths = nonPrimeAuthNpubs.filter { parentOf($0).flatMap { nonPrimeAuthNpubs.contains($0) } != true }
            let topAuthorityNodes = topLevelAuths.map { buildAuthorityNode($0, visited: []) }
            if !topAuthorityNodes.isEmpty {
                primeNodes = [TopologyNode(
                    id: "prime",
                    displayName: "DPYC Network",
                    tier: .primeAuthority,
                    children: topAuthorityNodes
                )]
            }
        }

        if !unattachedOps.isEmpty {
            primeNodes.append(TopologyNode(
                id: "unregistered-operators",
                displayName: "Unregistered Operators",
                tier: .primeAuthority,
                children: unattachedOps
            ))
        }

        return primeNodes
    }

    private func buildTreeFromLocalData(
        authorities: [Authority],
        operators: [Operator]
    ) -> [TopologyNode] {
        let authNodes = authorities.map { auth in
            let children = operators
                .filter { $0.authorityNpub == auth.npub }
                .map { TopologyNode(id: $0.npub, displayName: $0.displayName, tier: .operator, children: []) }
            return TopologyNode(id: auth.npub, displayName: auth.displayName, tier: .authority, children: children)
        }

        let authNpubs = Set(authorities.map(\.npub))
        let unattachedOps = operators
            .filter { op in
                guard let authNpub = op.authorityNpub else { return true }
                return !authNpubs.contains(authNpub)
            }
            .map { TopologyNode(id: $0.npub, displayName: $0.displayName, tier: .operator, children: []) }

        var roots: [TopologyNode] = []
        if !authNodes.isEmpty {
            roots.append(TopologyNode(
                id: "prime",
                displayName: "DPYC Network",
                tier: .primeAuthority,
                children: authNodes
            ))
        }
        if !unattachedOps.isEmpty {
            roots.append(TopologyNode(
                id: "unregistered-operators",
                displayName: "Unregistered Operators",
                tier: .primeAuthority,
                children: unattachedOps
            ))
        }
        return roots
    }
}

/// Production fetcher: one `MCPService` actor per call so concurrent
/// `service_status` and vendor-spend reads do not share mutable request state.
/// `MCPService` itself is an actor with no stored session; each method opens
/// its own MCP client and transport.
struct MCPTopologyVitalsFetcher: TopologyVitalsFetching {
    func fetchServiceStatus(endpointURL: URL, nodeId: String) async throws -> NodeVitals {
        try await MCPService().callServiceStatusVitals(endpointURL: endpointURL, nodeId: nodeId)
    }

    func fetchVendorSpend(
        authorityURL: URL,
        authorityNpub: String,
        forceRefresh: Bool
    ) async throws -> VendorSpendSnapshot {
        do {
            return try await MCPService().callNetworkVendorSpend(
                authorityURL: authorityURL,
                authorityNpub: authorityNpub,
                forceRefresh: forceRefresh
            )
        } catch let error as MCPError {
            if case .capabilityUnavailable = error {
                throw TopologyVendorSpendFetchError.unavailable
            }
            throw error
        }
    }
}

import Foundation

/// One operator the topology wants to match onto a Horizon target.
public struct HorizonTopologyOperator: Equatable, Sendable {
    public var id: String
    public var endpointURL: String?

    public init(id: String, endpointURL: String?) {
        self.id = id
        self.endpointURL = endpointURL
    }
}

/// Cached Horizon org / project / target catalog. Matching is local after
/// this snapshot is loaded, so topology does not re-walk the API per operator.
public struct HorizonCatalog: Equatable, Sendable {
    public var organizations: [HorizonOrganization]
    public var projectsByOrganizationId: [String: [HorizonProject]]
    public var targetsByProjectId: [String: [HorizonTarget]]
    public var fetchedAt: Date

    public init(
        organizations: [HorizonOrganization],
        projectsByOrganizationId: [String: [HorizonProject]],
        targetsByProjectId: [String: [HorizonTarget]],
        fetchedAt: Date = Date()
    ) {
        self.organizations = organizations
        self.projectsByOrganizationId = projectsByOrganizationId
        self.targetsByProjectId = targetsByProjectId
        self.fetchedAt = fetchedAt
    }

    public var organizationLabel: String {
        if organizations.isEmpty { return "No organizations" }
        if organizations.count == 1 {
            let organization = organizations[0]
            if !organization.name.isEmpty { return organization.name }
            if !organization.slug.isEmpty { return organization.slug }
            return organization.id
        }
        return "\(organizations.count) organizations"
    }

    public var targetCount: Int {
        targetsByProjectId.values.reduce(0) { $0 + $1.count }
    }

    public var projectCount: Int {
        projectsByOrganizationId.values.reduce(0) { $0 + $1.count }
    }
}

/// Operator MCP URL matched onto a Horizon project and target.
public struct HorizonOperatorMatch: Equatable, Sendable, Identifiable {
    public var id: String { operatorId }
    public var operatorId: String
    public var endpointURL: String
    public var resolved: HorizonResolvedTarget

    public init(operatorId: String, endpointURL: String, resolved: HorizonResolvedTarget) {
        self.operatorId = operatorId
        self.endpointURL = endpointURL
        self.resolved = resolved
    }
}

/// Live catalog status shown when the Prefect Horizon vendor node is selected.
public struct HorizonVendorInspectorStatus: Equatable, Sendable {
    public var connected: Bool
    public var organizationId: String?
    public var organizationLabel: String
    public var matchedOperatorCount: Int
    public var targetCount: Int
    public var statusMessage: String?

    public init(
        connected: Bool,
        organizationId: String? = nil,
        organizationLabel: String = "",
        matchedOperatorCount: Int = 0,
        targetCount: Int = 0,
        statusMessage: String? = nil
    ) {
        self.connected = connected
        self.organizationId = organizationId
        self.organizationLabel = organizationLabel
        self.matchedOperatorCount = matchedOperatorCount
        self.targetCount = targetCount
        self.statusMessage = statusMessage
    }
}

/// Pure Horizon hosting edges and vendor-node status for Network Topology.
public enum HorizonTopology {
    public static let vendorKey = "horizon"
    public static var topologyVendorId: String { VendorSpend.topologyId(for: vendorKey) }

    /// Positive presence so selection and lens ranking see the hosting edge
    /// without inventing Authority-billed dollars.
    public static let presenceWeight: Double = 1

    /// Match `endpointURL` across every organization in a loaded catalog.
    public static func resolve(
        endpointURL: String,
        catalog: HorizonCatalog
    ) -> HorizonResolvedTarget? {
        for organization in catalog.organizations {
            let projects = catalog.projectsByOrganizationId[organization.id] ?? []
            if let match = HorizonTargetResolver.resolve(
                endpointURL: endpointURL,
                projects: projects,
                targetsByProjectId: catalog.targetsByProjectId
            ) {
                return HorizonResolvedTarget(
                    organizationId: organization.id,
                    project: match.project,
                    target: match.target
                )
            }
        }
        return nil
    }

    /// Match every operator that has an MCP endpoint. Operators without a
    /// URL, or whose URL does not land on a catalog target, are omitted.
    public static func matches(
        operators: [HorizonTopologyOperator],
        catalog: HorizonCatalog
    ) -> [HorizonOperatorMatch] {
        var matched: [HorizonOperatorMatch] = []
        var seen = Set<String>()
        for operatorNode in operators {
            guard seen.insert(operatorNode.id).inserted else { continue }
            let endpoint = operatorNode.endpointURL?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !endpoint.isEmpty else { continue }
            guard let resolved = resolve(endpointURL: endpoint, catalog: catalog) else { continue }
            matched.append(HorizonOperatorMatch(
                operatorId: operatorNode.id,
                endpointURL: endpoint,
                resolved: resolved
            ))
        }
        return matched.sorted { $0.operatorId < $1.operatorId }
    }

    /// `operator -> vendor:horizon` edges for catalog matches.
    public static func edges(from matches: [HorizonOperatorMatch]) -> [VendorEdge] {
        matches.map { match in
            VendorEdge(
                operatorId: match.operatorId,
                vendorId: topologyVendorId,
                costSats: presenceWeight
            )
        }
        .sorted { $0.id < $1.id }
    }

    /// Union Horizon hosting edges with Layer 1 + Layer 2 edges.
    /// A positive Layer 2 billed cost for `(operator, vendor:horizon)` wins
    /// and is never duplicated.
    public static func mergeEdges(
        existing: [VendorEdge],
        horizon: [VendorEdge],
        layer2: [VendorEdge]
    ) -> [VendorEdge] {
        var merged: [String: VendorEdge] = [:]
        for edge in existing {
            merged[edge.id] = edge
        }
        let billedHorizonIds = Set(
            layer2
                .filter { $0.vendorId == topologyVendorId && $0.costSats > 0 }
                .map(\.id)
        )
        for edge in horizon where edge.vendorId == topologyVendorId {
            if billedHorizonIds.contains(edge.id) {
                continue
            }
            merged[edge.id] = edge
        }
        return merged.values.sorted { $0.id < $1.id }
    }

    /// Overlay a locally resolved Horizon catalog onto the Authority row.
    /// Auth failure and a missing key leave `authority` unchanged.
    public static func overlayVendorRow(
        authority: VendorSpendRow?,
        catalogResolved: Bool,
        matchCount: Int,
        organizationLabel: String?
    ) -> VendorSpendRow? {
        guard catalogResolved else { return authority }
        if authority?.isError == true { return authority }
        if authority?.isOK == true { return authority }

        var row = authority ?? VendorSpendRow.placeholder(id: vendorKey)
        row.id = vendorKey
        if row.name.isEmpty {
            row.name = VendorSpend.displayName(for: vendorKey)
        }
        row.configured = true
        row.status = "ok"
        row.error = nil
        let organization = organizationLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matched = max(0, matchCount)
        if organization.isEmpty {
            row.details.hint = "Live FastMCP Gateway catalog. \(matched) operator\(matched == 1 ? "" : "s") matched."
        } else {
            row.details.hint = "Live FastMCP Gateway catalog for \(organization). \(matched) operator\(matched == 1 ? "" : "s") matched."
        }
        return row
    }

    /// Prefect Horizon belongs on the vendor band when Layer 2 listed it
    /// or the local catalog resolved.
    public static func shouldIncludeHorizonVendorNode(
        existingIds: Set<String>,
        catalogResolved: Bool
    ) -> Bool {
        catalogResolved && !existingIds.contains(topologyVendorId)
    }

    /// Metrics-zoom USD labels stay on Layer 2 billed costs. Horizon
    /// presence weights are hosting evidence, not dollars.
    public static func labelsEdgeCostAsUSD(
        edge: VendorEdge,
        layer2: [VendorEdge]
    ) -> Bool {
        if edge.vendorId != topologyVendorId { return true }
        return layer2.contains { $0.id == edge.id && $0.costSats > 0 }
    }

    public static func inspectorStatus(
        catalogResolved: Bool,
        catalog: HorizonCatalog?,
        matchCount: Int,
        failureMessage: String?,
        matches: [HorizonOperatorMatch] = []
    ) -> HorizonVendorInspectorStatus {
        if catalogResolved, let catalog {
            return HorizonVendorInspectorStatus(
                connected: true,
                organizationId: billingOrganizationId(catalog: catalog, matches: matches),
                organizationLabel: catalog.organizationLabel,
                matchedOperatorCount: matchCount,
                targetCount: catalog.targetCount
            )
        }
        return HorizonVendorInspectorStatus(
            connected: false,
            statusMessage: failureMessage
        )
    }

    /// Organization whose subscription and upcoming invoice the vendor
    /// inspector should load. Prefers the org that matched operators, then
    /// a single catalog org.
    public static func billingOrganizationId(
        catalog: HorizonCatalog?,
        matches: [HorizonOperatorMatch]
    ) -> String? {
        var counts: [String: Int] = [:]
        for match in matches {
            let id = match.resolved.organizationId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            counts[id, default: 0] += 1
        }
        if let winner = counts.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }) {
            return winner.key
        }
        guard let catalog else { return nil }
        if catalog.organizations.count == 1 {
            let id = catalog.organizations[0].id.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : id
        }
        return catalog.organizations.first?.id
    }
}

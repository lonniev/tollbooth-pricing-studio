import XCTest
@testable import PricingStudioCore

final class HorizonTopologyTests: XCTestCase {

    private let organization = HorizonOrganization(id: "org-1", name: "DPYC", slug: "dpyc")
    private let goodearth = HorizonProject(
        id: "p-ge",
        organizationId: "org-1",
        kind: "hosted",
        authMode: "fastmcp-cloud",
        slug: "goodearth",
        name: "Good Earth"
    )
    private let excalibur = HorizonProject(
        id: "p-ex",
        organizationId: "org-1",
        kind: "hosted",
        authMode: "fastmcp-cloud",
        slug: "excalibur",
        name: "eXcalibur"
    )

    func testMatchesOperatorsOntoHorizonTargetsFromOneCatalog() {
        let catalog = makeCatalog()
        let matches = HorizonTopology.matches(
            operators: [
                HorizonTopologyOperator(id: "npub-ex", endpointURL: "https://excalibur.fastmcp.app/mcp"),
                HorizonTopologyOperator(id: "npub-ge", endpointURL: "https://goodearth.tollbooth-dpyc.com/mcp"),
                HorizonTopologyOperator(id: "npub-local", endpointURL: "https://unrelated.example/mcp"),
                HorizonTopologyOperator(id: "npub-empty", endpointURL: nil),
            ],
            catalog: catalog
        )

        XCTAssertEqual(matches.map(\.operatorId), ["npub-ex", "npub-ge"])
        XCTAssertEqual(matches[0].resolved.target.servingSlug, "excalibur")
        XCTAssertEqual(matches[1].resolved.project.slug, "goodearth")
    }

    func testHorizonEdgesUseCanonicalVendorIdAndPresenceWeight() {
        let matches = HorizonTopology.matches(
            operators: [
                HorizonTopologyOperator(id: "npub-ex", endpointURL: "https://excalibur.fastmcp.app/mcp")
            ],
            catalog: makeCatalog()
        )
        let edges = HorizonTopology.edges(from: matches)
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges[0].operatorId, "npub-ex")
        XCTAssertEqual(edges[0].vendorId, "vendor:horizon")
        XCTAssertEqual(edges[0].vendorId, VendorSpend.topologyId(for: "horizon"))
        XCTAssertEqual(edges[0].costSats, HorizonTopology.presenceWeight)
        XCTAssertGreaterThan(edges[0].costSats, 0)
    }

    func testMergePreservesPositiveLayer2HorizonCostAndDoesNotDuplicate() {
        let layer2 = [
            VendorEdge(operatorId: "npub-ex", vendorId: "vendor:horizon", costSats: 2.40),
            VendorEdge(operatorId: "npub-ge", vendorId: "vendor:neon", costSats: 1.10),
        ]
        let existing = VendorEdgeFilter.mergedEdges(
            layer2: layer2,
            layer1: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ge",
                    host: "ep-cool-123.us-east-2.aws.neon.tech",
                    name: "Neon",
                    durationSeconds: 9
                )
            ],
            canonicalize: true
        )
        let horizon = [
            VendorEdge(operatorId: "npub-ex", vendorId: "vendor:horizon", costSats: HorizonTopology.presenceWeight),
            VendorEdge(operatorId: "npub-schwab", vendorId: "vendor:horizon", costSats: HorizonTopology.presenceWeight),
        ]

        let merged = HorizonTopology.mergeEdges(
            existing: existing,
            horizon: horizon,
            layer2: layer2
        )

        let horizonEdges = merged.filter { $0.vendorId == "vendor:horizon" }
        XCTAssertEqual(horizonEdges.count, 2)
        XCTAssertEqual(
            horizonEdges.first(where: { $0.operatorId == "npub-ex" })?.costSats ?? -1,
            2.40,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            horizonEdges.first(where: { $0.operatorId == "npub-schwab" })?.costSats ?? -1,
            HorizonTopology.presenceWeight,
            accuracy: 0.0001
        )
        XCTAssertEqual(merged.filter { $0.id == "npub-ex->vendor:horizon" }.count, 1)
        XCTAssertTrue(merged.contains(where: { $0.operatorId == "npub-ge" && $0.vendorId == "vendor:neon" }))
    }

    func testZeroLayer2HorizonCostYieldsToPresenceEdge() {
        let layer2 = [
            VendorEdge(operatorId: "npub-ex", vendorId: "vendor:horizon", costSats: 0)
        ]
        let existing = VendorEdgeFilter.mergedEdges(
            layer2: layer2,
            layer1: [],
            canonicalize: true
        )
        let merged = HorizonTopology.mergeEdges(
            existing: existing,
            horizon: HorizonTopology.edges(from: [
                HorizonOperatorMatch(
                    operatorId: "npub-ex",
                    endpointURL: "https://excalibur.fastmcp.app/mcp",
                    resolved: HorizonResolvedTarget(
                        organizationId: "org-1",
                        project: excalibur,
                        target: makeTarget(projectId: "p-ex", servingSlug: "excalibur")
                    )
                )
            ]),
            layer2: layer2
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].costSats, HorizonTopology.presenceWeight, accuracy: 0.0001)
    }

    func testSelectingOperatorShowsHorizonEdgeAndSelectingVendorShowsMatchedOperators() {
        let edges = HorizonTopology.mergeEdges(
            existing: [
                VendorEdge(operatorId: "npub-ex", vendorId: "vendor:neon", costSats: 1.3),
                VendorEdge(operatorId: "npub-ge", vendorId: "vendor:cloudflare", costSats: 0.4),
            ],
            horizon: [
                VendorEdge(operatorId: "npub-ex", vendorId: "vendor:horizon", costSats: 1),
                VendorEdge(operatorId: "npub-schwab", vendorId: "vendor:horizon", costSats: 1),
            ],
            layer2: []
        )

        let fromOperator = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .overview,
            selectedNodeId: "npub-ex",
            selectedIsVendor: false
        )
        XCTAssertEqual(Set(fromOperator.map(\.vendorId)), ["vendor:neon", "vendor:horizon"])
        XCTAssertEqual(Set(fromOperator.map(\.operatorId)), ["npub-ex"])

        let fromVendor = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .overview,
            selectedNodeId: "vendor:horizon",
            selectedIsVendor: true
        )
        XCTAssertEqual(Set(fromVendor.map(\.operatorId)), ["npub-ex", "npub-schwab"])
        XCTAssertEqual(Set(fromVendor.map(\.vendorId)), ["vendor:horizon"])
    }

    func testUnconfiguredAuthorityRowLightsUpWhenCatalogResolves() {
        let authority = VendorSpendRow(
            id: "horizon",
            configured: false,
            status: "not_configured"
        )
        XCTAssertTrue(authority.isNotConfigured)

        let overlay = HorizonTopology.overlayVendorRow(
            authority: authority,
            catalogResolved: true,
            matchCount: 3,
            organizationLabel: "DPYC"
        )
        XCTAssertEqual(overlay?.configured, true)
        XCTAssertEqual(overlay?.status, "ok")
        XCTAssertEqual(overlay?.isOK, true)
        XCTAssertEqual(overlay?.isNotConfigured, false)
        XCTAssertTrue(overlay?.details.hint?.contains("DPYC") ?? false)
        XCTAssertTrue(overlay?.details.hint?.contains("3 operators") ?? false)
        XCTAssertNil(overlay?.dailyCostUsd)
    }

    func testMissingKeyOrFailedAuthKeepsAuthorityFallback() {
        let authority = VendorSpendRow(
            id: "horizon",
            configured: false,
            status: "not_configured",
            details: VendorSpendDetails(hint: "Deliver horizon credentials.")
        )
        let overlay = HorizonTopology.overlayVendorRow(
            authority: authority,
            catalogResolved: false,
            matchCount: 0,
            organizationLabel: nil
        )
        XCTAssertEqual(overlay, authority)
        XCTAssertTrue(overlay?.isNotConfigured ?? false)
    }

    func testAuthorityErrorIsNotOverwrittenByLocalCatalog() {
        let authority = VendorSpendRow(
            id: "horizon",
            configured: true,
            status: "error",
            error: "Horizon billing read failed."
        )
        let overlay = HorizonTopology.overlayVendorRow(
            authority: authority,
            catalogResolved: true,
            matchCount: 2,
            organizationLabel: "DPYC"
        )
        XCTAssertEqual(overlay, authority)
        XCTAssertTrue(overlay?.isError ?? false)
    }

    func testConfiguredAuthorityRowKeepsBilledDailyCost() {
        let authority = VendorSpendRow(
            id: "horizon",
            configured: true,
            status: "ok",
            dailyCostUsd: 4.25
        )
        let overlay = HorizonTopology.overlayVendorRow(
            authority: authority,
            catalogResolved: true,
            matchCount: 2,
            organizationLabel: "DPYC"
        )
        XCTAssertEqual(overlay, authority)
        XCTAssertEqual(overlay?.dailyCostUsd, 4.25)
    }

    func testResolvedCatalogAddsHorizonVendorNodeWhenLayer2BandIsMissing() {
        XCTAssertTrue(
            HorizonTopology.shouldIncludeHorizonVendorNode(
                existingIds: ["vendor:neon"],
                catalogResolved: true
            )
        )
        XCTAssertFalse(
            HorizonTopology.shouldIncludeHorizonVendorNode(
                existingIds: ["vendor:horizon", "vendor:neon"],
                catalogResolved: true
            )
        )
        XCTAssertFalse(
            HorizonTopology.shouldIncludeHorizonVendorNode(
                existingIds: [],
                catalogResolved: false
            )
        )
    }

    func testPresenceEdgesDoNotLabelFabricatedUSD() {
        let presence = VendorEdge(
            operatorId: "npub-ex",
            vendorId: "vendor:horizon",
            costSats: HorizonTopology.presenceWeight
        )
        XCTAssertFalse(HorizonTopology.labelsEdgeCostAsUSD(edge: presence, layer2: []))
        XCTAssertTrue(
            HorizonTopology.labelsEdgeCostAsUSD(
                edge: presence,
                layer2: [VendorEdge(operatorId: "npub-ex", vendorId: vendorHorizon, costSats: 2.4)]
            )
        )
        XCTAssertTrue(
            HorizonTopology.labelsEdgeCostAsUSD(
                edge: VendorEdge(operatorId: "npub-ex", vendorId: "vendor:neon", costSats: 1.3),
                layer2: []
            )
        )
    }

    func testInspectorStatusCarriesBillingOrganizationFromMatches() {
        let catalog = makeCatalog()
        let matches = HorizonTopology.matches(
            operators: [
                HorizonTopologyOperator(id: "npub-ex", endpointURL: "https://excalibur.fastmcp.app/mcp")
            ],
            catalog: catalog
        )
        let status = HorizonTopology.inspectorStatus(
            catalogResolved: true,
            catalog: catalog,
            matchCount: matches.count,
            failureMessage: nil,
            matches: matches
        )
        XCTAssertTrue(status.connected)
        XCTAssertEqual(status.organizationId, "org-1")
        XCTAssertEqual(status.matchedOperatorCount, 1)
        XCTAssertEqual(
            HorizonTopology.billingOrganizationId(catalog: catalog, matches: matches),
            "org-1"
        )
    }

    func testExistingLayer1Layer2MergeBehaviorIsUnchanged() {
        let merged = VendorEdgeFilter.mergedEdges(
            layer2: [
                VendorEdge(operatorId: "npub-ex", vendorId: "vendor:neon", costSats: 1.30)
            ],
            layer1: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "api.neon.tech",
                    name: "Neon",
                    durationSeconds: 12.5
                )
            ],
            canonicalize: true
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].costSats, 1.30, accuracy: 0.0001)
    }

    private var vendorHorizon: String { VendorSpend.topologyId(for: "horizon") }

    private func makeCatalog() -> HorizonCatalog {
        HorizonCatalog(
            organizations: [organization],
            projectsByOrganizationId: ["org-1": [goodearth, excalibur]],
            targetsByProjectId: [
                "p-ge": [makeTarget(projectId: "p-ge", servingSlug: "goodearth")],
                "p-ex": [makeTarget(projectId: "p-ex", servingSlug: "excalibur")],
            ]
        )
    }

    private func makeTarget(projectId: String, servingSlug: String) -> HorizonTarget {
        HorizonTarget(
            id: "t-\(servingSlug)",
            projectId: projectId,
            slug: "production",
            environment: "production",
            servingSlug: servingSlug,
            servingUrl: "https://\(servingSlug).fastmcp.app"
        )
    }
}

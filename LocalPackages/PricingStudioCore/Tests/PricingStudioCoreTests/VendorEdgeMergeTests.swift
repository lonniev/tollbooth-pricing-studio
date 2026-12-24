import XCTest
@testable import PricingStudioCore

final class VendorEdgeMergeTests: XCTestCase {

    func testCanonicalHostnameMapsNeonPoolerOntoVendorNeon() {
        XCTAssertEqual(
            VendorEdgeFilter.canonicalVendorId(
                host: "ep-cool-123.us-east-2.aws.neon.tech",
                name: "ep-cool-123.us-east-2.aws.neon.tech"
            ),
            "neon"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "ep-cool-123.us-east-2.aws.neon.tech",
                name: "Neon",
                canonicalize: true
            ),
            "vendor:neon"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "api.openrouter.ai",
                name: "OpenRouter",
                canonicalize: true
            ),
            "vendor:openrouter"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "api.anthropic.com",
                name: "Anthropic",
                canonicalize: true
            ),
            "vendor:anthropic"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "api.cloudflare.com",
                name: "Cloudflare",
                canonicalize: true
            ),
            "vendor:cloudflare"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "api.modal.com",
                name: "Modal",
                canonicalize: true
            ),
            "vendor:modal"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "btcpay.example",
                name: "BTCPay",
                canonicalize: true
            ),
            "vendor:btcpay"
        )
        XCTAssertEqual(
            VendorEdgeFilter.resolvedVendorId(
                host: "fastmcp.horizon.prefect.io",
                name: "Horizon",
                canonicalize: true
            ),
            "vendor:horizon"
        )
    }

    func testLayer1EdgesSurviveWhenLayer2ByOperatorIsEmpty() {
        let snapshot = VendorSpendSnapshot(
            vendors: [
                "neon": VendorSpendRow(
                    id: "neon",
                    configured: true,
                    status: "ok",
                    dailyCostUsd: 3.40,
                    byOperator: [:]
                )
            ]
        )
        let layer2 = VendorSpend.vendorEdges(
            snapshot: snapshot,
            operatorIdsBySlug: ["excalibur": "npub-ex"]
        )
        XCTAssertTrue(layer2.isEmpty)

        let merged = VendorEdgeFilter.mergedEdges(
            layer2: layer2,
            layer1: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "ep-cool-123.us-east-2.aws.neon.tech",
                    name: "Neon",
                    durationSeconds: 12.5
                )
            ],
            canonicalize: true
        )

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].operatorId, "npub-ex")
        XCTAssertEqual(merged[0].vendorId, "vendor:neon")
        XCTAssertEqual(merged[0].costSats, 12.5, accuracy: 0.0001)
    }

    func testUnknownLayer1HostsKeepHostVendorIds() {
        let merged = VendorEdgeFilter.mergedEdges(
            layer2: [
                VendorEdge(operatorId: "npub-good", vendorId: "vendor:neon", costSats: 2.10)
            ],
            layer1: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "api.x.com",
                    name: "X",
                    costSats: 400
                )
            ],
            canonicalize: true
        )

        XCTAssertTrue(merged.contains(where: {
            $0.operatorId == "npub-ex" && $0.vendorId == "vendor:api.x.com" && $0.costSats == 400
        }))
        XCTAssertTrue(merged.contains(where: {
            $0.operatorId == "npub-good" && $0.vendorId == "vendor:neon"
        }))

        let extras = VendorEdgeFilter.extraVendorNodes(
            observations: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "api.x.com",
                    name: "X"
                ),
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "api.neon.tech",
                    name: "Neon"
                )
            ],
            existingIds: Set(VendorSpend.knownVendorIds.map(VendorSpend.topologyId(for:))),
            canonicalize: true
        )
        XCTAssertEqual(extras.map(\.id), ["vendor:api.x.com"])
        XCTAssertEqual(extras.map(\.displayName), ["X"])
    }

    func testDuplicateOperatorVendorPrefersPositiveLayer2Cost() {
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
        XCTAssertEqual(merged[0].vendorId, "vendor:neon")
        XCTAssertEqual(merged[0].costSats, 1.30, accuracy: 0.0001)
    }

    func testZeroLayer2CostKeepsLayer1Weight() {
        let merged = VendorEdgeFilter.mergedEdges(
            layer2: [
                VendorEdge(operatorId: "npub-ex", vendorId: "vendor:neon", costSats: 0)
            ],
            layer1: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "api.neon.tech",
                    name: "Neon",
                    costSats: 18
                )
            ],
            canonicalize: true
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].costSats, 18, accuracy: 0.0001)
    }

    func testWithoutCanonicalizeLayer1KeepsHostIds() {
        let edges = VendorEdgeFilter.layer1Edges(
            observations: [
                VendorEdgeFilter.Layer1VendorObservation(
                    operatorId: "npub-ex",
                    host: "api.neon.tech",
                    name: "Neon",
                    durationSeconds: 4
                )
            ],
            canonicalize: false
        )
        XCTAssertEqual(edges.map(\.vendorId), ["vendor:api.neon.tech"])
    }
}

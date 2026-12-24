import XCTest
@testable import PricingStudioCore

final class TopologyLensWeightingTests: XCTestCase {

    func testOverviewKeepsBaseRadiusAndSoftFill() {
        let appearance = TopologyLensWeighting.appearance(
            lens: .overview,
            vitals: FleetObservabilityFixtures.sensedVitals()
        )
        XCTAssertEqual(appearance.radiusScale, 1, accuracy: 0.0001)
        XCTAssertEqual(appearance.fillOpacity, 0.22, accuracy: 0.0001)
        XCTAssertEqual(appearance.edgeOpacity, 0.30, accuracy: 0.0001)
    }

    func testAlivenessLensEnlargesLiveNodesAndShrinksUnknown() {
        let live = TopologyLensWeighting.appearance(
            lens: .aliveness,
            vitals: FleetObservabilityFixtures.sensedVitals()
        )
        let unsensed = TopologyLensWeighting.appearance(
            lens: .aliveness,
            vitals: FleetObservabilityFixtures.unsensedVitals()
        )
        XCTAssertGreaterThan(live.radiusScale, unsensed.radiusScale)
        XCTAssertGreaterThan(live.fillOpacity, unsensed.fillOpacity)
        XCTAssertGreaterThan(live.heatmap, unsensed.heatmap)
    }

    func testResourcesLensScalesWithPressure() {
        let hot = NodeVitals(
            nodeId: "hot",
            selfSensing: true,
            reachable: true,
            aliveness: .live,
            llmTokens: 200_000,
            neonQueries: 5_000,
            processRSSMB: 512,
            processCPUPct: 90
        )
        let cold = NodeVitals(
            nodeId: "cold",
            selfSensing: true,
            reachable: true,
            aliveness: .live,
            processCPUPct: 2
        )
        let hotLook = TopologyLensWeighting.appearance(lens: .resources, vitals: hot)
        let coldLook = TopologyLensWeighting.appearance(lens: .resources, vitals: cold)
        XCTAssertGreaterThan(hotLook.radiusScale, coldLook.radiusScale)
        XCTAssertGreaterThan(hotLook.heatmap, coldLook.heatmap)
        XCTAssertLessThan(hotLook.edgeOpacity, TopologyLensWeighting.treeEdgeOpacity(lens: .overview))
    }

    func testMoneyLensSizesByBurnRelativeToFleetMax() {
        let rich = FleetObservabilityFixtures.sensedVitals()
        let poor = FleetObservabilityFixtures.bleedVitals()
        let richLook = TopologyLensWeighting.appearance(lens: .money, vitals: rich, fleetMaxBurn: 1100)
        let poorLook = TopologyLensWeighting.appearance(lens: .money, vitals: poor, fleetMaxBurn: 1100)
        XCTAssertGreaterThan(richLook.radiusScale, poorLook.radiusScale)
        XCTAssertGreaterThan(richLook.heatmap, poorLook.heatmap)
    }

    func testSemanticZoomBands() {
        XCTAssertEqual(SemanticZoomBand.band(scale: 0.5), .heatmap)
        XCTAssertEqual(SemanticZoomBand.band(scale: 1.0), .names)
        XCTAssertEqual(SemanticZoomBand.band(scale: 1.5), .metrics)
    }
}

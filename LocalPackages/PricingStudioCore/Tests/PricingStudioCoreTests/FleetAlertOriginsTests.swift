import XCTest
@testable import PricingStudioCore

final class FleetAlertOriginsTests: XCTestCase {

    func testHealthyAndUnsensedNodesProduceNoOrigins() {
        let origins = FleetTelemetry.alertOrigins([
            FleetObservabilityFixtures.sensedVitals(nodeId: "live"),
            FleetObservabilityFixtures.unsensedVitals(nodeId: "unsensed"),
        ])
        XCTAssertTrue(origins.isEmpty)
        XCTAssertEqual(FleetTelemetry.aggregate([
            FleetObservabilityFixtures.sensedVitals(nodeId: "live"),
            FleetObservabilityFixtures.unsensedVitals(nodeId: "unsensed"),
        ]).alertCount, 0)
    }

    func testDownNodeReportsDownOnly() {
        let down = NodeVitals.unreachable(nodeId: "down-1")
        let origins = FleetTelemetry.alertOrigins([down])
        XCTAssertEqual(origins.count, 1)
        XCTAssertEqual(origins[0].nodeId, "down-1")
        XCTAssertEqual(origins[0].reasons, [.down])
        XCTAssertEqual(FleetTelemetry.aggregate([down]).alertCount, 1)
    }

    func testBleedShortfallNodeListsBothReasons() {
        let bleed = FleetObservabilityFixtures.bleedVitals(nodeId: "bleed-1")
        XCTAssertTrue(bleed.hasShortfall)
        XCTAssertEqual(bleed.pulse, .bleed)
        let origins = FleetTelemetry.alertOrigins([bleed])
        XCTAssertEqual(origins.count, 1)
        XCTAssertEqual(origins[0].reasons, [.bleed, .shortfall])
        XCTAssertEqual(FleetTelemetry.aggregate([bleed]).alertCount, 2)
    }

    func testReasonCountMatchesAggregateAlertCount() {
        let sensed = FleetObservabilityFixtures.sensedVitals(nodeId: "a")
        let bleed = FleetObservabilityFixtures.bleedVitals(nodeId: "b")
        let unsensed = FleetObservabilityFixtures.unsensedVitals(nodeId: "c")
        let down = NodeVitals.unreachable(nodeId: "d")
        var downBleed = FleetObservabilityFixtures.bleedVitals(nodeId: "e")
        downBleed.aliveness = .down
        downBleed.reachable = false

        let vitals = [sensed, bleed, unsensed, down, downBleed]
        let origins = FleetTelemetry.alertOrigins(vitals)
        let snap = FleetTelemetry.aggregate(vitals)

        XCTAssertEqual(Set(origins.map(\.nodeId)), ["b", "d", "e"])
        XCTAssertEqual(origins.reduce(0) { $0 + $1.reasons.count }, snap.alertCount)
        XCTAssertEqual(snap.alertCount, 1 + 2 + 3)
        XCTAssertEqual(origins.first(where: { $0.nodeId == "e" })?.reasons, [.down, .bleed, .shortfall])
    }

    func testLabelsPreferDisplayNameThenSlugThenNodeId() {
        var withSlug = NodeVitals.unreachable(nodeId: "npub-slug")
        withSlug.slug = "excalibur"
        let unlabeled = NodeVitals.unreachable(nodeId: "npub-bare")
        let named = NodeVitals.unreachable(nodeId: "npub-named")

        let origins = FleetTelemetry.alertOrigins(
            [withSlug, unlabeled, named],
            labelsByNodeId: ["npub-named": "Good Earth"]
        )
        XCTAssertEqual(origins.map(\.label), ["excalibur", "Good Earth", "npub-bare"])
        XCTAssertEqual(origins.map(\.nodeId), ["npub-slug", "npub-named", "npub-bare"])
    }

    func testEmptyLabelsFallBackToSlug() {
        var node = NodeVitals.unreachable(nodeId: "npub-x")
        node.slug = "schwab"
        let origins = FleetTelemetry.alertOrigins(
            [node],
            labelsByNodeId: ["npub-x": "  "]
        )
        XCTAssertEqual(origins[0].label, "schwab")
    }
}

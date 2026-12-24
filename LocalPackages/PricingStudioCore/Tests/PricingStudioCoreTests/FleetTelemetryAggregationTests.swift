import XCTest
@testable import PricingStudioCore

final class FleetTelemetryAggregationTests: XCTestCase {

    func testAggregatesBurnIdleProjectionRevenueMarginAlertsAndCoverage() {
        let sensed = FleetObservabilityFixtures.sensedVitals(nodeId: "a")
        let bleed = FleetObservabilityFixtures.bleedVitals(nodeId: "b")
        let unsensed = FleetObservabilityFixtures.unsensedVitals(nodeId: "c")
        let down = NodeVitals.unreachable(nodeId: "d")

        let snap = FleetTelemetry.aggregate([sensed, bleed, unsensed, down])

        XCTAssertEqual(snap.burnSatsPerDay, 0 + 720, accuracy: 0.01)
        XCTAssertEqual(snap.idleFloorSatsPerDay, 0 + 90, accuracy: 0.01)
        XCTAssertEqual(snap.projected30DaySats, 720 * 30, accuracy: 0.01)
        XCTAssertEqual(snap.patronRevenueSatsPerDay, 2460 + 180, accuracy: 0.01)
        XCTAssertEqual(snap.netMarginSatsPerDay, (2460 + 180) - 720, accuracy: 0.01)
        XCTAssertEqual(snap.selfSensingCount, 2)
        XCTAssertEqual(snap.selfSensingCapacity, 21)
        XCTAssertEqual(snap.coverageLabel, "2 / 21")
        // down + bleed pulse + shortfall
        XCTAssertEqual(snap.alertCount, 3)
    }

    func testUnsensedNodesDoNotInflateBurnOrCoverage() {
        let snap = FleetTelemetry.aggregate([
            FleetObservabilityFixtures.unsensedVitals(nodeId: "x"),
            FleetObservabilityFixtures.unsensedVitals(nodeId: "y")
        ])
        XCTAssertEqual(snap.burnSatsPerDay, 0)
        XCTAssertEqual(snap.selfSensingCount, 0)
        XCTAssertEqual(snap.coverageLabel, "0 / 21")
        XCTAssertEqual(snap.alertCount, 0)
    }

    func testFormatSatsUsesThousandsSuffix() {
        XCTAssertEqual(FleetTelemetry.formatSats(2460), "2460")
        XCTAssertEqual(FleetTelemetry.formatSats(54_000), "54.0k")
    }

    func testSampleVitalsByNpubRoundRobinsSensedBleedAndUnsensed() {
        let map = FleetObservabilityFixtures.sampleVitalsByNpub(nodeIds: ["a", "b", "c", "d"])
        XCTAssertEqual(map["a"]?.selfSensing, true)
        XCTAssertEqual(map["a"]?.burnSatsPerDay ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(map["b"]?.burnSatsPerDay ?? -1, 720, accuracy: 0.01)
        XCTAssertEqual(map["c"]?.selfSensing, false)
        XCTAssertEqual(map["d"]?.selfSensing, true)
        XCTAssertEqual(Set(map.keys), ["a", "b", "c", "d"])
    }

    func testSampleVitalsByNpubEmptyCanvasFallsBackToSensedFixture() {
        let map = FleetObservabilityFixtures.sampleVitalsByNpub(nodeIds: [])
        XCTAssertEqual(map.count, 1)
        XCTAssertEqual(map.values.first?.selfSensing, true)
    }
}

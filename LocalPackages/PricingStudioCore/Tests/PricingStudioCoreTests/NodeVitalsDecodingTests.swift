import XCTest
@testable import PricingStudioCore

final class NodeVitalsDecodingTests: XCTestCase {

    func testDecodesTelemetrySnapshotFromServiceStatus() {
        let vitals = FleetObservabilityFixtures.sensedVitals()

        XCTAssertTrue(vitals.selfSensing)
        XCTAssertEqual(vitals.telemetryVersion, 1)
        XCTAssertEqual(vitals.aliveness, .live)
        XCTAssertEqual(vitals.toolCalls, 1840)
        XCTAssertEqual(vitals.toolSats, 2460)
        XCTAssertEqual(vitals.demand, 0.72, accuracy: 0.0001)
        XCTAssertEqual(vitals.llmTokens, 128_400)
        XCTAssertEqual(vitals.neonQueries, 2200)
        XCTAssertEqual(vitals.processRSSMB ?? 0, 146, accuracy: 0.01)
        XCTAssertEqual(vitals.processCPUPct ?? 0, 7.4, accuracy: 0.01)
        XCTAssertEqual(vitals.burnSatsPerDay, 1100, accuracy: 0.01)
        XCTAssertEqual(vitals.idleFloorSatsPerDay, 140, accuracy: 0.01)
        XCTAssertEqual(vitals.patronRevenueSatsPerDay, 2460, accuracy: 0.01)
        XCTAssertEqual(vitals.vendors.count, 3)
        XCTAssertEqual(vitals.vendors[0].host, "api.openai.com")
        XCTAssertEqual(vitals.vendors[0].costSats, 820, accuracy: 0.01)
        XCTAssertEqual(vitals.pulse, .surge)
        XCTAssertFalse(vitals.hasShortfall)
        XCTAssertEqual(vitals.costCoveredShare, 1, accuracy: 0.0001)
        XCTAssertEqual(vitals.wheelVersion, "0.141.0")
    }

    func testMissingTelemetryFallsBackToUnsensed() {
        let vitals = FleetObservabilityFixtures.unsensedVitals()

        XCTAssertFalse(vitals.selfSensing)
        XCTAssertNil(vitals.telemetryVersion)
        XCTAssertTrue(vitals.reachable)
        XCTAssertEqual(vitals.aliveness, .unknown)
        XCTAssertEqual(vitals.toolCalls, 0)
        XCTAssertTrue(vitals.vendors.isEmpty)
        XCTAssertNil(vitals.pulse)
        XCTAssertEqual(vitals.wheelVersion, "0.140.0")
        XCTAssertEqual(vitals.slug, "schwab")
    }

    func testUnreachableNodeIsDownAndUnsensed() {
        let vitals = NodeVitals.unreachable(nodeId: "npub1down")
        XCTAssertFalse(vitals.selfSensing)
        XCTAssertFalse(vitals.reachable)
        XCTAssertEqual(vitals.aliveness, .down)
    }

    func testBleedPulseWhenPatronSatsTrailBurn() {
        let vitals = FleetObservabilityFixtures.bleedVitals()
        XCTAssertTrue(vitals.selfSensing)
        XCTAssertTrue(vitals.hasShortfall)
        XCTAssertEqual(vitals.pulse, .bleed)
        XCTAssertLessThan(vitals.costCoveredShare, 1)
        XCTAssertEqual(vitals.netMarginSatsPerDay, 180 - 720, accuracy: 0.01)
    }

    func testInvalidJSONIsUnsensedRatherThanThrowing() {
        let vitals = NodeVitalsDecoder.decode(data: Data("not-json".utf8), nodeId: "npub1x")
        XCTAssertFalse(vitals.selfSensing)
        XCTAssertEqual(vitals.nodeId, "npub1x")
    }

    func testTopLevelTelemetryVersionWithoutNestedBlockIsUnsensed() {
        let json = """
        { "slug": "sample", "telemetry_version": 1, "version": "1.0.0" }
        """
        let vitals = NodeVitalsDecoder.decode(data: Data(json.utf8), nodeId: "npub1y")
        XCTAssertFalse(vitals.selfSensing)
    }
}

import XCTest
@testable import PricingStudioCore

final class NodeVitalsDecodingTests: XCTestCase {

    func testDecodesExactPhase1ATelemetryContract() {
        let vitals = NodeVitalsDecoder.decode(
            data: Data(FleetObservabilityFixtures.phase1ATelemetryJSON.utf8),
            nodeId: "npub1phase1a",
            fetchedAt: Date(timeIntervalSince1970: 1_798_117_512)
        )

        XCTAssertTrue(vitals.selfSensing)
        XCTAssertEqual(vitals.telemetryVersion, 1)
        XCTAssertEqual(vitals.aliveness, .live)
        XCTAssertFalse(vitals.otlpEnabled)
        XCTAssertEqual(vitals.toolCalls, 12)
        XCTAssertEqual(vitals.toolDenied, 1)
        XCTAssertEqual(vitals.toolSats, 420)
        XCTAssertEqual(vitals.demandMinute, 3)
        XCTAssertEqual(vitals.demandHour, 42)
        XCTAssertEqual(vitals.demand, 1.0, accuracy: 0.0001)
        XCTAssertEqual(vitals.llmInputTokens, 12_000)
        XCTAssertEqual(vitals.llmOutputTokens, 1_800)
        XCTAssertEqual(vitals.llmTokens, 13_800)
        XCTAssertEqual(vitals.neonQueries, 18)
        XCTAssertEqual(vitals.jobRuns, 2)
        XCTAssertEqual(vitals.processRSSBytes, 67_108_864)
        XCTAssertEqual(vitals.processRSSMB ?? 0, 64, accuracy: 0.01)
        XCTAssertEqual(vitals.processCPUSeconds ?? 0, 0.42, accuracy: 0.0001)
        XCTAssertEqual(vitals.processUptimeSeconds ?? 0, 312.5, accuracy: 0.0001)
        XCTAssertEqual(vitals.processCPUPct ?? 0, (0.42 / 312.5) * 100, accuracy: 0.001)
        XCTAssertEqual(vitals.vendors.count, 1)
        XCTAssertEqual(vitals.vendors[0].host, "api.anthropic.com")
        XCTAssertEqual(vitals.vendors[0].calls, 3)
        XCTAssertEqual(vitals.vendors[0].durationSeconds, 4.5, accuracy: 0.0001)
        XCTAssertEqual(vitals.patronRevenueSatsPerDay, 420, accuracy: 0.01)
        XCTAssertEqual(vitals.pulse, .surge)
    }

    func testDecodesTelemetrySnapshotFromServiceStatus() {
        let vitals = FleetObservabilityFixtures.sensedVitals()

        XCTAssertTrue(vitals.selfSensing)
        XCTAssertEqual(vitals.telemetryVersion, 1)
        XCTAssertEqual(vitals.aliveness, .live)
        XCTAssertEqual(vitals.toolCalls, 1840)
        XCTAssertEqual(vitals.toolSats, 2460)
        XCTAssertEqual(vitals.llmTokens, 128_400)
        XCTAssertEqual(vitals.neonQueries, 2200)
        XCTAssertEqual(vitals.processRSSMB ?? 0, 146, accuracy: 0.01)
        XCTAssertEqual(vitals.vendors.count, 3)
        XCTAssertEqual(Set(vitals.vendors.map(\.host)), ["api.neon.tech", "api.open-meteo.com", "api.openai.com"])
        XCTAssertEqual(vitals.patronRevenueSatsPerDay, 2460, accuracy: 0.01)
        XCTAssertEqual(vitals.wheelVersion, "0.141.0")
        XCTAssertEqual(vitals.pulse, .surge)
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

    func testNullTelemetryIsUnsensed() {
        let vitals = NodeVitalsDecoder.decode(
            data: Data(FleetObservabilityFixtures.telemetryNullJSON.utf8),
            nodeId: "npub1null"
        )
        XCTAssertFalse(vitals.selfSensing)
        XCTAssertEqual(vitals.aliveness, .unknown)
        XCTAssertEqual(vitals.wheelVersion, "0.141.0")
    }

    func testDisabledTelemetryIsUnsensedDashedRing() {
        let vitals = NodeVitalsDecoder.decode(
            data: Data(FleetObservabilityFixtures.telemetryDisabledJSON.utf8),
            nodeId: "npub1off"
        )
        XCTAssertFalse(vitals.selfSensing)
        XCTAssertTrue(vitals.reachable)
        XCTAssertEqual(vitals.aliveness, .unknown)
        XCTAssertEqual(vitals.toolCalls, 0)
        XCTAssertNil(vitals.pulse)
        XCTAssertEqual(vitals.slug, "sample")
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

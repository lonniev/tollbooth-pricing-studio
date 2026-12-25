import XCTest
@testable import PricingStudioCore

final class VendorSpendBreakdownTests: XCTestCase {

    private let children: [OperatorSpendChild] = [
        OperatorSpendChild(id: "npub-ex", slug: "excalibur", displayName: "eXcalibur"),
        OperatorSpendChild(id: "npub-ge", slug: "goodearth", displayName: "Good Earth"),
        OperatorSpendChild(id: "npub-schwab", slug: "schwab", displayName: "Schwab"),
        OperatorSpendChild(id: "npub-alpha", slug: "alpha", displayName: "Alpha"),
    ]

    func testOperatorSpendBreakdownSortsBySpendThenName() {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        let rows = VendorSpend.operatorSpendBreakdown(operators: children, snapshot: snap)

        XCTAssertEqual(rows.map(\.id), ["npub-ge", "npub-ex", "npub-alpha", "npub-schwab"])
        XCTAssertEqual(rows[0].dailyUsd, 2.35, accuracy: 0.0001)
        XCTAssertEqual(rows[1].dailyUsd, 1.30, accuracy: 0.0001)
        XCTAssertEqual(rows[2].dailyUsd, 0, accuracy: 0.0001)
        XCTAssertEqual(rows[3].dailyUsd, 0, accuracy: 0.0001)
        XCTAssertEqual(rows[2].displayName, "Alpha")
        XCTAssertEqual(rows[3].displayName, "Schwab")
    }

    func testOperatorSpendBreakdownIncludesPerVendorRows() {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        let rows = VendorSpend.operatorSpendBreakdown(operators: children, snapshot: snap)
        let goodEarth = rows.first { $0.id == "npub-ge" }
        XCTAssertEqual(goodEarth?.vendors.map(\.vendorId), ["neon", "cloudflare"])
        XCTAssertEqual(goodEarth?.vendors[0].dailyUsd ?? -1, 2.10, accuracy: 0.0001)
        XCTAssertEqual(goodEarth?.vendors[1].dailyUsd ?? -1, 0.25, accuracy: 0.0001)

        let excalibur = rows.first { $0.id == "npub-ex" }
        XCTAssertEqual(excalibur?.vendors.count, 1)
        XCTAssertEqual(excalibur?.vendors[0].vendorId, "neon")
        XCTAssertEqual(excalibur?.vendors[0].dailyUsd ?? -1, 1.30, accuracy: 0.0001)
    }

    func testTiedSpendFallsBackToAlphabeticalName() {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        let tied = [
            OperatorSpendChild(id: "z", slug: "zeta", displayName: "Zeta"),
            OperatorSpendChild(id: "a", slug: "alpha", displayName: "Alpha"),
        ]
        let rows = VendorSpend.operatorSpendBreakdown(operators: tied, snapshot: snap)
        XCTAssertEqual(rows.map(\.dailyUsd), [0, 0])
        XCTAssertEqual(rows.map(\.displayName), ["Alpha", "Zeta"])
    }

    func testOperatorAuthorityConsumptionLinksAuthorityAndSelfSensedUsage() {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        let vitals = FleetObservabilityFixtures.sensedVitals(nodeId: "npub-ge")
        let consumption = VendorSpend.operatorAuthorityConsumption(
            authorityName: "North Authority",
            slug: "goodearth",
            displayName: "Good Earth",
            snapshot: snap,
            vitals: vitals
        )

        XCTAssertEqual(consumption.authorityName, "North Authority")
        XCTAssertEqual(consumption.dailyUsd, 2.35, accuracy: 0.0001)
        XCTAssertEqual(consumption.vendors.map(\.vendorId), ["neon", "cloudflare"])
        XCTAssertEqual(consumption.selfSensedCalls, vitals.vendors.reduce(0) { $0 + $1.calls })
        XCTAssertEqual(consumption.neonQueries, vitals.neonQueries)
        XCTAssertEqual(consumption.llmTokens, vitals.llmTokens)
        XCTAssertEqual(consumption.selfSensedVendors.count, vitals.vendors.count)
        XCTAssertGreaterThan(consumption.selfSensedCalls, 0)
        XCTAssertGreaterThan(consumption.neonQueries, 0)
        XCTAssertGreaterThan(consumption.llmTokens, 0)
    }

    func testOperatorAuthorityConsumptionWithoutSnapshotIsZeroUsd() {
        let vitals = FleetObservabilityFixtures.bleedVitals(nodeId: "npub-ex")
        let consumption = VendorSpend.operatorAuthorityConsumption(
            authorityName: nil,
            slug: "excalibur",
            displayName: "eXcalibur",
            snapshot: nil,
            vitals: vitals
        )
        XCTAssertNil(consumption.authorityName)
        XCTAssertEqual(consumption.dailyUsd, 0, accuracy: 0.0001)
        XCTAssertTrue(consumption.vendors.isEmpty)
        XCTAssertEqual(consumption.neonQueries, vitals.neonQueries)
        XCTAssertEqual(consumption.llmTokens, vitals.llmTokens)
    }

    func testFleetTotalsUseSummaryAndDoNotAddOperatorSlices() {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        let breakdown = VendorSpend.operatorSpendBreakdown(operators: children, snapshot: snap)
        let attributed = VendorSpend.attributedOperatorSpendTotal(breakdown)
        XCTAssertEqual(attributed, 3.65, accuracy: 0.0001)
        XCTAssertLessThan(attributed, snap.summary.dailyBurnUsd)

        let layer1 = FleetTelemetry.aggregate([
            FleetObservabilityFixtures.sensedVitals(nodeId: "npub-ge"),
            FleetObservabilityFixtures.bleedVitals(nodeId: "npub-ex"),
        ])
        let display = VendorSpend.barDisplay(layer1: layer1, layer2: snap)

        XCTAssertEqual(VendorSpend.fleetLayer2BurnUsd(snap), snap.summary.dailyBurnUsd, accuracy: 0.0001)
        XCTAssertEqual(display.burnValue, snap.summary.dailyBurnUsd, accuracy: 0.0001)
        XCTAssertEqual(display.burnText, VendorSpend.formatUSD(snap.summary.dailyBurnUsd))
        XCTAssertGreaterThan(
            abs(display.burnValue - (snap.summary.dailyBurnUsd + attributed)),
            0.0001
        )
        XCTAssertEqual(display.idleShare ?? -1, snap.summary.idleShareOfBurn, accuracy: 0.0001)
        XCTAssertEqual(display.marginValue, snap.summary.netMarginUsd ?? -1, accuracy: 0.0001)
    }

    func testUnconfiguredSnapshotYieldsZeroOperatorSpend() {
        let snap = VendorSpendDecoder.decode(
            data: Data(FleetObservabilityFixtures.notConfiguredVendorSpendJSON.utf8)
        ) ?? VendorSpendSnapshot()
        let rows = VendorSpend.operatorSpendBreakdown(operators: children, snapshot: snap)
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0.dailyUsd == 0 && $0.vendors.isEmpty })
        XCTAssertEqual(VendorSpend.fleetLayer2BurnUsd(snap), 0, accuracy: 0.0001)
    }
}

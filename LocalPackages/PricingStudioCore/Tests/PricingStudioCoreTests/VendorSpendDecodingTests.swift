import XCTest
@testable import PricingStudioCore

final class VendorSpendDecodingTests: XCTestCase {

    func testDecodesFullPayloadSummaryAndVendors() throws {
        let snap = try XCTUnwrap(
            VendorSpendDecoder.decode(data: Data(FleetObservabilityFixtures.sampleVendorSpendJSON.utf8))
        )

        XCTAssertTrue(snap.success)
        XCTAssertEqual(snap.vendorSpendVersion, 1)
        XCTAssertEqual(snap.fetchedAt, "2026-12-24T18:00:00Z")
        XCTAssertFalse(snap.cached)
        XCTAssertEqual(snap.summary.dailyBurnUsd, 12.34, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.idleFloorUsd, 4.56, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.demandCostUsd, 7.78, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.projected30dUsd, 370.20, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.patronRevenueSats24h, 15000)
        XCTAssertEqual(try XCTUnwrap(snap.summary.patronRevenueUsd24h), 14.25, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.configuredVendors, 4)
        XCTAssertEqual(snap.summary.totalVendors, 7)

        XCTAssertEqual(Set(snap.vendors.keys), Set(VendorSpend.knownVendorIds))
        let horizon = try XCTUnwrap(snap.vendor(id: "horizon"))
        XCTAssertEqual(horizon.name, "Prefect Horizon")
        XCTAssertTrue(horizon.isOK)
        XCTAssertTrue(horizon.estimated)
        XCTAssertEqual(try XCTUnwrap(horizon.dailyCostUsd), 1.00, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(horizon.idleFloorUsd), 1.00, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(horizon.demandCostUsd), 0.0, accuracy: 0.0001)

        let neon = try XCTUnwrap(snap.vendor(id: "neon"))
        XCTAssertEqual(neon.byOperator["good-earth"] ?? -1, 2.10, accuracy: 0.0001)
        XCTAssertEqual(neon.byOperator["excalibur"] ?? -1, 1.30, accuracy: 0.0001)

        let btcpay = try XCTUnwrap(snap.vendor(id: "btcpay"))
        XCTAssertEqual(btcpay.details.settledSats24h, 15000)
        XCTAssertEqual(try XCTUnwrap(btcpay.details.patronRevenueUsd24h), 14.25, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(btcpay.dailyCostUsd), 0.0, accuracy: 0.0001)
    }

    func testDecodesNotConfiguredVendorsWithHints() throws {
        let snap = try XCTUnwrap(
            VendorSpendDecoder.decode(data: Data(FleetObservabilityFixtures.notConfiguredVendorSpendJSON.utf8))
        )
        XCTAssertTrue(snap.cached)
        XCTAssertEqual(snap.summary.configuredVendors, 0)
        XCTAssertNil(snap.summary.patronRevenueUsd24h)
        XCTAssertEqual(snap.orderedVendors.count, 7)

        for id in VendorSpend.knownVendorIds {
            let row = try XCTUnwrap(snap.vendor(id: id))
            XCTAssertTrue(row.isNotConfigured, id)
            XCTAssertFalse(row.configured, id)
            XCTAssertNil(row.dailyCostUsd, id)
        }
        XCTAssertEqual(snap.vendor(id: "horizon")?.details.hint, "Set HORIZON_MONTHLY_PLAN_USD.")
        XCTAssertEqual(snap.vendor(id: "btcpay")?.details.hint, "Deliver BTCPay credentials.")
        XCTAssertEqual(snap.vendor(id: "cloudflare")?.name, "Cloudflare")
    }

    func testSingleVendorErrorStaysIsolated() throws {
        let snap = try XCTUnwrap(
            VendorSpendDecoder.decode(data: Data(FleetObservabilityFixtures.sampleVendorSpendJSON.utf8))
        )
        let openrouter = try XCTUnwrap(snap.vendor(id: "openrouter"))
        XCTAssertTrue(openrouter.isError)
        XCTAssertEqual(openrouter.error, "OpenRouter credits read failed: 503")
        XCTAssertNil(openrouter.dailyCostUsd)

        XCTAssertTrue(try XCTUnwrap(snap.vendor(id: "horizon")).isOK)
        XCTAssertTrue(try XCTUnwrap(snap.vendor(id: "neon")).isOK)
        XCTAssertTrue(try XCTUnwrap(snap.vendor(id: "cloudflare")).isOK)
        XCTAssertTrue(try XCTUnwrap(snap.vendor(id: "btcpay")).isOK)
        XCTAssertTrue(try XCTUnwrap(snap.vendor(id: "anthropic")).isNotConfigured)
        XCTAssertEqual(snap.summary.dailyBurnUsd, 12.34, accuracy: 0.0001)
    }

    func testByOperatorSlugMatchingUsesNormalizedNames() throws {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()

        XCTAssertEqual(VendorSpend.normalizeOperatorSlug("Good Earth"), "good-earth")
        XCTAssertEqual(VendorSpend.normalizeOperatorSlug("eXcalibur"), "excalibur")
        XCTAssertEqual(VendorSpend.normalizeOperatorSlug("  Good__Earth!! "), "good-earth")

        let goodEarth = snap.attributedDailyUsd(slug: "goodearth", displayName: "Good Earth")
        // neon good-earth 2.10 + cloudflare goodearth-web 0.25 (prefix match)
        XCTAssertEqual(goodEarth, 2.35, accuracy: 0.0001)

        let bySlug = snap.attributedDailyUsd(slug: "good-earth", displayName: "Good Earth")
        XCTAssertEqual(bySlug, 2.10, accuracy: 0.0001)

        let excalibur = snap.attributionRows(slug: "excalibur", displayName: "eXcalibur")
        XCTAssertEqual(excalibur.count, 1)
        XCTAssertEqual(excalibur[0].vendorId, "neon")
        XCTAssertEqual(excalibur[0].dailyUsd, 1.30, accuracy: 0.0001)

        let unmatched = snap.attributedDailyUsd(slug: "schwab", displayName: "Schwab")
        XCTAssertEqual(unmatched, 0, accuracy: 0.0001)
    }

    func testSummaryMarginAndIdleShare() throws {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        XCTAssertEqual(snap.summary.idleShareOfBurn, 4.56 / 12.34, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(snap.summary.netMarginUsd), 14.25 - 12.34, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.marginHealth, .positive)

        let unconfigured = try XCTUnwrap(
            VendorSpendDecoder.decode(data: Data(FleetObservabilityFixtures.notConfiguredVendorSpendJSON.utf8))
        )
        XCTAssertEqual(unconfigured.summary.idleShareOfBurn, 0, accuracy: 0.0001)
        XCTAssertNil(unconfigured.summary.netMarginUsd)
        XCTAssertEqual(unconfigured.summary.marginHealth, .flat)

        let losingJSON = """
        {
          "summary": {
            "daily_burn_usd": 20,
            "idle_floor_usd": 20,
            "patron_revenue_usd_24h": 5
          }
        }
        """
        let losing = try XCTUnwrap(VendorSpendDecoder.decode(data: Data(losingJSON.utf8)))
        XCTAssertEqual(try XCTUnwrap(losing.summary.netMarginUsd), -15, accuracy: 0.0001)
        XCTAssertEqual(losing.summary.marginHealth, .negative)
        XCTAssertEqual(losing.summary.idleShareOfBurn, 1, accuracy: 0.0001)
    }

    func testUnknownVendorAndMissingFieldsNeverFailDecoding() throws {
        let snap = try XCTUnwrap(
            VendorSpendDecoder.decode(data: Data(FleetObservabilityFixtures.unknownVendorSpendJSON.utf8))
        )
        XCTAssertEqual(snap.vendorSpendVersion, 1)
        XCTAssertEqual(snap.summary.dailyBurnUsd, 2.5, accuracy: 0.0001)
        XCTAssertEqual(snap.summary.demandCostUsd, 0, accuracy: 0.0001)
        XCTAssertNil(snap.summary.patronRevenueUsd24h)
        XCTAssertEqual(snap.summary.totalVendors, 7)

        let future = try XCTUnwrap(snap.vendor(id: "future-cdn"))
        XCTAssertEqual(future.name, "Future CDN")
        XCTAssertTrue(future.isOK)
        XCTAssertEqual(future.byOperator["good-earth"] ?? -1, 0.8, accuracy: 0.0001)
        XCTAssertNil(snap.vendor(id: "broken"))

        let horizon = try XCTUnwrap(snap.vendor(id: "horizon"))
        XCTAssertTrue(horizon.estimated)
        XCTAssertNil(horizon.idleFloorUsd)
        XCTAssertTrue(horizon.details.hint == nil)

        XCTAssertTrue(snap.orderedVendors.contains(where: { $0.id == "future-cdn" }))
        XCTAssertEqual(snap.orderedVendors.prefix(7).map(\.id), VendorSpend.knownVendorIds)
    }

    func testCodableRoundTripAndResultEnvelope() throws {
        let original = FleetObservabilityFixtures.sampleVendorSpend()
        let encoded = try JSONEncoder().encode(original)
        let encodedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(encodedJSON["vendor_spend_version"])
        XCTAssertNotNil(encodedJSON["fetched_at"])
        let summaryJSON = try XCTUnwrap(encodedJSON["summary"] as? [String: Any])
        XCTAssertEqual((summaryJSON["patron_revenue_sats_24h"] as? NSNumber)?.intValue, 15000)
        let decoded = try JSONDecoder().decode(VendorSpendSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.summary.dailyBurnUsd, original.summary.dailyBurnUsd, accuracy: 0.0001)
        XCTAssertEqual(decoded.summary.patronRevenueSats24h, 15000)
        XCTAssertEqual(decoded.vendors.count, original.vendors.count)
        XCTAssertEqual(decoded.vendor(id: "neon")?.status, "ok")

        let enveloped = """
        { "result": \(FleetObservabilityFixtures.sampleVendorSpendJSON) }
        """
        let wrapped = try XCTUnwrap(VendorSpendDecoder.decode(data: Data(enveloped.utf8)))
        XCTAssertEqual(wrapped.summary.patronRevenueSats24h, 15000)
        XCTAssertEqual(wrapped.vendor(id: "neon")?.status, "ok")
    }

    func testBarDisplayPrefersLayer2USDAndHidesMarginWithoutRevenue() {
        let layer1 = FleetTelemetry.aggregate([
            FleetObservabilityFixtures.sensedVitals(nodeId: "a"),
            FleetObservabilityFixtures.bleedVitals(nodeId: "b"),
        ])
        let layer2 = FleetObservabilityFixtures.sampleVendorSpend()
        let display = VendorSpend.barDisplay(layer1: layer1, layer2: layer2)
        XCTAssertTrue(display.usesLayer2)
        XCTAssertEqual(display.burnText, "$12.34")
        XCTAssertEqual(display.idleText, "$4.56")
        XCTAssertEqual(display.projectionText, "$370")
        XCTAssertEqual(display.patronText, "$14.25")
        XCTAssertEqual(display.marginText, "$1.91")
        XCTAssertEqual(try XCTUnwrap(display.idleShare), 4.56 / 12.34, accuracy: 0.0001)
        XCTAssertEqual(display.marginHealth, .positive)

        let noRevenue = VendorSpendDecoder.decode(
            data: Data(FleetObservabilityFixtures.notConfiguredVendorSpendJSON.utf8)
        )
        let hidden = VendorSpend.barDisplay(layer1: layer1, layer2: noRevenue)
        XCTAssertEqual(hidden.patronText, "—")
        XCTAssertEqual(hidden.marginText, "—")
        XCTAssertNil(hidden.idleShare)

        let fallback = VendorSpend.barDisplay(layer1: layer1, layer2: nil)
        XCTAssertFalse(fallback.usesLayer2)
        XCTAssertEqual(fallback.burnText, FleetTelemetry.formatSats(layer1.burnSatsPerDay))
    }

    func testVendorEdgesResolveOperatorSlugs() {
        let snap = FleetObservabilityFixtures.sampleVendorSpend()
        let edges = VendorSpend.vendorEdges(
            snapshot: snap,
            operatorIdsBySlug: [
                "good-earth": "npub-good",
                "goodearth": "npub-good",
                "excalibur": "npub-ex",
            ]
        )
        XCTAssertTrue(edges.contains(where: {
            $0.operatorId == "npub-good" && $0.vendorId == "vendor:neon" && abs($0.costSats - 2.10) < 0.0001
        }))
        XCTAssertTrue(edges.contains(where: {
            $0.operatorId == "npub-ex" && $0.vendorId == "vendor:neon"
        }))
        XCTAssertTrue(edges.contains(where: {
            $0.operatorId == "npub-good" && $0.vendorId == "vendor:cloudflare"
        }))
        XCTAssertFalse(edges.contains(where: { $0.vendorId == "vendor:openrouter" }))
    }

    func testFormatUSDKeepsCompactBarLabels() {
        XCTAssertEqual(VendorSpend.formatUSD(4.56), "$4.56")
        XCTAssertEqual(VendorSpend.formatUSD(12.34), "$12.34")
        XCTAssertEqual(VendorSpend.formatUSD(370.20), "$370")
        XCTAssertEqual(VendorSpend.formatUSD(1500), "$1.5k")
        XCTAssertEqual(VendorSpend.formatUSD(-1.91), "-$1.91")
    }
}

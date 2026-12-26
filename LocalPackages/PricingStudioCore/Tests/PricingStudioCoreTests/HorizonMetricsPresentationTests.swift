import XCTest
@testable import PricingStudioCore

final class HorizonMetricsPresentationTests: XCTestCase {

    func testErrorRatePercent() {
        XCTAssertEqual(HorizonMetricsPresentation.errorRatePercent(0), "0%")
        XCTAssertEqual(HorizonMetricsPresentation.errorRatePercent(0.025), "2.5%")
        XCTAssertEqual(HorizonMetricsPresentation.errorRatePercent(0.1), "10%")
        XCTAssertEqual(HorizonMetricsPresentation.errorRatePercent(1), "100%")
    }

    func testP95LatencyMillisecondsAndSeconds() {
        XCTAssertEqual(HorizonMetricsPresentation.p95Latency(42), "42 ms")
        XCTAssertEqual(HorizonMetricsPresentation.p95Latency(1500), "1.5s")
        XCTAssertEqual(HorizonMetricsPresentation.p95Latency(12_000), "12s")
    }

    func testDeploymentStatusBadgeAndTone() {
        XCTAssertEqual(HorizonMetricsPresentation.deploymentStatusLabel("succeeded"), "Succeeded")
        XCTAssertEqual(HorizonMetricsPresentation.deploymentStatusTone("succeeded"), .positive)
        XCTAssertEqual(HorizonMetricsPresentation.deploymentStatusTone("deploying"), .warning)
        XCTAssertEqual(HorizonMetricsPresentation.deploymentStatusTone("failed"), .negative)
        XCTAssertEqual(HorizonMetricsPresentation.deploymentStatusTone("superseded"), .neutral)
        XCTAssertEqual(HorizonMetricsPresentation.deploymentStatusLabel(nil), "Unknown")
    }

    func testDatedTimestampIncludesFourDigitYear() {
        let date = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        let label = HorizonMetricsPresentation.datedLabel(date)
        XCTAssertTrue(label.contains("2026"), label)
        XCTAssertEqual(HorizonMetricsPresentation.timestampLabel(nil), "—")
    }

    func testRelativeTimestampForRecentDates() {
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        XCTAssertEqual(
            HorizonMetricsPresentation.timestampLabel(now.addingTimeInterval(-30), now: now),
            "just now"
        )
        XCTAssertEqual(
            HorizonMetricsPresentation.timestampLabel(now.addingTimeInterval(-120), now: now),
            "2 minutes ago"
        )
        let old = HorizonMetricsPresentation.timestampLabel(now.addingTimeInterval(-90_000), now: now)
        XCTAssertTrue(old.contains("2025") || old.contains("2026"), old)
    }

    func testInvoiceAmountUSD() {
        XCTAssertEqual(HorizonMetricsPresentation.invoiceAmountUSD("12.50"), "$12.50")
        XCTAssertEqual(HorizonMetricsPresentation.invoiceAmountUSD(""), "—")
        XCTAssertEqual(HorizonMetricsPresentation.invoiceAmountUSD("1250"), "$1.2k")
        XCTAssertEqual(HorizonMetricsPresentation.billingPlanLabel("ENTERPRISE"), "Enterprise")
    }

    func testErrorCopyNeverLeaksJSONOrApiKey() {
        let copy = HorizonMetricsErrorCopy.display(
            #"{"message":"bad key fmcp_secret_abc"}"#
        )
        XCTAssertFalse(copy.contains("{"))
        XCTAssertFalse(copy.contains("fmcp_secret_abc"))
        XCTAssertEqual(HorizonMetricsError.unauthorized.localizedDescription, HorizonMetricsErrorCopy.unauthorized)
        XCTAssertEqual(HorizonMetricsError.missingApiKey.localizedDescription, HorizonMetricsErrorCopy.missingApiKey)
    }
}

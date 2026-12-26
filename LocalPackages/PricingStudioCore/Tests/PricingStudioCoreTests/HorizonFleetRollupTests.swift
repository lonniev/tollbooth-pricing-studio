import XCTest
@testable import PricingStudioCore

final class HorizonFleetRollupTests: XCTestCase {

    func testRollupSumsCallsErrorsAndUsesWorstP95() {
        let results = [
            result(
                id: "npub-a",
                name: "Alpha MCP",
                calls: 100,
                errorRate: 0.10,
                p95Ms: 40,
                status: "succeeded",
                tools: [HorizonToolUsage(name: "check_price", calls: 80)]
            ),
            result(
                id: "npub-b",
                name: "Bravo MCP",
                calls: 50,
                errorRate: 0.0,
                p95Ms: 180,
                status: "succeeded",
                tools: [
                    HorizonToolUsage(name: "check_price", calls: 20),
                    HorizonToolUsage(name: "check_balance", calls: 30),
                ]
            ),
        ]

        let rollup = HorizonFleetAggregator.rollup(results: results)
        XCTAssertEqual(rollup.totalCalls, 150)
        XCTAssertEqual(rollup.totalErrors, 10)
        XCTAssertEqual(rollup.errorRate, 10.0 / 150.0, accuracy: 0.0001)
        XCTAssertEqual(rollup.worstP95Ms, 180)
        XCTAssertEqual(rollup.liveTargetCount, 2)
        XCTAssertEqual(rollup.liveSummary, "2 / 2 live")
        XCTAssertEqual(rollup.windowLabel, "24h")
        XCTAssertEqual(rollup.topTools.map(\.name), ["check_price", "check_balance"])
        XCTAssertEqual(rollup.topTools[0].calls, 100)
        XCTAssertEqual(rollup.topTools[1].calls, 30)
        XCTAssertFalse(rollup.hasPartialFailure)
    }

    func testRollupKeepsSuccessfulTargetsWhenSomeFail() {
        let results = [
            result(id: "npub-a", name: "Alpha MCP", calls: 12, errorRate: 0, p95Ms: 20, status: "succeeded"),
            HorizonOperatorSnapshotResult(
                operatorId: "npub-b",
                displayName: "Bravo MCP",
                error: "Could not reach Horizon. Try again in a moment."
            ),
            result(id: "npub-c", name: "Charlie MCP", calls: 0, errorRate: 0, p95Ms: 0, status: "failed"),
        ]

        let rollup = HorizonFleetAggregator.rollup(results: results)
        XCTAssertEqual(rollup.requestedTargetCount, 3)
        XCTAssertEqual(rollup.reportedTargetCount, 2)
        XCTAssertEqual(rollup.reportedSummary, "2 of 3 reported")
        XCTAssertEqual(rollup.totalCalls, 12)
        XCTAssertEqual(rollup.liveTargetCount, 1)
        XCTAssertEqual(rollup.unhealthyTargetCount, 1)
        XCTAssertTrue(rollup.hasPartialFailure)
        XCTAssertEqual(rollup.operators.map(\.displayName), ["Alpha MCP", "Bravo MCP", "Charlie MCP"])
        XCTAssertTrue(rollup.operators.first(where: { $0.displayName == "Bravo MCP" })?.loadFailed ?? false)
    }

    func testZeroCallTargetsStayInTheSplitAndSortAlphabeticallyOnTies() {
        let results = [
            result(id: "npub-z", name: "Zulu MCP", calls: 0, errorRate: 0, p95Ms: 8, status: "succeeded"),
            result(id: "npub-a", name: "Alpha MCP", calls: 0, errorRate: 0, p95Ms: 9, status: "succeeded"),
            result(id: "npub-m", name: "Mike MCP", calls: 4, errorRate: 0, p95Ms: 11, status: "deploying"),
        ]
        let rollup = HorizonFleetAggregator.rollup(results: results)
        XCTAssertEqual(rollup.operators.map(\.displayName), ["Mike MCP", "Alpha MCP", "Zulu MCP"])
        XCTAssertEqual(rollup.totalCalls, 4)
        XCTAssertEqual(rollup.worstP95Ms, 11)
    }

    func testMergedTopToolsDoNotAveragePercentiles() {
        let results = [
            result(
                id: "npub-a",
                name: "Alpha MCP",
                calls: 10,
                errorRate: 0,
                p95Ms: 20,
                status: "succeeded",
                tools: [HorizonToolUsage(name: "search", calls: 10, errorRate: 0, p95Ms: 20)]
            ),
            result(
                id: "npub-b",
                name: "Bravo MCP",
                calls: 10,
                errorRate: 0,
                p95Ms: 90,
                status: "succeeded",
                tools: [HorizonToolUsage(name: "search", calls: 10, errorRate: 0.2, p95Ms: 90)]
            ),
        ]
        let rollup = HorizonFleetAggregator.rollup(results: results)
        XCTAssertEqual(rollup.topTools.count, 1)
        XCTAssertEqual(rollup.topTools[0].calls, 20)
        XCTAssertEqual(rollup.topTools[0].p95Ms, 90)
        XCTAssertEqual(rollup.topTools[0].errorRate, 0.1, accuracy: 0.0001)
    }

    func testUsageMissingTargetDoesNotInventCalls() {
        let snapshot = HorizonTargetSnapshot(
            organizationId: "org-1",
            target: HorizonTarget(id: "t1", projectId: "p1", slug: "production"),
            latestDeployment: HorizonDeployment(
                id: "d1",
                projectId: "p1",
                targetId: "t1",
                versionId: "v1",
                status: "succeeded"
            ),
            usage: nil,
            usageError: "Horizon returned HTTP 500."
        )
        let rollup = HorizonFleetAggregator.rollup(results: [
            HorizonOperatorSnapshotResult(
                operatorId: "npub-a",
                displayName: "Alpha MCP",
                snapshot: snapshot
            )
        ])
        XCTAssertEqual(rollup.totalCalls, 0)
        XCTAssertEqual(rollup.usageReportedCount, 0)
        XCTAssertTrue(rollup.operators[0].usageMissing)
        XCTAssertEqual(rollup.liveTargetCount, 1)
        XCTAssertNil(rollup.worstP95Ms)
    }

    func testBilledUsdMapsAuthoritySplitOntoOperatorIds() {
        let billed = HorizonFleetAggregator.billedUsdByOperatorId(
            byOperator: ["alpha-mcp": 1.25, "bravo": 0.40],
            operators: [
                (id: "npub-a", slug: "alpha-mcp", displayName: "Alpha MCP"),
                (id: "npub-b", slug: nil, displayName: "Bravo MCP"),
            ]
        )
        XCTAssertEqual(billed["npub-a"] ?? -1, 1.25, accuracy: 0.0001)
        XCTAssertEqual(billed["npub-b"] ?? -1, 0.40, accuracy: 0.0001)
    }

    func testConcurrentFetchHonorsLimitAndKeepsOrder() async {
        let tracker = ConcurrencyTracker()
        let output = await HorizonConcurrentFetch.map(Array(0..<9), limit: 3) { value in
            await tracker.enter()
            try? await Task.sleep(nanoseconds: 20_000_000)
            await tracker.leave()
            return value * 2
        }
        XCTAssertEqual(output, [0, 2, 4, 6, 8, 10, 12, 14, 16])
        let peak = await tracker.peak
        XCTAssertLessThanOrEqual(peak, 3)
        XCTAssertGreaterThan(peak, 1)
    }

    private func result(
        id: String,
        name: String,
        calls: Int,
        errorRate: Double,
        p95Ms: Double,
        status: String,
        tools: [HorizonToolUsage] = []
    ) -> HorizonOperatorSnapshotResult {
        HorizonOperatorSnapshotResult(
            operatorId: id,
            displayName: name,
            snapshot: HorizonTargetSnapshot(
                organizationId: "org-1",
                target: HorizonTarget(id: "t-\(id)", projectId: "p1", slug: "production"),
                latestDeployment: HorizonDeployment(
                    id: "d-\(id)",
                    projectId: "p1",
                    targetId: "t-\(id)",
                    versionId: "v1",
                    status: status
                ),
                usage: HorizonUsageSummary(calls: calls, uniqueActors: 1, errorRate: errorRate, p95Ms: p95Ms),
                topTools: tools
            )
        )
    }
}

private actor ConcurrencyTracker {
    private var current = 0
    private(set) var peak = 0

    func enter() {
        current += 1
        peak = max(peak, current)
    }

    func leave() {
        current -= 1
    }
}

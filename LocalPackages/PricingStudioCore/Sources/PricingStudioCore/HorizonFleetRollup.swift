import Foundation

/// One matched operator's Horizon snapshot, or the friendly failure that
/// kept that target out of the fleet rollup.
public struct HorizonOperatorSnapshotResult: Equatable, Sendable, Identifiable {
    public var id: String { operatorId }
    public var operatorId: String
    public var displayName: String
    public var snapshot: HorizonTargetSnapshot?
    public var error: String?
    public var billedUsd: Double?

    public init(
        operatorId: String,
        displayName: String,
        snapshot: HorizonTargetSnapshot? = nil,
        error: String? = nil,
        billedUsd: Double? = nil
    ) {
        self.operatorId = operatorId
        self.displayName = displayName
        self.snapshot = snapshot
        self.error = error
        self.billedUsd = billedUsd
    }

    public var reported: Bool { snapshot != nil }
}

/// Per-operator row for the Prefect Horizon vendor inspector.
public struct HorizonOperatorRollupRow: Equatable, Sendable, Identifiable {
    public var id: String { operatorId }
    public var operatorId: String
    public var displayName: String
    public var calls: Int
    public var errorRate: Double
    public var p95Ms: Double?
    public var deploymentStatus: String?
    public var billedUsd: Double?
    public var loadFailed: Bool
    public var usageMissing: Bool

    public init(
        operatorId: String,
        displayName: String,
        calls: Int = 0,
        errorRate: Double = 0,
        p95Ms: Double? = nil,
        deploymentStatus: String? = nil,
        billedUsd: Double? = nil,
        loadFailed: Bool = false,
        usageMissing: Bool = false
    ) {
        self.operatorId = operatorId
        self.displayName = displayName
        self.calls = calls
        self.errorRate = errorRate
        self.p95Ms = p95Ms
        self.deploymentStatus = deploymentStatus
        self.billedUsd = billedUsd
        self.loadFailed = loadFailed
        self.usageMissing = usageMissing
    }
}

/// Fleet usage rolled up across Horizon-matched operators.
public struct HorizonFleetRollup: Equatable, Sendable {
    public var windowLabel: String
    public var totalCalls: Int
    public var totalErrors: Int
    public var errorRate: Double
    /// Worst (maximum) per-target p95. Percentiles are never averaged.
    public var worstP95Ms: Double?
    public var topTools: [HorizonToolUsage]
    public var liveTargetCount: Int
    public var unhealthyTargetCount: Int
    public var reportedTargetCount: Int
    public var requestedTargetCount: Int
    public var usageReportedCount: Int
    public var operators: [HorizonOperatorRollupRow]
    public var fetchedAt: Date?

    public init(
        windowLabel: String = HorizonFleetAggregator.defaultWindowLabel,
        totalCalls: Int = 0,
        totalErrors: Int = 0,
        errorRate: Double = 0,
        worstP95Ms: Double? = nil,
        topTools: [HorizonToolUsage] = [],
        liveTargetCount: Int = 0,
        unhealthyTargetCount: Int = 0,
        reportedTargetCount: Int = 0,
        requestedTargetCount: Int = 0,
        usageReportedCount: Int = 0,
        operators: [HorizonOperatorRollupRow] = [],
        fetchedAt: Date? = nil
    ) {
        self.windowLabel = windowLabel
        self.totalCalls = totalCalls
        self.totalErrors = totalErrors
        self.errorRate = errorRate
        self.worstP95Ms = worstP95Ms
        self.topTools = topTools
        self.liveTargetCount = liveTargetCount
        self.unhealthyTargetCount = unhealthyTargetCount
        self.reportedTargetCount = reportedTargetCount
        self.requestedTargetCount = requestedTargetCount
        self.usageReportedCount = usageReportedCount
        self.operators = operators
        self.fetchedAt = fetchedAt
    }

    public var hasPartialFailure: Bool {
        reportedTargetCount < requestedTargetCount
            || operators.contains(where: \.usageMissing)
    }

    public var liveSummary: String {
        "\(liveTargetCount) / \(requestedTargetCount) live"
    }

    public var reportedSummary: String? {
        guard requestedTargetCount > 0, reportedTargetCount < requestedTargetCount else {
            return nil
        }
        return "\(reportedTargetCount) of \(requestedTargetCount) reported"
    }
}

/// Pure rollup of Horizon target snapshots. PricingStudioCore stays host-free
/// so fleet math is unit-tested without the app.
public enum HorizonFleetAggregator {
    public static let defaultWindowLabel = "24h"
    public static let defaultTopToolLimit = 4
    public static let defaultConcurrency = 4

    public static func rollup(
        results: [HorizonOperatorSnapshotResult],
        windowLabel: String = defaultWindowLabel,
        topToolLimit: Int = defaultTopToolLimit
    ) -> HorizonFleetRollup {
        var totalCalls = 0
        var weightedErrors = 0.0
        var worstP95: Double?
        var usageReported = 0
        var live = 0
        var unhealthy = 0
        var reported = 0
        var fetchedAt: Date?
        var toolsByKey: [String: HorizonToolUsage] = [:]
        var rows: [HorizonOperatorRollupRow] = []

        for result in results {
            let name = displayName(result)
            guard let snapshot = result.snapshot else {
                rows.append(
                    HorizonOperatorRollupRow(
                        operatorId: result.operatorId,
                        displayName: name,
                        billedUsd: result.billedUsd,
                        loadFailed: true,
                        usageMissing: true
                    )
                )
                continue
            }

            reported += 1
            if fetchedAt == nil || snapshot.fetchedAt > (fetchedAt ?? .distantPast) {
                fetchedAt = snapshot.fetchedAt
            }

            let status = snapshot.latestDeployment?.status
            if isLiveDeployment(status) { live += 1 }
            if isUnhealthyDeployment(status) || snapshot.deploymentError != nil {
                unhealthy += 1
            }

            var calls = 0
            var errorRate = 0.0
            var p95: Double?
            var usageMissing = snapshot.usage == nil
            if let usage = snapshot.usage {
                usageReported += 1
                calls = max(0, usage.calls)
                errorRate = max(0, usage.errorRate)
                p95 = max(0, usage.p95Ms)
                totalCalls += calls
                weightedErrors += errorRate * Double(calls)
                if let current = p95 {
                    worstP95 = max(worstP95 ?? current, current)
                }
            }

            mergeTools(snapshot.topTools, into: &toolsByKey)

            rows.append(
                HorizonOperatorRollupRow(
                    operatorId: result.operatorId,
                    displayName: name,
                    calls: calls,
                    errorRate: errorRate,
                    p95Ms: p95,
                    deploymentStatus: status,
                    billedUsd: result.billedUsd,
                    loadFailed: false,
                    usageMissing: usageMissing
                )
            )
        }

        let errorRate = totalCalls > 0 ? weightedErrors / Double(totalCalls) : 0
        let topTools = toolsByKey.values.sorted { lhs, rhs in
            if lhs.calls != rhs.calls { return lhs.calls > rhs.calls }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        return HorizonFleetRollup(
            windowLabel: windowLabel,
            totalCalls: totalCalls,
            totalErrors: Int(weightedErrors.rounded()),
            errorRate: errorRate,
            worstP95Ms: worstP95,
            topTools: Array(topTools.prefix(max(0, topToolLimit))),
            liveTargetCount: live,
            unhealthyTargetCount: unhealthy,
            reportedTargetCount: reported,
            requestedTargetCount: results.count,
            usageReportedCount: usageReported,
            operators: sortOperators(rows),
            fetchedAt: fetchedAt
        )
    }

    /// Call volume descending, then display name ascending.
    public static func sortOperators(_ rows: [HorizonOperatorRollupRow]) -> [HorizonOperatorRollupRow] {
        rows.sorted { lhs, rhs in
            if lhs.calls != rhs.calls { return lhs.calls > rhs.calls }
            let names = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if names != .orderedSame { return names == .orderedAscending }
            return lhs.operatorId < rhs.operatorId
        }
    }

    public static func isLiveDeployment(_ status: String?) -> Bool {
        status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "succeeded"
    }

    public static func isUnhealthyDeployment(_ status: String?) -> Bool {
        status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "failed"
    }

    /// Map Authority `by_operator` dollars onto matched operator ids.
    public static func billedUsdByOperatorId(
        byOperator: [String: Double],
        operators: [(id: String, slug: String?, displayName: String)]
    ) -> [String: Double] {
        guard !byOperator.isEmpty else { return [:] }
        var slugMap: [String: String] = [:]
        for operatorNode in operators {
            if let slug = operatorNode.slug, !slug.isEmpty {
                let normalized = VendorSpend.normalizeOperatorSlug(slug)
                if slugMap[normalized] == nil { slugMap[normalized] = operatorNode.id }
            }
            let fromName = VendorSpend.normalizeOperatorSlug(operatorNode.displayName)
            if !fromName.isEmpty, slugMap[fromName] == nil {
                slugMap[fromName] = operatorNode.id
            }
        }
        var billed: [String: Double] = [:]
        for (key, usd) in byOperator {
            guard let operatorId = VendorSpend.resolveOperatorId(
                attributionKey: key,
                operatorIdsBySlug: slugMap
            ) else { continue }
            billed[operatorId, default: 0] += usd
        }
        return billed
    }

    private static func displayName(_ result: HorizonOperatorSnapshotResult) -> String {
        let trimmed = result.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? result.operatorId : trimmed
    }

    private static func mergeTools(
        _ tools: [HorizonToolUsage],
        into store: inout [String: HorizonToolUsage]
    ) {
        for tool in tools {
            let name = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = "\(tool.kind):\(name.lowercased())"
            if var existing = store[key] {
                let combinedCalls = existing.calls + max(0, tool.calls)
                let weighted = existing.errorRate * Double(existing.calls)
                    + max(0, tool.errorRate) * Double(max(0, tool.calls))
                existing.calls = combinedCalls
                existing.errorRate = combinedCalls > 0 ? weighted / Double(combinedCalls) : 0
                existing.p95Ms = max(existing.p95Ms, max(0, tool.p95Ms))
                store[key] = existing
            } else {
                store[key] = HorizonToolUsage(
                    name: name,
                    kind: tool.kind,
                    calls: max(0, tool.calls),
                    errorRate: max(0, tool.errorRate),
                    p95Ms: max(0, tool.p95Ms)
                )
            }
        }
    }
}

/// Bounded concurrent map used when fetching Horizon snapshots for many
/// matched operators. Results keep the input order.
public enum HorizonConcurrentFetch {
    public static func map<Item: Sendable, Output: Sendable>(
        _ items: [Item],
        limit: Int = HorizonFleetAggregator.defaultConcurrency,
        transform: @Sendable @escaping (Item) async -> Output
    ) async -> [Output] {
        guard !items.isEmpty else { return [] }
        let cap = max(1, limit)
        return await withTaskGroup(of: (Int, Output).self) { group in
            var nextIndex = 0
            var inFlight = 0
            var slots = Array<Output?>(repeating: nil, count: items.count)

            func enqueueAvailable() {
                while inFlight < cap, nextIndex < items.count {
                    let index = nextIndex
                    let item = items[index]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        (index, await transform(item))
                    }
                }
            }

            enqueueAvailable()
            for await (index, output) in group {
                slots[index] = output
                inFlight -= 1
                enqueueAvailable()
            }
            return slots.map { $0! }
        }
    }
}

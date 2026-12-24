import Foundation

/// Live operator health decoded from a `service_status` payload.
/// In-memory only — never persisted to SwiftData or CloudKit.
public struct NodeVitals: Equatable, Sendable, Identifiable {
    public var id: String { nodeId }

    public var nodeId: String
    public var telemetryVersion: Int?
    /// True when the wheel published a telemetry snapshot.
    public var selfSensing: Bool
    public var reachable: Bool
    public var aliveness: Aliveness
    public var wheelVersion: String?
    public var slug: String?

    public var toolCalls: Int
    public var toolSats: Int
    public var demand: Double
    public var llmTokens: Int
    public var neonQueries: Int
    public var processRSSMB: Double?
    public var processCPUPct: Double?
    public var processUptimeSeconds: Double?

    public var burnSatsPerDay: Double
    public var idleFloorSatsPerDay: Double
    public var patronRevenueSatsPerDay: Double
    public var vendors: [VendorBill]
    public var fetchedAt: Date?

    public init(
        nodeId: String,
        telemetryVersion: Int? = nil,
        selfSensing: Bool,
        reachable: Bool,
        aliveness: Aliveness,
        wheelVersion: String? = nil,
        slug: String? = nil,
        toolCalls: Int = 0,
        toolSats: Int = 0,
        demand: Double = 0,
        llmTokens: Int = 0,
        neonQueries: Int = 0,
        processRSSMB: Double? = nil,
        processCPUPct: Double? = nil,
        processUptimeSeconds: Double? = nil,
        burnSatsPerDay: Double = 0,
        idleFloorSatsPerDay: Double = 0,
        patronRevenueSatsPerDay: Double = 0,
        vendors: [VendorBill] = [],
        fetchedAt: Date? = nil
    ) {
        self.nodeId = nodeId
        self.telemetryVersion = telemetryVersion
        self.selfSensing = selfSensing
        self.reachable = reachable
        self.aliveness = aliveness
        self.wheelVersion = wheelVersion
        self.slug = slug
        self.toolCalls = toolCalls
        self.toolSats = toolSats
        self.demand = demand
        self.llmTokens = llmTokens
        self.neonQueries = neonQueries
        self.processRSSMB = processRSSMB
        self.processCPUPct = processCPUPct
        self.processUptimeSeconds = processUptimeSeconds
        self.burnSatsPerDay = burnSatsPerDay
        self.idleFloorSatsPerDay = idleFloorSatsPerDay
        self.patronRevenueSatsPerDay = patronRevenueSatsPerDay
        self.vendors = vendors
        self.fetchedAt = fetchedAt
    }

    /// Old wheel, missing wheel, or a status payload with no telemetry block.
    public static func unsensed(
        nodeId: String,
        reachable: Bool,
        wheelVersion: String? = nil,
        slug: String? = nil,
        fetchedAt: Date? = nil
    ) -> NodeVitals {
        NodeVitals(
            nodeId: nodeId,
            telemetryVersion: nil,
            selfSensing: false,
            reachable: reachable,
            aliveness: reachable ? .unknown : .down,
            wheelVersion: wheelVersion,
            slug: slug,
            fetchedAt: fetchedAt
        )
    }

    public static func unreachable(nodeId: String, fetchedAt: Date? = nil) -> NodeVitals {
        unsensed(nodeId: nodeId, reachable: false, fetchedAt: fetchedAt)
    }

    /// Share of billed cost covered by patron sats, clamped to 0...1.
    public var costCoveredShare: Double {
        let cost = max(burnSatsPerDay, 0)
        guard cost > 0 else { return patronRevenueSatsPerDay > 0 ? 1 : 0 }
        return min(1, max(0, patronRevenueSatsPerDay / cost))
    }

    public var hasShortfall: Bool {
        selfSensing && burnSatsPerDay > 0 && patronRevenueSatsPerDay + 0.0001 < burnSatsPerDay
    }

    public var netMarginSatsPerDay: Double {
        patronRevenueSatsPerDay - burnSatsPerDay
    }

    public var vendorCostSatsPerDay: Double {
        vendors.reduce(0) { $0 + $1.costSats }
    }

    /// Surge when demand is high and margin is non-negative; bleed when
    /// cost outruns patron sats.
    public var pulse: PulseKind? {
        guard selfSensing else { return nil }
        if hasShortfall || netMarginSatsPerDay < 0 { return .bleed }
        if demand >= 0.65 { return .surge }
        return nil
    }

    public var resourcePressure: Double {
        let cpu = min(1, max(0, (processCPUPct ?? 0) / 100))
        let rss = min(1, max(0, (processRSSMB ?? 0) / 512))
        let neon = min(1, Double(neonQueries) / 5_000)
        let llm = min(1, Double(llmTokens) / 200_000)
        return max(cpu, rss, neon, llm)
    }
}

public enum Aliveness: String, Equatable, Sendable {
    case live
    case stale
    case down
    case unknown
}

public enum PulseKind: String, Equatable, Sendable {
    case surge
    case bleed
}

public struct VendorBill: Equatable, Sendable, Identifiable, Hashable {
    public var id: String { host }
    public var host: String
    public var name: String
    public var calls: Int
    public var costSats: Double

    public init(host: String, name: String? = nil, calls: Int = 0, costSats: Double = 0) {
        self.host = host
        self.name = name ?? host
        self.calls = calls
        self.costSats = costSats
    }
}

// MARK: - Decoding

public enum NodeVitalsDecoder {
    /// Decode a `service_status` JSON object. Missing telemetry yields the
    /// unsensed fallback rather than throwing.
    public static func decode(
        data: Data,
        nodeId: String,
        reachable: Bool = true,
        fetchedAt: Date = Date()
    ) -> NodeVitals {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unsensed(nodeId: nodeId, reachable: reachable, fetchedAt: fetchedAt)
        }
        return decode(json: json, nodeId: nodeId, reachable: reachable, fetchedAt: fetchedAt)
    }

    public static func decode(
        json: [String: Any],
        nodeId: String,
        reachable: Bool = true,
        fetchedAt: Date = Date()
    ) -> NodeVitals {
        let wheel = string(json["tollbooth_dpyc_version"]) ?? string(json["version"])
        let slug = string(json["slug"])
        let telemetry = telemetryObject(in: json)
        let version = int(json["telemetry_version"])
            ?? telemetry.flatMap { int($0["telemetry_version"]) }

        guard let telemetry, version != nil || !telemetry.isEmpty else {
            return .unsensed(
                nodeId: nodeId,
                reachable: reachable,
                wheelVersion: wheel,
                slug: slug,
                fetchedAt: fetchedAt
            )
        }

        let tools = dict(telemetry["tools"]) ?? dict(telemetry["tool"]) ?? [:]
        let llm = dict(telemetry["llm"]) ?? [:]
        let neon = dict(telemetry["neon"]) ?? [:]
        let process = dict(telemetry["process"]) ?? dict(telemetry["process_stats"]) ?? [:]
        let cost = dict(telemetry["cost"]) ?? dict(telemetry["money"]) ?? [:]

        let toolCalls = int(tools["calls"]) ?? int(telemetry["tool_calls"]) ?? 0
        let toolSats = int(tools["sats"]) ?? int(telemetry["tool_sats"]) ?? int(telemetry["sats"]) ?? 0
        let demand = double(tools["demand"]) ?? double(telemetry["demand"]) ?? 0
        let llmTokens = int(llm["tokens"])
            ?? int(llm["total_tokens"])
            ?? int(telemetry["llm_tokens"])
            ?? 0
        let neonQueries = int(neon["queries"]) ?? int(telemetry["neon_queries"]) ?? 0

        let vendors = decodeVendors(telemetry)
        let vendorCost = vendors.reduce(0.0) { $0 + $1.costSats }

        let patron = double(cost["patron_revenue_sats_per_day"])
            ?? double(cost["patron_sats"])
            ?? double(telemetry["patron_revenue_sats_per_day"])
            ?? Double(toolSats)
        let idle = double(cost["idle_floor_sats_per_day"])
            ?? double(telemetry["idle_floor_sats_per_day"])
            ?? 0
        let burn = double(cost["burn_sats_per_day"])
            ?? double(telemetry["burn_sats_per_day"])
            ?? (vendorCost + idle)

        let alive: Aliveness
        if !reachable {
            alive = .down
        } else if let stamp = string(telemetry["sampled_at"]) ?? string(json["sampled_at"]),
                  isStale(stamp, now: fetchedAt) {
            alive = .stale
        } else {
            alive = .live
        }

        return NodeVitals(
            nodeId: nodeId,
            telemetryVersion: version ?? 1,
            selfSensing: true,
            reachable: reachable,
            aliveness: alive,
            wheelVersion: wheel,
            slug: slug,
            toolCalls: toolCalls,
            toolSats: toolSats,
            demand: demand,
            llmTokens: llmTokens,
            neonQueries: neonQueries,
            processRSSMB: double(process["rss_mb"]) ?? double(process["rssMb"]),
            processCPUPct: double(process["cpu_pct"]) ?? double(process["cpu"]),
            processUptimeSeconds: double(process["uptime_s"]) ?? double(process["uptime_seconds"]),
            burnSatsPerDay: burn,
            idleFloorSatsPerDay: idle,
            patronRevenueSatsPerDay: patron,
            vendors: vendors,
            fetchedAt: fetchedAt
        )
    }

    private static func telemetryObject(in json: [String: Any]) -> [String: Any]? {
        if let nested = dict(json["telemetry"]) { return nested }
        if json["telemetry_version"] != nil,
           json["tools"] != nil || json["tool_calls"] != nil || json["upstream"] != nil {
            return json
        }
        return nil
    }

    private static func decodeVendors(_ telemetry: [String: Any]) -> [VendorBill] {
        let raw = telemetry["upstream"]
            ?? telemetry["upstream_hosts"]
            ?? telemetry["vendors"]
        guard let list = raw as? [Any] else { return [] }
        return list.compactMap { item in
            if let host = item as? String, !host.isEmpty {
                return VendorBill(host: host)
            }
            guard let row = item as? [String: Any] else { return nil }
            let host = string(row["host"]) ?? string(row["vendor"]) ?? string(row["name"])
            guard let host, !host.isEmpty else { return nil }
            return VendorBill(
                host: host,
                name: string(row["name"]) ?? string(row["vendor"]) ?? host,
                calls: int(row["calls"]) ?? 0,
                costSats: double(row["cost_sats"]) ?? double(row["sats"]) ?? double(row["cost"]) ?? 0
            )
        }
    }

    private static func isStale(_ stamp: String, now: Date) -> Bool {
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        guard let date = isoFrac.date(from: stamp) ?? iso.date(from: stamp) else { return false }
        return now.timeIntervalSince(date) > 15 * 60
    }

    private static func dict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private static func string(_ value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed == "unknown" ? nil : trimmed
        }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

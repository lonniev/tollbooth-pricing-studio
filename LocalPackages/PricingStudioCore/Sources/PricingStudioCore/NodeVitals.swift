import Foundation

/// Live operator health decoded from a `service_status` payload.
/// In-memory only — never persisted to SwiftData or CloudKit.
public struct NodeVitals: Equatable, Sendable, Identifiable {
    public var id: String { nodeId }

    public var nodeId: String
    public var telemetryVersion: Int?
    /// True when the wheel published an enabled telemetry snapshot.
    public var selfSensing: Bool
    public var reachable: Bool
    public var aliveness: Aliveness
    public var wheelVersion: String?
    public var slug: String?
    public var otlpEnabled: Bool

    public var toolCalls: Int
    public var toolDenied: Int
    public var toolSats: Int
    public var demand: Double
    public var demandMinute: Int
    public var demandHour: Int
    public var llmTokens: Int
    public var llmInputTokens: Int
    public var llmOutputTokens: Int
    public var neonQueries: Int
    public var jobRuns: Int
    public var processRSSMB: Double?
    public var processRSSBytes: Int?
    public var processCPUPct: Double?
    public var processCPUSeconds: Double?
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
        otlpEnabled: Bool = false,
        toolCalls: Int = 0,
        toolDenied: Int = 0,
        toolSats: Int = 0,
        demand: Double = 0,
        demandMinute: Int = 0,
        demandHour: Int = 0,
        llmTokens: Int = 0,
        llmInputTokens: Int = 0,
        llmOutputTokens: Int = 0,
        neonQueries: Int = 0,
        jobRuns: Int = 0,
        processRSSMB: Double? = nil,
        processRSSBytes: Int? = nil,
        processCPUPct: Double? = nil,
        processCPUSeconds: Double? = nil,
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
        self.otlpEnabled = otlpEnabled
        self.toolCalls = toolCalls
        self.toolDenied = toolDenied
        self.toolSats = toolSats
        self.demand = demand
        self.demandMinute = demandMinute
        self.demandHour = demandHour
        self.llmTokens = llmTokens
        self.llmInputTokens = llmInputTokens
        self.llmOutputTokens = llmOutputTokens
        self.neonQueries = neonQueries
        self.jobRuns = jobRuns
        self.processRSSMB = processRSSMB
        self.processRSSBytes = processRSSBytes
        self.processCPUPct = processCPUPct
        self.processCPUSeconds = processCPUSeconds
        self.processUptimeSeconds = processUptimeSeconds
        self.burnSatsPerDay = burnSatsPerDay
        self.idleFloorSatsPerDay = idleFloorSatsPerDay
        self.patronRevenueSatsPerDay = patronRevenueSatsPerDay
        self.vendors = vendors
        self.fetchedAt = fetchedAt
    }

    /// Old wheel, missing wheel, `telemetry == nil`, or `telemetry.enabled == false`.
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
    public var durationSeconds: Double

    public init(
        host: String,
        name: String? = nil,
        calls: Int = 0,
        costSats: Double = 0,
        durationSeconds: Double = 0
    ) {
        self.host = host
        self.name = name ?? host
        self.calls = calls
        self.costSats = costSats
        self.durationSeconds = durationSeconds
    }
}

// MARK: - Decoding

public enum NodeVitalsDecoder {
    /// Decode a `service_status` JSON object. Missing telemetry, JSON null,
    /// or `enabled == false` yields the unsensed fallback rather than throwing.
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
        let version = int(json["telemetry_version"])

        guard let telemetry = telemetryObject(in: json) else {
            return .unsensed(
                nodeId: nodeId,
                reachable: reachable,
                wheelVersion: wheel,
                slug: slug,
                fetchedAt: fetchedAt
            )
        }

        if bool(telemetry["enabled"]) == false {
            return .unsensed(
                nodeId: nodeId,
                reachable: reachable,
                wheelVersion: wheel,
                slug: slug,
                fetchedAt: fetchedAt
            )
        }

        let tools = dict(telemetry["tools"]) ?? [:]
        let llm = dict(telemetry["llm"]) ?? [:]
        let db = dict(telemetry["db"]) ?? [:]
        let jobs = dict(telemetry["jobs"]) ?? [:]
        let process = dict(telemetry["process"]) ?? [:]

        let toolCalls = int(tools["calls"]) ?? 0
        let toolDenied = int(tools["denied"]) ?? 0
        let toolSats = int(tools["sats_debited"]) ?? int(tools["sats"]) ?? 0

        let demandTotals = demandTotals(from: telemetry["demand"])
        let demandScore = demandScore(minute: demandTotals.minute, hour: demandTotals.hour)

        let inputTokens = int(llm["input_tokens"]) ?? 0
        let outputTokens = int(llm["output_tokens"]) ?? 0
        let llmTokens = inputTokens + outputTokens
        let neonQueries = int(db["operations"]) ?? 0
        let jobRuns = int(jobs["runs"]) ?? 0

        let rssBytes = int(process["rss_bytes"])
        let rssMB = rssBytes.map { Double($0) / 1_048_576.0 }
            ?? double(process["rss_mb"])
        let cpuSeconds = double(process["cpu_seconds"])
        let uptime = double(process["uptime_seconds"]) ?? double(process["uptime_s"])
        let cpuPct: Double?
        if let explicit = double(process["cpu_pct"]) ?? double(process["cpu"]) {
            cpuPct = explicit
        } else if let cpuSeconds, let uptime, uptime > 0 {
            cpuPct = min(100, max(0, (cpuSeconds / uptime) * 100))
        } else {
            cpuPct = nil
        }

        let vendors = decodeVendors(telemetry)
        let patron = Double(toolSats)
        // Phase 1A snapshots report HTTP duration by host, not vendor-billed sats.
        let burn = vendors.reduce(0.0) { $0 + $1.costSats }

        let alive: Aliveness = reachable ? .live : .down

        return NodeVitals(
            nodeId: nodeId,
            telemetryVersion: version ?? 1,
            selfSensing: true,
            reachable: reachable,
            aliveness: alive,
            wheelVersion: wheel,
            slug: slug,
            otlpEnabled: bool(telemetry["otlp"]) ?? false,
            toolCalls: toolCalls,
            toolDenied: toolDenied,
            toolSats: toolSats,
            demand: demandScore,
            demandMinute: demandTotals.minute,
            demandHour: demandTotals.hour,
            llmTokens: llmTokens,
            llmInputTokens: inputTokens,
            llmOutputTokens: outputTokens,
            neonQueries: neonQueries,
            jobRuns: jobRuns,
            processRSSMB: rssMB,
            processRSSBytes: rssBytes,
            processCPUPct: cpuPct,
            processCPUSeconds: cpuSeconds,
            processUptimeSeconds: uptime,
            burnSatsPerDay: burn,
            idleFloorSatsPerDay: 0,
            patronRevenueSatsPerDay: patron,
            vendors: vendors,
            fetchedAt: fetchedAt
        )
    }

    /// `telemetry` must be an object. Missing, null, or a non-object is unsensed.
    private static func telemetryObject(in json: [String: Any]) -> [String: Any]? {
        guard let raw = json["telemetry"], !(raw is NSNull) else { return nil }
        return raw as? [String: Any]
    }

    private static func demandTotals(from raw: Any?) -> (minute: Int, hour: Int) {
        guard let map = raw as? [String: Any] else { return (0, 0) }
        var minute = 0
        var hour = 0
        for (_, value) in map {
            guard let row = value as? [String: Any] else { continue }
            minute += int(row["minute"]) ?? 0
            hour += int(row["hour"]) ?? 0
        }
        return (minute, hour)
    }

    /// Map per-tool minute/hour gauges onto a 0...1 surge score.
    private static func demandScore(minute: Int, hour: Int) -> Double {
        if hour > 0 {
            return min(1, Double(minute) * 60.0 / Double(hour))
        }
        if minute > 0 {
            return min(1, Double(minute) / 10.0)
        }
        return 0
    }

    private static func decodeVendors(_ telemetry: [String: Any]) -> [VendorBill] {
        var bills: [VendorBill] = []
        var seenHosts = Set<String>()
        if let http = dict(telemetry["http"]), let hosts = dict(http["hosts"]) {
            for host in hosts.keys.sorted() {
                guard !host.isEmpty, let row = dict(hosts[host]) else { continue }
                let count = int(row["count"]) ?? 0
                let duration = double(row["sum"]) ?? 0
                bills.append(VendorBill(
                    host: host,
                    name: host,
                    calls: count,
                    costSats: 0,
                    durationSeconds: duration
                ))
                seenHosts.insert(host.lowercased())
            }
        }
        // `llm_call.ask` records the provider on `llm.by_system` even when the
        // HTTP instrumentor missed the host. Map those systems onto the same
        // Layer 1 vendor list so an OpenRouter generation still draws an edge.
        if let llm = dict(telemetry["llm"]), let bySystem = dict(llm["by_system"]) {
            for system in bySystem.keys.sorted() {
                guard let host = llmVendorHost(forSystem: system) else { continue }
                if seenHosts.contains(host) { continue }
                let row = dict(bySystem[system]) ?? [:]
                let duration = dict(row["duration"]) ?? [:]
                bills.append(VendorBill(
                    host: host,
                    name: system,
                    calls: int(duration["count"]) ?? 0,
                    costSats: 0,
                    durationSeconds: double(duration["sum"]) ?? 0
                ))
                seenHosts.insert(host)
            }
        }
        return bills
    }

    /// Canonical Layer 1 host for an `llm.by_system` key.
    private static func llmVendorHost(forSystem system: String) -> String? {
        switch system.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "openrouter": return "openrouter.ai"
        case "anthropic": return "api.anthropic.com"
        case "": return nil
        default: return system.lowercased()
        }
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

    private static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let i = value as? Int { return i != 0 }
        if let s = value as? String {
            switch s.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }
}

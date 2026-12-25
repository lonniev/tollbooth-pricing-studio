import Foundation

/// Authority `network_vendor_spend` snapshot (`vendor_spend_version: 1`).
/// Decoding is defensive: unknown vendor IDs and missing optional fields
/// never fail the snapshot.
public struct VendorSpendSnapshot: Equatable, Sendable, Codable {
    public var success: Bool
    public var vendorSpendVersion: Int
    public var fetchedAt: String
    public var cached: Bool
    public var summary: VendorSpendSummary
    /// Keyed by vendor id. Unknown ids are kept so a newer Authority
    /// cannot break an older Studio build.
    public var vendors: [String: VendorSpendRow]

    public init(
        success: Bool = true,
        vendorSpendVersion: Int = 1,
        fetchedAt: String = "",
        cached: Bool = false,
        summary: VendorSpendSummary = VendorSpendSummary(),
        vendors: [String: VendorSpendRow] = [:]
    ) {
        self.success = success
        self.vendorSpendVersion = vendorSpendVersion
        self.fetchedAt = fetchedAt
        self.cached = cached
        self.summary = summary
        self.vendors = vendors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = try c.decodeIfPresent(Bool.self, forKey: .success) ?? true
        vendorSpendVersion = try c.decodeIfPresent(Int.self, forKey: .vendorSpendVersion) ?? 1
        fetchedAt = try c.decodeIfPresent(String.self, forKey: .fetchedAt) ?? ""
        cached = try c.decodeIfPresent(Bool.self, forKey: .cached) ?? false
        summary = (try? c.decodeIfPresent(VendorSpendSummary.self, forKey: .summary))
            ?? VendorSpendSummary()
        vendors = VendorSpendDecoder.decodeVendorMap(from: c, key: .vendors)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(success, forKey: .success)
        try c.encode(vendorSpendVersion, forKey: .vendorSpendVersion)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encode(cached, forKey: .cached)
        try c.encode(summary, forKey: .summary)
        try c.encode(vendors, forKey: .vendors)
    }

    enum CodingKeys: String, CodingKey {
        case success
        case vendorSpendVersion = "vendor_spend_version"
        case fetchedAt = "fetched_at"
        case cached
        case summary
        case vendors
    }

    /// Known Layer 2 vendors in Authority contract order.
    public var orderedVendors: [VendorSpendRow] {
        var rows: [VendorSpendRow] = VendorSpend.knownVendorIds.compactMap { id in
            vendors[id] ?? VendorSpendRow.placeholder(id: id)
        }
        let extras = vendors.keys
            .filter { !VendorSpend.knownVendorIds.contains($0) }
            .sorted()
        for id in extras {
            if let row = vendors[id] { rows.append(row) }
        }
        return rows
    }

    public func vendor(id: String) -> VendorSpendRow? {
        vendors[id]
    }

    /// Daily USD attributed to an operator across every vendor.
    public func attributedDailyUsd(slug: String?, displayName: String) -> Double {
        VendorSpend.attributedDailyUsd(
            vendors: Array(vendors.values),
            slug: slug,
            displayName: displayName
        )
    }

    /// Per-vendor attribution rows for one operator, highest spend first.
    public func attributionRows(slug: String?, displayName: String) -> [VendorOperatorSpend] {
        VendorSpend.attributionRows(
            vendors: Array(vendors.values),
            slug: slug,
            displayName: displayName
        )
    }
}

public struct VendorSpendSummary: Equatable, Sendable, Codable {
    public var dailyBurnUsd: Double
    public var idleFloorUsd: Double
    public var demandCostUsd: Double
    public var projected30dUsd: Double
    public var patronRevenueSats24h: Int
    /// Nil when BTCPay revenue is unavailable (unconfigured, error, or no FX).
    public var patronRevenueUsd24h: Double?
    public var configuredVendors: Int
    public var totalVendors: Int

    public init(
        dailyBurnUsd: Double = 0,
        idleFloorUsd: Double = 0,
        demandCostUsd: Double = 0,
        projected30dUsd: Double = 0,
        patronRevenueSats24h: Int = 0,
        patronRevenueUsd24h: Double? = nil,
        configuredVendors: Int = 0,
        totalVendors: Int = VendorSpend.knownVendorIds.count
    ) {
        self.dailyBurnUsd = dailyBurnUsd
        self.idleFloorUsd = idleFloorUsd
        self.demandCostUsd = demandCostUsd
        self.projected30dUsd = projected30dUsd
        self.patronRevenueSats24h = patronRevenueSats24h
        self.patronRevenueUsd24h = patronRevenueUsd24h
        self.configuredVendors = configuredVendors
        self.totalVendors = totalVendors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dailyBurnUsd = VendorSpendDecoder.double(c, .dailyBurnUsd) ?? 0
        idleFloorUsd = VendorSpendDecoder.double(c, .idleFloorUsd) ?? 0
        demandCostUsd = VendorSpendDecoder.double(c, .demandCostUsd) ?? 0
        projected30dUsd = VendorSpendDecoder.double(c, .projected30dUsd) ?? 0
        patronRevenueSats24h = VendorSpendDecoder.int(c, .patronRevenueSats24h) ?? 0
        patronRevenueUsd24h = VendorSpendDecoder.double(c, .patronRevenueUsd24h)
        configuredVendors = VendorSpendDecoder.int(c, .configuredVendors) ?? 0
        totalVendors = VendorSpendDecoder.int(c, .totalVendors) ?? VendorSpend.knownVendorIds.count
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(dailyBurnUsd, forKey: .dailyBurnUsd)
        try c.encode(idleFloorUsd, forKey: .idleFloorUsd)
        try c.encode(demandCostUsd, forKey: .demandCostUsd)
        try c.encode(projected30dUsd, forKey: .projected30dUsd)
        try c.encode(patronRevenueSats24h, forKey: .patronRevenueSats24h)
        try c.encodeIfPresent(patronRevenueUsd24h, forKey: .patronRevenueUsd24h)
        try c.encode(configuredVendors, forKey: .configuredVendors)
        try c.encode(totalVendors, forKey: .totalVendors)
    }

    enum CodingKeys: String, CodingKey {
        case dailyBurnUsd = "daily_burn_usd"
        case idleFloorUsd = "idle_floor_usd"
        case demandCostUsd = "demand_cost_usd"
        case projected30dUsd = "projected_30d_usd"
        case patronRevenueSats24h = "patron_revenue_sats_24h"
        case patronRevenueUsd24h = "patron_revenue_usd_24h"
        case configuredVendors = "configured_vendors"
        case totalVendors = "total_vendors"
    }

    /// Idle floor as a 0...1 share of daily burn. Zero when burn is 0.
    public var idleShareOfBurn: Double {
        FleetTelemetry.unitRatio(numerator: idleFloorUsd, denominator: dailyBurnUsd)
    }

    /// Layer 2 margin: BTCPay 24h USD minus daily burn. Nil when revenue is missing.
    public var netMarginUsd: Double? {
        guard let revenue = patronRevenueUsd24h else { return nil }
        return revenue - dailyBurnUsd
    }

    public var marginHealth: FleetMarginHealth {
        guard let margin = netMarginUsd else { return .flat }
        if margin > 0 { return .positive }
        if margin < 0 { return .negative }
        return .flat
    }
}

public struct VendorSpendRow: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var configured: Bool
    public var status: String
    public var error: String?
    public var fetchedAt: String
    public var dailyCostUsd: Double?
    public var idleFloorUsd: Double?
    public var demandCostUsd: Double?
    public var projected30dUsd: Double?
    public var estimated: Bool
    public var details: VendorSpendDetails
    public var byOperator: [String: Double]

    public init(
        id: String,
        name: String? = nil,
        configured: Bool = false,
        status: String = "not_configured",
        error: String? = nil,
        fetchedAt: String = "",
        dailyCostUsd: Double? = nil,
        idleFloorUsd: Double? = nil,
        demandCostUsd: Double? = nil,
        projected30dUsd: Double? = nil,
        estimated: Bool = false,
        details: VendorSpendDetails = VendorSpendDetails(),
        byOperator: [String: Double] = [:]
    ) {
        self.id = id
        self.name = name ?? VendorSpend.displayName(for: id)
        self.configured = configured
        self.status = status
        self.error = error
        self.fetchedAt = fetchedAt
        self.dailyCostUsd = dailyCostUsd
        self.idleFloorUsd = idleFloorUsd
        self.demandCostUsd = demandCostUsd
        self.projected30dUsd = projected30dUsd
        self.estimated = estimated
        self.details = details
        self.byOperator = byOperator
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let decodedName = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        name = decodedName.isEmpty ? VendorSpend.displayName(for: id) : decodedName
        configured = VendorSpendDecoder.bool(c, .configured) ?? false
        status = (try c.decodeIfPresent(String.self, forKey: .status) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if status.isEmpty {
            status = configured ? "ok" : "not_configured"
        }
        error = try c.decodeIfPresent(String.self, forKey: .error)
        fetchedAt = try c.decodeIfPresent(String.self, forKey: .fetchedAt) ?? ""
        dailyCostUsd = VendorSpendDecoder.double(c, .dailyCostUsd)
        idleFloorUsd = VendorSpendDecoder.double(c, .idleFloorUsd)
        demandCostUsd = VendorSpendDecoder.double(c, .demandCostUsd)
        projected30dUsd = VendorSpendDecoder.double(c, .projected30dUsd)
        estimated = VendorSpendDecoder.bool(c, .estimated) ?? false
        details = (try? c.decodeIfPresent(VendorSpendDetails.self, forKey: .details))
            ?? VendorSpendDetails()
        byOperator = VendorSpendDecoder.decodeByOperator(from: c, key: .byOperator)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(configured, forKey: .configured)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encodeIfPresent(dailyCostUsd, forKey: .dailyCostUsd)
        try c.encodeIfPresent(idleFloorUsd, forKey: .idleFloorUsd)
        try c.encodeIfPresent(demandCostUsd, forKey: .demandCostUsd)
        try c.encodeIfPresent(projected30dUsd, forKey: .projected30dUsd)
        try c.encode(estimated, forKey: .estimated)
        try c.encode(details, forKey: .details)
        try c.encode(byOperator, forKey: .byOperator)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, configured, status, error, estimated, details
        case fetchedAt = "fetched_at"
        case dailyCostUsd = "daily_cost_usd"
        case idleFloorUsd = "idle_floor_usd"
        case demandCostUsd = "demand_cost_usd"
        case projected30dUsd = "projected_30d_usd"
        case byOperator = "by_operator"
    }

    public var isOK: Bool { status == "ok" }
    public var isNotConfigured: Bool { status == "not_configured" || (!configured && status != "error") }
    public var isError: Bool { status == "error" }

    public var topologyId: String { VendorSpend.topologyId(for: id) }

    public static func placeholder(id: String) -> VendorSpendRow {
        VendorSpendRow(id: id, configured: false, status: "not_configured")
    }
}

/// Extra vendor metadata. Unknown keys are ignored so a newer Authority
/// payload cannot fail decoding.
public struct VendorSpendDetails: Equatable, Sendable, Codable {
    public var hint: String?
    public var settledSats24h: Int?
    public var patronRevenueUsd24h: Double?

    public init(
        hint: String? = nil,
        settledSats24h: Int? = nil,
        patronRevenueUsd24h: Double? = nil
    ) {
        self.hint = hint
        self.settledSats24h = settledSats24h
        self.patronRevenueUsd24h = patronRevenueUsd24h
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicCodingKey.self)
        hint = try? c.decodeIfPresent(String.self, forKey: DynamicCodingKey("hint"))
        if let sats = try? c.decodeIfPresent(Int.self, forKey: DynamicCodingKey("settled_sats_24h")) {
            settledSats24h = sats
        } else if let sats = try? c.decodeIfPresent(Double.self, forKey: DynamicCodingKey("settled_sats_24h")) {
            settledSats24h = Int(sats)
        } else {
            settledSats24h = nil
        }
        patronRevenueUsd24h = try? c.decodeIfPresent(Double.self, forKey: DynamicCodingKey("patron_revenue_usd_24h"))
        if patronRevenueUsd24h == nil,
           let asInt = try? c.decodeIfPresent(Int.self, forKey: DynamicCodingKey("patron_revenue_usd_24h")) {
            patronRevenueUsd24h = Double(asInt)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicCodingKey.self)
        try c.encodeIfPresent(hint, forKey: DynamicCodingKey("hint"))
        try c.encodeIfPresent(settledSats24h, forKey: DynamicCodingKey("settled_sats_24h"))
        try c.encodeIfPresent(patronRevenueUsd24h, forKey: DynamicCodingKey("patron_revenue_usd_24h"))
    }
}

public struct VendorOperatorSpend: Equatable, Sendable, Identifiable {
    public var id: String { "\(vendorId):\(operatorSlug)" }
    public var vendorId: String
    public var vendorName: String
    public var operatorSlug: String
    public var dailyUsd: Double

    public init(vendorId: String, vendorName: String, operatorSlug: String, dailyUsd: Double) {
        self.vendorId = vendorId
        self.vendorName = vendorName
        self.operatorSlug = operatorSlug
        self.dailyUsd = dailyUsd
    }
}

/// Child operator identity used when an Authority inspects spend by operator.
public struct OperatorSpendChild: Equatable, Sendable, Identifiable {
    public var id: String
    public var slug: String?
    public var displayName: String

    public init(id: String, slug: String? = nil, displayName: String) {
        self.id = id
        self.slug = slug
        self.displayName = displayName
    }
}

/// One child operator's slice of an Authority-billed vendor snapshot.
public struct OperatorAttributedSpend: Equatable, Sendable, Identifiable {
    public var id: String
    public var slug: String?
    public var displayName: String
    public var dailyUsd: Double
    public var vendors: [VendorOperatorSpend]

    public init(
        id: String,
        slug: String? = nil,
        displayName: String,
        dailyUsd: Double,
        vendors: [VendorOperatorSpend]
    ) {
        self.id = id
        self.slug = slug
        self.displayName = displayName
        self.dailyUsd = dailyUsd
        self.vendors = vendors
    }
}

/// Operator-side view of Authority-provided vendor resources.
/// `dailyUsd` is the operator's slice of the Authority bill, not a second charge.
public struct OperatorAuthorityConsumption: Equatable, Sendable {
    public var authorityName: String?
    public var dailyUsd: Double
    public var vendors: [VendorOperatorSpend]
    public var selfSensedCalls: Int
    public var neonQueries: Int
    public var llmTokens: Int
    public var selfSensedVendors: [VendorBill]

    public init(
        authorityName: String? = nil,
        dailyUsd: Double = 0,
        vendors: [VendorOperatorSpend] = [],
        selfSensedCalls: Int = 0,
        neonQueries: Int = 0,
        llmTokens: Int = 0,
        selfSensedVendors: [VendorBill] = []
    ) {
        self.authorityName = authorityName
        self.dailyUsd = dailyUsd
        self.vendors = vendors
        self.selfSensedCalls = selfSensedCalls
        self.neonQueries = neonQueries
        self.llmTokens = llmTokens
        self.selfSensedVendors = selfSensedVendors
    }
}

/// Compact Layer 2 numbers the Fleet Telemetry Bar can render.
public struct FleetSpendDisplay: Equatable, Sendable {
    public var usesLayer2: Bool
    public var burnText: String
    public var idleText: String
    public var projectionText: String
    public var patronText: String
    public var marginText: String
    public var idleShare: Double?
    public var marginHealth: FleetMarginHealth
    public var burnValue: Double
    public var patronValue: Double
    public var marginValue: Double

    public init(
        usesLayer2: Bool,
        burnText: String,
        idleText: String,
        projectionText: String,
        patronText: String,
        marginText: String,
        idleShare: Double?,
        marginHealth: FleetMarginHealth,
        burnValue: Double,
        patronValue: Double,
        marginValue: Double
    ) {
        self.usesLayer2 = usesLayer2
        self.burnText = burnText
        self.idleText = idleText
        self.projectionText = projectionText
        self.patronText = patronText
        self.marginText = marginText
        self.idleShare = idleShare
        self.marginHealth = marginHealth
        self.burnValue = burnValue
        self.patronValue = patronValue
        self.marginValue = marginValue
    }
}

public enum VendorSpend {
    public static let knownVendorIds: [String] = [
        "horizon", "neon", "cloudflare", "openrouter", "anthropic", "modal", "btcpay",
    ]

    public static let knownVendorNames: [String: String] = [
        "horizon": "Prefect Horizon",
        "neon": "Neon",
        "cloudflare": "Cloudflare",
        "openrouter": "OpenRouter",
        "anthropic": "Anthropic",
        "modal": "Modal",
        "btcpay": "BTCPay Server",
    ]

    public static func displayName(for id: String) -> String {
        knownVendorNames[id] ?? id
    }

    public static func topologyId(for vendorId: String) -> String {
        VendorEdgeFilter.vendorId(forHost: vendorId)
    }

    public static func vendorId(fromTopologyId id: String) -> String? {
        guard id.hasPrefix("vendor:") else { return nil }
        return String(id.dropFirst("vendor:".count))
    }

    /// Authority slug: lowercase, non-alphanumeric collapsed to `-`.
    public static func normalizeOperatorSlug(_ name: String) -> String {
        let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var slug = ""
        var lastWasDash = false
        for scalar in lowered.unicodeScalars {
            let isAlphaNum = (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
            if isAlphaNum {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !slug.isEmpty {
                slug.append("-")
                lastWasDash = true
            }
        }
        if slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "unnamed" : slug
    }

    public static func candidateSlugs(slug: String?, displayName: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in [slug, displayName] {
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let normalized = normalizeOperatorSlug(raw)
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    public static func slugMatches(_ attributionKey: String, candidates: [String]) -> Bool {
        let key = normalizeOperatorSlug(attributionKey)
        for candidate in candidates {
            if key == candidate { return true }
            if key.hasPrefix(candidate + "-") { return true }
            if candidate.hasPrefix(key + "-") { return true }
        }
        return false
    }

    public static func attributedDailyUsd(
        vendors: [VendorSpendRow],
        slug: String?,
        displayName: String
    ) -> Double {
        attributionRows(vendors: vendors, slug: slug, displayName: displayName)
            .reduce(0) { $0 + $1.dailyUsd }
    }

    /// Authority perspective: each child operator's attributed daily USD
    /// across Authority-billed vendors, highest spend first, then name.
    public static func operatorSpendBreakdown(
        operators: [OperatorSpendChild],
        snapshot: VendorSpendSnapshot
    ) -> [OperatorAttributedSpend] {
        let vendors = Array(snapshot.vendors.values)
        let rows = operators.map { child in
            let vendorRows = attributionRows(
                vendors: vendors,
                slug: child.slug,
                displayName: child.displayName
            )
            return OperatorAttributedSpend(
                id: child.id,
                slug: child.slug,
                displayName: child.displayName,
                dailyUsd: vendorRows.reduce(0) { $0 + $1.dailyUsd },
                vendors: vendorRows
            )
        }
        return rows.sorted {
            if $0.dailyUsd != $1.dailyUsd { return $0.dailyUsd > $1.dailyUsd }
            let nameOrder = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return $0.id < $1.id
        }
    }

    /// Operator perspective: this operator's slice of Authority-billed
    /// vendors plus self-sensed usage. Fleet totals stay on `summary`.
    public static func operatorAuthorityConsumption(
        authorityName: String?,
        slug: String?,
        displayName: String,
        snapshot: VendorSpendSnapshot?,
        vitals: NodeVitals?
    ) -> OperatorAuthorityConsumption {
        let vendors: [VendorOperatorSpend]
        if let snapshot {
            vendors = snapshot.attributionRows(slug: slug, displayName: displayName)
        } else {
            vendors = []
        }
        let sensed = vitals?.vendors ?? []
        return OperatorAuthorityConsumption(
            authorityName: authorityName,
            dailyUsd: vendors.reduce(0) { $0 + $1.dailyUsd },
            vendors: vendors,
            selfSensedCalls: sensed.reduce(0) { $0 + $1.calls },
            neonQueries: vitals?.neonQueries ?? 0,
            llmTokens: vitals?.llmTokens ?? 0,
            selfSensedVendors: sensed
        )
    }

    /// Layer 2 fleet burn is the Authority `summary` only. Operator slices
    /// are already inside that total and must not be added again.
    public static func fleetLayer2BurnUsd(_ snapshot: VendorSpendSnapshot) -> Double {
        snapshot.summary.dailyBurnUsd
    }

    public static func attributedOperatorSpendTotal(_ rows: [OperatorAttributedSpend]) -> Double {
        rows.reduce(0) { $0 + $1.dailyUsd }
    }

    public static func attributionRows(
        vendors: [VendorSpendRow],
        slug: String?,
        displayName: String
    ) -> [VendorOperatorSpend] {
        let candidates = candidateSlugs(slug: slug, displayName: displayName)
        guard !candidates.isEmpty else { return [] }
        var rows: [VendorOperatorSpend] = []
        for vendor in vendors where vendor.isOK {
            for (key, usd) in vendor.byOperator where slugMatches(key, candidates: candidates) {
                rows.append(VendorOperatorSpend(
                    vendorId: vendor.id,
                    vendorName: vendor.name,
                    operatorSlug: key,
                    dailyUsd: usd
                ))
            }
        }
        return rows.sorted {
            if $0.dailyUsd != $1.dailyUsd { return $0.dailyUsd > $1.dailyUsd }
            return $0.id < $1.id
        }
    }

    /// Layer 2 vendor-spend edges for Topology. `operatorIdsBySlug` maps a
    /// normalized slug (and display-name slug) onto the canvas node id.
    public static func vendorEdges(
        snapshot: VendorSpendSnapshot,
        operatorIdsBySlug: [String: String]
    ) -> [VendorEdge] {
        var edges: [VendorEdge] = []
        for vendor in snapshot.vendors.values where vendor.isOK {
            for (key, usd) in vendor.byOperator {
                guard let operatorId = resolveOperatorId(attributionKey: key, operatorIdsBySlug: operatorIdsBySlug) else {
                    continue
                }
                edges.append(VendorEdge(
                    operatorId: operatorId,
                    vendorId: vendor.topologyId,
                    costSats: usd
                ))
            }
        }
        return edges
    }

    public static func resolveOperatorId(
        attributionKey: String,
        operatorIdsBySlug: [String: String]
    ) -> String? {
        let key = normalizeOperatorSlug(attributionKey)
        if let exact = operatorIdsBySlug[key] { return exact }
        for (slug, id) in operatorIdsBySlug {
            if key.hasPrefix(slug + "-") || slug.hasPrefix(key + "-") {
                return id
            }
        }
        return nil
    }

    public static func formatUSD(_ value: Double) -> String {
        let absValue = abs(value)
        let sign = value < 0 ? "-" : ""
        if absValue >= 1000 {
            return String(format: "%@$%.1fk", sign, absValue / 1000)
        }
        // Compact bar labels: keep cents under $100, whole dollars from $100.
        if absValue >= 100 {
            return String(format: "%@$%.0f", sign, absValue)
        }
        return String(format: "%@$%.2f", sign, absValue)
    }

    /// Prefer Layer 2 USD when a vendor-spend snapshot is present.
    public static func barDisplay(
        layer1: FleetTelemetrySnapshot,
        layer2: VendorSpendSnapshot?
    ) -> FleetSpendDisplay {
        guard let layer2 else {
            return FleetSpendDisplay(
                usesLayer2: false,
                burnText: FleetTelemetry.formatSats(layer1.burnSatsPerDay),
                idleText: FleetTelemetry.formatSats(layer1.idleFloorSatsPerDay),
                projectionText: FleetTelemetry.formatSats(layer1.projected30DaySats),
                patronText: FleetTelemetry.formatSats(layer1.patronRevenueSatsPerDay),
                marginText: FleetTelemetry.formatSats(layer1.netMarginSatsPerDay),
                idleShare: layer1.burnSatsPerDay > 0 ? layer1.idleShareOfBurn : nil,
                marginHealth: layer1.marginHealth,
                burnValue: layer1.burnSatsPerDay,
                patronValue: layer1.patronRevenueSatsPerDay,
                marginValue: layer1.netMarginSatsPerDay
            )
        }
        let summary = layer2.summary
        let idleShare = summary.dailyBurnUsd > 0 ? summary.idleShareOfBurn : nil
        if let revenue = summary.patronRevenueUsd24h, let margin = summary.netMarginUsd {
            return FleetSpendDisplay(
                usesLayer2: true,
                burnText: formatUSD(summary.dailyBurnUsd),
                idleText: formatUSD(summary.idleFloorUsd),
                projectionText: formatUSD(summary.projected30dUsd),
                patronText: formatUSD(revenue),
                marginText: formatUSD(margin),
                idleShare: idleShare,
                marginHealth: summary.marginHealth,
                burnValue: summary.dailyBurnUsd,
                patronValue: revenue,
                marginValue: margin
            )
        }
        return FleetSpendDisplay(
            usesLayer2: true,
            burnText: formatUSD(summary.dailyBurnUsd),
            idleText: formatUSD(summary.idleFloorUsd),
            projectionText: formatUSD(summary.projected30dUsd),
            patronText: "—",
            marginText: "—",
            idleShare: idleShare,
            marginHealth: .flat,
            burnValue: summary.dailyBurnUsd,
            patronValue: 0,
            marginValue: 0
        )
    }
}

public enum VendorSpendDecoder {
    /// Decode a `network_vendor_spend` JSON object. Invalid JSON yields nil;
    /// a partial object still produces a snapshot.
    public static func decode(data: Data) -> VendorSpendSnapshot? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return try? JSONDecoder().decode(VendorSpendSnapshot.self, from: data)
        }
        // Unwrap `{"result": {...}}` before Codable. A wrapped payload still
        // "succeeds" JSONDecoder because every snapshot field has a default,
        // which would drop summary and vendors.
        if json["result"] is [String: Any]
            || json["vendors"] != nil
            || json["summary"] != nil
            || json["vendor_spend_version"] != nil {
            return decode(json: json)
        }
        if let snapshot = try? JSONDecoder().decode(VendorSpendSnapshot.self, from: data) {
            return snapshot
        }
        return decode(json: json)
    }

    public static func decode(json: [String: Any]) -> VendorSpendSnapshot {
        let payload: [String: Any]
        if let result = json["result"] as? [String: Any] {
            payload = result
        } else {
            payload = json
        }
        let summaryJSON = payload["summary"] as? [String: Any] ?? [:]
        var vendors: [String: VendorSpendRow] = [:]
        if let map = payload["vendors"] as? [String: Any] {
            for (key, value) in map {
                guard let rowJSON = value as? [String: Any] else { continue }
                var row = decodeRow(rowJSON, fallbackId: key)
                if row.id.isEmpty { row.id = key.lowercased() }
                vendors[row.id.isEmpty ? key.lowercased() : row.id] = row
            }
        } else if let list = payload["vendors"] as? [[String: Any]] {
            for rowJSON in list {
                let row = decodeRow(rowJSON, fallbackId: "")
                if !row.id.isEmpty { vendors[row.id] = row }
            }
        }
        return VendorSpendSnapshot(
            success: bool(payload["success"]) ?? true,
            vendorSpendVersion: int(payload["vendor_spend_version"]) ?? 1,
            fetchedAt: string(payload["fetched_at"]) ?? "",
            cached: bool(payload["cached"]) ?? false,
            summary: decodeSummary(summaryJSON),
            vendors: vendors
        )
    }

    static func decodeVendorMap<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        key: K
    ) -> [String: VendorSpendRow] {
        if let map = try? container.decodeIfPresent([String: VendorSpendRow].self, forKey: key) {
            return map ?? [:]
        }
        // A single malformed vendor must not drop the rest of the map.
        guard let raw = try? container.decodeIfPresent([String: VendorSpendRowBox].self, forKey: key) else {
            return [:]
        }
        var vendors: [String: VendorSpendRow] = [:]
        for (id, box) in raw ?? [:] {
            if var row = box.row {
                if row.id.isEmpty { row.id = id.lowercased() }
                vendors[row.id] = row
            }
        }
        return vendors
    }

    static func decodeByOperator<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        key: K
    ) -> [String: Double] {
        if let map = try? container.decodeIfPresent([String: Double].self, forKey: key) {
            return map ?? [:]
        }
        if let map = try? container.decodeIfPresent([String: Int].self, forKey: key) {
            return (map ?? [:]).mapValues { Double($0) }
        }
        return [:]
    }

    static func decodeSummary(_ json: [String: Any]) -> VendorSpendSummary {
        VendorSpendSummary(
            dailyBurnUsd: double(json["daily_burn_usd"]) ?? 0,
            idleFloorUsd: double(json["idle_floor_usd"]) ?? 0,
            demandCostUsd: double(json["demand_cost_usd"]) ?? 0,
            projected30dUsd: double(json["projected_30d_usd"]) ?? 0,
            patronRevenueSats24h: int(json["patron_revenue_sats_24h"]) ?? 0,
            patronRevenueUsd24h: double(json["patron_revenue_usd_24h"]),
            configuredVendors: int(json["configured_vendors"]) ?? 0,
            totalVendors: int(json["total_vendors"]) ?? VendorSpend.knownVendorIds.count
        )
    }

    static func decodeRow(_ json: [String: Any], fallbackId: String) -> VendorSpendRow {
        let id = (string(json["id"]) ?? fallbackId).lowercased()
        let detailsJSON = json["details"] as? [String: Any] ?? [:]
        var byOperator: [String: Double] = [:]
        if let map = json["by_operator"] as? [String: Any] {
            for (key, value) in map {
                if let usd = double(value) {
                    byOperator[key] = usd
                }
            }
        }
        let configured = bool(json["configured"]) ?? false
        var status = string(json["status"]) ?? ""
        if status.isEmpty { status = configured ? "ok" : "not_configured" }
        return VendorSpendRow(
            id: id,
            name: string(json["name"]),
            configured: configured,
            status: status,
            error: string(json["error"]),
            fetchedAt: string(json["fetched_at"]) ?? "",
            dailyCostUsd: double(json["daily_cost_usd"]),
            idleFloorUsd: double(json["idle_floor_usd"]),
            demandCostUsd: double(json["demand_cost_usd"]),
            projected30dUsd: double(json["projected_30d_usd"]),
            estimated: bool(json["estimated"]) ?? false,
            details: VendorSpendDetails(
                hint: string(detailsJSON["hint"]),
                settledSats24h: int(detailsJSON["settled_sats_24h"]),
                patronRevenueUsd24h: double(detailsJSON["patron_revenue_usd_24h"])
            ),
            byOperator: byOperator
        )
    }

    static func double<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) { return Double(value) }
        return nil
    }

    static func int<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return Int(value) }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) { return Int(value) }
        return nil
    }

    static func bool<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Bool? {
        if let value = try? container.decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let i = value as? Int { return i != 0 }
        return nil
    }
}

/// Swallow a single malformed vendor row instead of failing the map.
private struct VendorSpendRowBox: Decodable {
    var row: VendorSpendRow?
    init(from decoder: Decoder) throws {
        row = try? VendorSpendRow(from: decoder)
    }
}

struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

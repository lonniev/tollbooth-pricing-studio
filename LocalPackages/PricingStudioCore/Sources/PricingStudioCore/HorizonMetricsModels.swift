import Foundation

// MARK: - Pagination

/// Cursor metadata returned by Horizon list endpoints.
public struct HorizonPageMeta: Equatable, Sendable, Codable {
    public var nextCursor: String?
    public var limit: Int
    public var olderCursor: String?
    public var newerCursor: String?

    public init(
        nextCursor: String? = nil,
        limit: Int = 0,
        olderCursor: String? = nil,
        newerCursor: String? = nil
    ) {
        self.nextCursor = nextCursor
        self.limit = limit
        self.olderCursor = olderCursor
        self.newerCursor = newerCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? 0
        olderCursor = try c.decodeIfPresent(String.self, forKey: .olderCursor)
        newerCursor = try c.decodeIfPresent(String.self, forKey: .newerCursor)
    }

    enum CodingKeys: String, CodingKey {
        case nextCursor, limit, olderCursor, newerCursor
    }
}

/// One page of Horizon list results.
public struct HorizonPage<Item: Equatable & Sendable & Codable>: Equatable, Sendable, Codable {
    public var items: [Item]
    public var meta: HorizonPageMeta

    public init(items: [Item], meta: HorizonPageMeta = HorizonPageMeta()) {
        self.items = items
        self.meta = meta
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        meta = try c.decodeIfPresent(HorizonPageMeta.self, forKey: .meta) ?? HorizonPageMeta()
    }

    enum CodingKeys: String, CodingKey {
        case items, meta
    }
}

// MARK: - Organizations, projects, targets

public struct HorizonOrganization: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var slug: String

    public init(id: String, name: String, slug: String) {
        self.id = id
        self.name = name
        self.slug = slug
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
    }

    enum CodingKeys: String, CodingKey {
        case id, name, slug
    }
}

public struct HorizonProject: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var organizationId: String
    public var kind: String
    public var authMode: String
    public var slug: String
    public var name: String
    public var summary: String
    public var updatedAt: Date?

    public init(
        id: String,
        organizationId: String,
        kind: String,
        authMode: String,
        slug: String,
        name: String,
        summary: String = "",
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.organizationId = organizationId
        self.kind = kind
        self.authMode = authMode
        self.slug = slug
        self.name = name
        self.summary = summary
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        organizationId = try c.decodeIfPresent(String.self, forKey: .organizationId) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        authMode = try c.decodeIfPresent(String.self, forKey: .authMode) ?? ""
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        updatedAt = HorizonDateDecoding.decodeIfPresent(c, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(organizationId, forKey: .organizationId)
        try c.encode(kind, forKey: .kind)
        try c.encode(authMode, forKey: .authMode)
        try c.encode(slug, forKey: .slug)
        try c.encode(name, forKey: .name)
        try c.encode(summary, forKey: .summary)
        try HorizonDateDecoding.encodeIfPresent(updatedAt, to: &c, forKey: .updatedAt)
    }

    enum CodingKeys: String, CodingKey {
        case id, organizationId, kind, authMode, slug, name, summary, updatedAt
    }
}

public struct HorizonTarget: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var projectId: String
    public var slug: String
    public var environment: String?
    public var lifecycle: String
    public var servingSlug: String
    public var servingUrl: String
    public var currentDeploymentId: String?
    public var updatedAt: Date?

    public init(
        id: String,
        projectId: String,
        slug: String,
        environment: String? = nil,
        lifecycle: String = "persistent",
        servingSlug: String = "",
        servingUrl: String = "",
        currentDeploymentId: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.slug = slug
        self.environment = environment
        self.lifecycle = lifecycle
        self.servingSlug = servingSlug
        self.servingUrl = servingUrl
        self.currentDeploymentId = currentDeploymentId
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId) ?? ""
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        environment = try c.decodeIfPresent(String.self, forKey: .environment)
        lifecycle = try c.decodeIfPresent(String.self, forKey: .lifecycle) ?? ""
        servingSlug = try c.decodeIfPresent(String.self, forKey: .servingSlug) ?? ""
        servingUrl = try c.decodeIfPresent(String.self, forKey: .servingUrl) ?? ""
        currentDeploymentId = try c.decodeIfPresent(String.self, forKey: .currentDeploymentId)
        updatedAt = HorizonDateDecoding.decodeIfPresent(c, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(projectId, forKey: .projectId)
        try c.encode(slug, forKey: .slug)
        try c.encodeIfPresent(environment, forKey: .environment)
        try c.encode(lifecycle, forKey: .lifecycle)
        try c.encode(servingSlug, forKey: .servingSlug)
        try c.encode(servingUrl, forKey: .servingUrl)
        try c.encodeIfPresent(currentDeploymentId, forKey: .currentDeploymentId)
        try HorizonDateDecoding.encodeIfPresent(updatedAt, to: &c, forKey: .updatedAt)
    }

    enum CodingKeys: String, CodingKey {
        case id, projectId, slug, environment, lifecycle, servingSlug, servingUrl
        case currentDeploymentId, updatedAt
    }

    public var isProduction: Bool {
        environment?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "production"
    }
}

// MARK: - Deployments and logs

public struct HorizonDeployment: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var projectId: String
    public var targetId: String
    public var versionId: String
    public var status: String
    public var error: String?
    public var createdAt: Date?
    public var startedAt: Date?
    public var finishedAt: Date?

    public init(
        id: String,
        projectId: String,
        targetId: String,
        versionId: String,
        status: String,
        error: String? = nil,
        createdAt: Date? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.targetId = targetId
        self.versionId = versionId
        self.status = status
        self.error = error
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId) ?? ""
        targetId = try c.decodeIfPresent(String.self, forKey: .targetId) ?? ""
        versionId = try c.decodeIfPresent(String.self, forKey: .versionId) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error)
        createdAt = HorizonDateDecoding.decodeIfPresent(c, forKey: .createdAt)
        startedAt = HorizonDateDecoding.decodeIfPresent(c, forKey: .startedAt)
        finishedAt = HorizonDateDecoding.decodeIfPresent(c, forKey: .finishedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(projectId, forKey: .projectId)
        try c.encode(targetId, forKey: .targetId)
        try c.encode(versionId, forKey: .versionId)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(error, forKey: .error)
        try HorizonDateDecoding.encodeIfPresent(createdAt, to: &c, forKey: .createdAt)
        try HorizonDateDecoding.encodeIfPresent(startedAt, to: &c, forKey: .startedAt)
        try HorizonDateDecoding.encodeIfPresent(finishedAt, to: &c, forKey: .finishedAt)
    }

    enum CodingKeys: String, CodingKey {
        case id, projectId, targetId, versionId, status, error
        case createdAt, startedAt, finishedAt
    }
}

public struct HorizonDeploymentLogEntry: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var timestamp: Date?
    public var message: String

    public init(id: String, timestamp: Date? = nil, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        timestamp = HorizonDateDecoding.decodeIfPresent(c, forKey: .timestamp)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try HorizonDateDecoding.encodeIfPresent(timestamp, to: &c, forKey: .timestamp)
        try c.encode(message, forKey: .message)
    }

    enum CodingKeys: String, CodingKey {
        case id, timestamp, message
    }
}

// MARK: - Usage and log volume

public struct HorizonUsageSummary: Equatable, Sendable, Codable {
    public var calls: Int
    public var uniqueActors: Int
    public var errorRate: Double
    public var p95Ms: Double

    public init(calls: Int = 0, uniqueActors: Int = 0, errorRate: Double = 0, p95Ms: Double = 0) {
        self.calls = calls
        self.uniqueActors = uniqueActors
        self.errorRate = errorRate
        self.p95Ms = p95Ms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        calls = try c.decodeIfPresent(Int.self, forKey: .calls) ?? 0
        uniqueActors = try c.decodeIfPresent(Int.self, forKey: .uniqueActors) ?? 0
        errorRate = try c.decodeIfPresent(Double.self, forKey: .errorRate) ?? 0
        p95Ms = try c.decodeIfPresent(Double.self, forKey: .p95Ms) ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case calls, uniqueActors, errorRate, p95Ms
    }
}

public struct HorizonToolUsage: Equatable, Sendable, Codable, Identifiable {
    public var id: String { "\(kind):\(name)" }
    public var name: String
    public var kind: String
    public var calls: Int
    public var errorRate: Double
    public var p95Ms: Double

    public init(
        name: String,
        kind: String = "tool",
        calls: Int = 0,
        errorRate: Double = 0,
        p95Ms: Double = 0
    ) {
        self.name = name
        self.kind = kind
        self.calls = calls
        self.errorRate = errorRate
        self.p95Ms = p95Ms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "tool"
        calls = try c.decodeIfPresent(Int.self, forKey: .calls) ?? 0
        errorRate = try c.decodeIfPresent(Double.self, forKey: .errorRate) ?? 0
        p95Ms = try c.decodeIfPresent(Double.self, forKey: .p95Ms) ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case name, kind, calls, errorRate, p95Ms
    }
}

public struct HorizonToolUsageList: Equatable, Sendable, Codable {
    public var items: [HorizonToolUsage]

    public init(items: [HorizonToolUsage] = []) {
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([HorizonToolUsage].self, forKey: .items) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case items
    }
}

public struct HorizonLogVolumeBucket: Equatable, Sendable, Codable, Identifiable {
    public var id: String {
        let stamp = start.map { HorizonISO8601.string(from: $0) } ?? "unknown"
        return "\(stamp)-\(requestCount)-\(errorCount)"
    }
    public var start: Date?
    public var requestCount: Int
    public var errorCount: Int

    public init(start: Date? = nil, requestCount: Int = 0, errorCount: Int = 0) {
        self.start = start
        self.requestCount = requestCount
        self.errorCount = errorCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = HorizonDateDecoding.decodeIfPresent(c, forKey: .start)
        requestCount = try c.decodeIfPresent(Int.self, forKey: .requestCount) ?? 0
        errorCount = try c.decodeIfPresent(Int.self, forKey: .errorCount) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try HorizonDateDecoding.encodeIfPresent(start, to: &c, forKey: .start)
        try c.encode(requestCount, forKey: .requestCount)
        try c.encode(errorCount, forKey: .errorCount)
    }

    enum CodingKeys: String, CodingKey {
        case start, requestCount, errorCount
    }
}

public struct HorizonLogVolume: Equatable, Sendable, Codable {
    public var buckets: [HorizonLogVolumeBucket]
    public var bucketSeconds: Int

    public init(buckets: [HorizonLogVolumeBucket] = [], bucketSeconds: Int = 0) {
        self.buckets = buckets
        self.bucketSeconds = bucketSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buckets = try c.decodeIfPresent([HorizonLogVolumeBucket].self, forKey: .buckets) ?? []
        bucketSeconds = try c.decodeIfPresent(Int.self, forKey: .bucketSeconds) ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case buckets, bucketSeconds
    }
}

// MARK: - Billing

public struct HorizonSubscription: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var organizationId: String
    public var billingPlan: String
    public var currentPeriodStart: Date?
    public var currentPeriodEnd: Date?

    public init(
        id: String,
        organizationId: String,
        billingPlan: String,
        currentPeriodStart: Date? = nil,
        currentPeriodEnd: Date? = nil
    ) {
        self.id = id
        self.organizationId = organizationId
        self.billingPlan = billingPlan
        self.currentPeriodStart = currentPeriodStart
        self.currentPeriodEnd = currentPeriodEnd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        organizationId = try c.decodeIfPresent(String.self, forKey: .organizationId) ?? ""
        billingPlan = try c.decodeIfPresent(String.self, forKey: .billingPlan) ?? ""
        currentPeriodStart = HorizonDateDecoding.decodeIfPresent(c, forKey: .currentPeriodStart)
        currentPeriodEnd = HorizonDateDecoding.decodeIfPresent(c, forKey: .currentPeriodEnd)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(organizationId, forKey: .organizationId)
        try c.encode(billingPlan, forKey: .billingPlan)
        try HorizonDateDecoding.encodeIfPresent(currentPeriodStart, to: &c, forKey: .currentPeriodStart)
        try HorizonDateDecoding.encodeIfPresent(currentPeriodEnd, to: &c, forKey: .currentPeriodEnd)
    }

    enum CodingKeys: String, CodingKey {
        case id, organizationId, billingPlan, currentPeriodStart, currentPeriodEnd
    }
}

public struct HorizonInvoiceLineItem: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var amount: String
    public var name: String
    public var quantity: Double

    public init(id: String, amount: String = "", name: String = "", quantity: Double = 0) {
        self.id = id
        self.amount = amount
        self.name = name
        self.quantity = quantity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        if let text = (try? c.decodeIfPresent(String.self, forKey: .amount)) ?? nil {
            amount = text
        } else if let number = (try? c.decodeIfPresent(Double.self, forKey: .amount)) ?? nil {
            amount = String(number)
        } else {
            amount = ""
        }
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        quantity = try c.decodeIfPresent(Double.self, forKey: .quantity) ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case id, amount, name, quantity
    }
}

public struct HorizonInvoice: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var amountDue: String
    public var status: String
    public var dueDate: Date?
    public var targetDate: Date?
    public var billingPeriodStart: Date?
    public var billingPeriodEnd: Date?
    public var lineItems: [HorizonInvoiceLineItem]

    public init(
        id: String,
        amountDue: String = "",
        status: String = "",
        dueDate: Date? = nil,
        targetDate: Date? = nil,
        billingPeriodStart: Date? = nil,
        billingPeriodEnd: Date? = nil,
        lineItems: [HorizonInvoiceLineItem] = []
    ) {
        self.id = id
        self.amountDue = amountDue
        self.status = status
        self.dueDate = dueDate
        self.targetDate = targetDate
        self.billingPeriodStart = billingPeriodStart
        self.billingPeriodEnd = billingPeriodEnd
        self.lineItems = lineItems
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        if let text = (try? c.decodeIfPresent(String.self, forKey: .amountDue)) ?? nil {
            amountDue = text
        } else if let number = (try? c.decodeIfPresent(Double.self, forKey: .amountDue)) ?? nil {
            amountDue = String(number)
        } else {
            amountDue = ""
        }
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        dueDate = HorizonDateDecoding.decodeIfPresent(c, forKey: .dueDate)
        targetDate = HorizonDateDecoding.decodeIfPresent(c, forKey: .targetDate)
        billingPeriodStart = HorizonDateDecoding.decodeIfPresent(c, forKey: .billingPeriodStart)
        billingPeriodEnd = HorizonDateDecoding.decodeIfPresent(c, forKey: .billingPeriodEnd)
        lineItems = try c.decodeIfPresent([HorizonInvoiceLineItem].self, forKey: .lineItems) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(amountDue, forKey: .amountDue)
        try c.encode(status, forKey: .status)
        try HorizonDateDecoding.encodeIfPresent(dueDate, to: &c, forKey: .dueDate)
        try HorizonDateDecoding.encodeIfPresent(targetDate, to: &c, forKey: .targetDate)
        try HorizonDateDecoding.encodeIfPresent(billingPeriodStart, to: &c, forKey: .billingPeriodStart)
        try HorizonDateDecoding.encodeIfPresent(billingPeriodEnd, to: &c, forKey: .billingPeriodEnd)
        try c.encode(lineItems, forKey: .lineItems)
    }

    enum CodingKeys: String, CodingKey {
        case id, amountDue, status, dueDate, targetDate
        case billingPeriodStart, billingPeriodEnd, lineItems
    }
}

// MARK: - Snapshot

/// Time window used for usage and log-volume reads.
public struct HorizonMetricsWindow: Equatable, Sendable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public static func lastHours(_ hours: Double, now: Date = Date()) -> HorizonMetricsWindow {
        HorizonMetricsWindow(start: now.addingTimeInterval(-hours * 3600), end: now)
    }

    public static func lastDays(_ days: Double, now: Date = Date()) -> HorizonMetricsWindow {
        lastHours(days * 24, now: now)
    }
}

/// One cohesive observability snapshot for an operator's Horizon target.
public struct HorizonTargetSnapshot: Equatable, Sendable {
    public var organizationId: String
    public var project: HorizonProject?
    public var target: HorizonTarget
    public var latestDeployment: HorizonDeployment?
    public var usage: HorizonUsageSummary?
    public var topTools: [HorizonToolUsage]
    public var logVolume: HorizonLogVolume?
    public var fetchedAt: Date
    public var usageError: String?
    public var toolsError: String?
    public var logVolumeError: String?
    public var deploymentError: String?

    public init(
        organizationId: String,
        project: HorizonProject? = nil,
        target: HorizonTarget,
        latestDeployment: HorizonDeployment? = nil,
        usage: HorizonUsageSummary? = nil,
        topTools: [HorizonToolUsage] = [],
        logVolume: HorizonLogVolume? = nil,
        fetchedAt: Date = Date(),
        usageError: String? = nil,
        toolsError: String? = nil,
        logVolumeError: String? = nil,
        deploymentError: String? = nil
    ) {
        self.organizationId = organizationId
        self.project = project
        self.target = target
        self.latestDeployment = latestDeployment
        self.usage = usage
        self.topTools = topTools
        self.logVolume = logVolume
        self.fetchedAt = fetchedAt
        self.usageError = usageError
        self.toolsError = toolsError
        self.logVolumeError = logVolumeError
        self.deploymentError = deploymentError
    }

    public var hasPartialFailure: Bool {
        usageError != nil || toolsError != nil || logVolumeError != nil || deploymentError != nil
    }
}

/// Project + target pair resolved from an operator MCP endpoint.
public struct HorizonResolvedTarget: Equatable, Sendable {
    public var organizationId: String
    public var project: HorizonProject
    public var target: HorizonTarget

    public init(organizationId: String, project: HorizonProject, target: HorizonTarget) {
        self.organizationId = organizationId
        self.project = project
        self.target = target
    }
}

// MARK: - Dates

enum HorizonDateDecoding {
    static func decodeIfPresent<K: CodingKey>(
        _ container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> Date? {
        guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else {
            return nil
        }
        return parse(raw)
    }

    static func encodeIfPresent<K: CodingKey>(
        _ date: Date?,
        to container: inout KeyedEncodingContainer<K>,
        forKey key: K
    ) throws {
        guard let date else { return }
        try container.encode(HorizonISO8601.string(from: date), forKey: key)
    }

    static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = fractionalFormatter().date(from: trimmed) { return date }
        if let date = internetFormatter().date(from: trimmed) { return date }
        // Horizon sometimes emits offsets without a colon (`+0000`).
        let padded = trimmed.replacingOccurrences(
            of: #"([+-]\d{2})(\d{2})$"#,
            with: "$1:$2",
            options: .regularExpression
        )
        if padded != trimmed {
            if let date = fractionalFormatter().date(from: padded) { return date }
            if let date = internetFormatter().date(from: padded) { return date }
        }
        return nil
    }

    private static func internetFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }

    private static func fractionalFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}

enum HorizonISO8601 {
    static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

enum HorizonJSON {
    static let decoder = JSONDecoder()
    static let encoder = JSONEncoder()
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One HTTP round trip. Tests inject a fake; the app uses `URLSession`.
public protocol HorizonHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHorizonTransport: HorizonHTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HorizonMetricsError.networkError("The Horizon response was not HTTP.")
        }
        return (data, http)
    }
}

/// HTTPS client for Prefect Horizon / FastMCP Gateway `/api/v0`.
///
/// Every call sends `Authorization: Bearer <key>`. The key is never logged
/// and never copied into an error description.
public struct HorizonMetricsClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://horizon.prefect.io/api/v0")!

    public let baseURL: URL
    public let transport: any HorizonHTTPTransport
    private let apiKey: String

    public init(
        apiKey: String,
        baseURL: URL = HorizonMetricsClient.defaultBaseURL,
        transport: any HorizonHTTPTransport = URLSessionHorizonTransport()
    ) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HorizonMetricsError.missingApiKey
        }
        self.apiKey = trimmed
        self.baseURL = baseURL
        self.transport = transport
    }

    // MARK: - Catalog

    public func listOrganizations(
        slug: String? = nil,
        cursor: String? = nil,
        limit: Int? = nil
    ) async throws -> HorizonPage<HorizonOrganization> {
        var query: [String: String] = [:]
        if let slug, !slug.isEmpty { query["slug"] = slug }
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        if let limit { query["limit"] = String(limit) }
        return try await get(path: "/me/organizations", query: query)
    }

    public func listProjects(
        organizationId: String,
        cursor: String? = nil,
        limit: Int? = nil
    ) async throws -> HorizonPage<HorizonProject> {
        var query: [String: String] = [:]
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        if let limit { query["limit"] = String(limit) }
        return try await get(
            path: "/organizations/\(organizationId)/projects",
            query: query
        )
    }

    public func listTargets(
        organizationId: String,
        projectId: String,
        cursor: String? = nil,
        limit: Int? = nil
    ) async throws -> HorizonPage<HorizonTarget> {
        var query: [String: String] = [:]
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        if let limit { query["limit"] = String(limit) }
        return try await get(
            path: "/organizations/\(organizationId)/projects/\(projectId)/targets",
            query: query
        )
    }

    public func listDeployments(
        organizationId: String,
        projectId: String,
        targetId: String? = nil,
        cursor: String? = nil,
        limit: Int? = nil
    ) async throws -> HorizonPage<HorizonDeployment> {
        var query: [String: String] = [:]
        if let targetId, !targetId.isEmpty { query["targetId"] = targetId }
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        if let limit { query["limit"] = String(limit) }
        return try await get(
            path: "/organizations/\(organizationId)/projects/\(projectId)/deployments",
            query: query
        )
    }

    public func listDeploymentLogs(
        organizationId: String,
        projectId: String,
        deploymentId: String,
        cursor: String? = nil,
        limit: Int? = nil,
        direction: String? = nil
    ) async throws -> HorizonPage<HorizonDeploymentLogEntry> {
        var query: [String: String] = [:]
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        if let limit { query["limit"] = String(limit) }
        if let direction, !direction.isEmpty { query["direction"] = direction }
        return try await get(
            path: "/organizations/\(organizationId)/projects/\(projectId)/deployments/\(deploymentId)/logs",
            query: query
        )
    }

    // MARK: - Usage, logs, billing

    public func fetchUsageSummary(
        organizationId: String,
        projectId: String,
        targetId: String,
        start: Date,
        end: Date? = nil
    ) async throws -> HorizonUsageSummary {
        var query = ["start": HorizonISO8601.string(from: start)]
        if let end { query["end"] = HorizonISO8601.string(from: end) }
        return try await get(
            path: "/organizations/\(organizationId)/projects/\(projectId)/targets/\(targetId)/usage/summary",
            query: query
        )
    }

    public func fetchToolUsage(
        organizationId: String,
        projectId: String,
        targetId: String,
        start: Date,
        end: Date? = nil
    ) async throws -> [HorizonToolUsage] {
        var query = ["start": HorizonISO8601.string(from: start)]
        if let end { query["end"] = HorizonISO8601.string(from: end) }
        let list: HorizonToolUsageList = try await get(
            path: "/organizations/\(organizationId)/projects/\(projectId)/targets/\(targetId)/usage/tools",
            query: query
        )
        return list.items
    }

    public func fetchLogVolume(
        organizationId: String,
        projectId: String,
        targetId: String,
        startDate: Date,
        endDate: Date
    ) async throws -> HorizonLogVolume {
        let query = [
            "startDate": HorizonISO8601.string(from: startDate),
            "endDate": HorizonISO8601.string(from: endDate),
        ]
        return try await get(
            path: "/organizations/\(organizationId)/projects/\(projectId)/targets/\(targetId)/logs/volume",
            query: query
        )
    }

    public func fetchCurrentSubscription(organizationId: String) async throws -> HorizonSubscription {
        try await get(path: "/organizations/\(organizationId)/subscriptions/current")
    }

    public func fetchUpcomingInvoice(organizationId: String) async throws -> HorizonInvoice {
        try await get(path: "/organizations/\(organizationId)/invoices/upcoming")
    }

    // MARK: - Discovery and snapshot

    /// Load every organization, project, and target once. Topology matching
    /// then happens locally with `HorizonTopology` / `HorizonTargetResolver`.
    public func loadCatalog() async throws -> HorizonCatalog {
        let organizations = try await listAllOrganizations()
        var projectsByOrganizationId: [String: [HorizonProject]] = [:]
        var targetsByProjectId: [String: [HorizonTarget]] = [:]
        for organization in organizations {
            let projects = try await listAllProjects(organizationId: organization.id)
            projectsByOrganizationId[organization.id] = projects
            for project in projects {
                targetsByProjectId[project.id] = try await listAllTargets(
                    organizationId: organization.id,
                    projectId: project.id
                )
            }
        }
        return HorizonCatalog(
            organizations: organizations,
            projectsByOrganizationId: projectsByOrganizationId,
            targetsByProjectId: targetsByProjectId
        )
    }

    /// Walk every organization (or one named org), list projects and targets,
    /// and match `endpointURL` with `HorizonTargetResolver`.
    public func resolveTarget(
        endpointURL: String,
        organizationId: String? = nil
    ) async throws -> HorizonResolvedTarget? {
        if let organizationId, !organizationId.isEmpty {
            let projects = try await listAllProjects(organizationId: organizationId)
            var targetsByProjectId: [String: [HorizonTarget]] = [:]
            for project in projects {
                targetsByProjectId[project.id] = try await listAllTargets(
                    organizationId: organizationId,
                    projectId: project.id
                )
            }
            if let match = HorizonTargetResolver.resolve(
                endpointURL: endpointURL,
                projects: projects,
                targetsByProjectId: targetsByProjectId
            ) {
                return HorizonResolvedTarget(
                    organizationId: organizationId,
                    project: match.project,
                    target: match.target
                )
            }
            return nil
        }
        let catalog = try await loadCatalog()
        return HorizonTopology.resolve(endpointURL: endpointURL, catalog: catalog)
    }

    /// Fetch usage, tools, log volume, and the latest deployment together.
    /// A single failed read is recorded on the snapshot; the rest still return.
    public func fetchSnapshot(
        organizationId: String,
        projectId: String,
        targetId: String,
        window: HorizonMetricsWindow,
        project: HorizonProject? = nil,
        target: HorizonTarget? = nil
    ) async throws -> HorizonTargetSnapshot {
        let resolvedTarget: HorizonTarget
        if let target {
            resolvedTarget = target
        } else {
            let page = try await listTargets(organizationId: organizationId, projectId: projectId, limit: 100)
            guard let found = page.items.first(where: { $0.id == targetId }) else {
                throw HorizonMetricsError.notFound
            }
            resolvedTarget = found
        }

        async let usageResult = capture {
            try await fetchUsageSummary(
                organizationId: organizationId,
                projectId: projectId,
                targetId: targetId,
                start: window.start,
                end: window.end
            )
        }
        async let toolsResult = capture {
            try await fetchToolUsage(
                organizationId: organizationId,
                projectId: projectId,
                targetId: targetId,
                start: window.start,
                end: window.end
            )
        }
        async let volumeResult = capture {
            try await fetchLogVolume(
                organizationId: organizationId,
                projectId: projectId,
                targetId: targetId,
                startDate: window.start,
                endDate: window.end
            )
        }
        async let deploymentResult = capture {
            try await latestDeployment(
                organizationId: organizationId,
                projectId: projectId,
                target: resolvedTarget
            )
        }

        let usage = await usageResult
        let tools = await toolsResult
        let volume = await volumeResult
        let deployment = await deploymentResult

        return HorizonTargetSnapshot(
            organizationId: organizationId,
            project: project,
            target: resolvedTarget,
            latestDeployment: deployment.value ?? nil,
            usage: usage.value,
            topTools: tools.value ?? [],
            logVolume: volume.value,
            fetchedAt: Date(),
            usageError: usage.error,
            toolsError: tools.error,
            logVolumeError: volume.error,
            deploymentError: deployment.error
        )
    }

    public func listAllOrganizations() async throws -> [HorizonOrganization] {
        try await paginate { cursor in
            try await listOrganizations(cursor: cursor, limit: 100)
        }
    }

    public func listAllProjects(organizationId: String) async throws -> [HorizonProject] {
        try await paginate { cursor in
            try await listProjects(organizationId: organizationId, cursor: cursor, limit: 100)
        }
    }

    public func listAllTargets(organizationId: String, projectId: String) async throws -> [HorizonTarget] {
        try await paginate { cursor in
            try await listTargets(
                organizationId: organizationId,
                projectId: projectId,
                cursor: cursor,
                limit: 100
            )
        }
    }

    // MARK: - Request builder

    func makeRequest(path: String, query: [String: String] = [:]) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw HorizonMetricsError.networkError("Horizon base URL is invalid.")
        }
        let basePath = components.path.hasSuffix("/")
            ? String(components.path.dropLast())
            : components.path
        let suffix = path.hasPrefix("/") ? path : "/\(path)"
        components.path = basePath + suffix
        if !query.isEmpty {
            components.queryItems = query.keys.sorted().map { key in
                URLQueryItem(name: key, value: query[key])
            }
        }
        guard let url = components.url else {
            throw HorizonMetricsError.networkError("Horizon request URL could not be built.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - Internals

    private func latestDeployment(
        organizationId: String,
        projectId: String,
        target: HorizonTarget
    ) async throws -> HorizonDeployment? {
        let page = try await listDeployments(
            organizationId: organizationId,
            projectId: projectId,
            targetId: target.id,
            limit: 25
        )
        if let currentId = target.currentDeploymentId,
           let current = page.items.first(where: { $0.id == currentId }) {
            return current
        }
        return page.items.max { lhs, rhs in
            (lhs.createdAt ?? .distantPast) < (rhs.createdAt ?? .distantPast)
        } ?? page.items.first
    }

    private func get<T: Decodable>(path: String, query: [String: String] = [:]) async throws -> T {
        let request = try makeRequest(path: path, query: query)
        let data = try await perform(request)
        do {
            return try HorizonJSON.decoder.decode(T.self, from: data)
        } catch {
            throw HorizonMetricsError.decodingError
        }
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let error as HorizonMetricsError {
            throw redact(error)
        } catch is CancellationError {
            throw HorizonMetricsError.networkError("The Horizon request was cancelled.")
        } catch {
            throw HorizonMetricsError.networkError(
                HorizonMetricsErrorCopy.redactSecrets(error.localizedDescription, apiKey: apiKey)
            )
        }
        try throwIfNeeded(status: response.statusCode, data: data)
        return data
    }

    private func throwIfNeeded(status: Int, data: Data) throws {
        guard !(200..<300).contains(status) else { return }
        let raw = extractMessage(from: data)
        let redacted = HorizonMetricsErrorCopy.redactSecrets(raw, apiKey: apiKey)
        switch status {
        case 401:
            throw HorizonMetricsError.unauthorized
        case 403:
            throw HorizonMetricsError.forbidden
        case 404:
            throw HorizonMetricsError.notFound
        case 429:
            throw HorizonMetricsError.rateLimited
        default:
            throw HorizonMetricsError.httpError(statusCode: status, message: redacted)
        }
    }

    private func extractMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let message = json["message"] as? String, !message.isEmpty { return message }
            if let error = json["error"] as? String, !error.isEmpty { return error }
            if let detail = json["detail"] as? String, !detail.isEmpty { return detail }
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func redact(_ error: HorizonMetricsError) -> HorizonMetricsError {
        switch error {
        case .httpError(let status, let message):
            return .httpError(
                statusCode: status,
                message: HorizonMetricsErrorCopy.redactSecrets(message, apiKey: apiKey)
            )
        case .networkError(let message):
            return .networkError(HorizonMetricsErrorCopy.redactSecrets(message, apiKey: apiKey))
        default:
            return error
        }
    }

    private func paginate<Item>(
        _ fetch: (String?) async throws -> HorizonPage<Item>
    ) async throws -> [Item] {
        var items: [Item] = []
        var cursor: String? = nil
        var hops = 0
        repeat {
            let page = try await fetch(cursor)
            items.append(contentsOf: page.items)
            let next = page.meta.nextCursor?.trimmingCharacters(in: .whitespacesAndNewlines)
            cursor = (next?.isEmpty == false) ? next : nil
            hops += 1
        } while cursor != nil && hops < 50
        return items
    }

    private func capture<T: Sendable>(
        _ work: @Sendable () async throws -> T
    ) async -> (value: T?, error: String?) {
        do {
            return (try await work(), nil)
        } catch {
            return (nil, HorizonMetricsErrorCopy.display(error))
        }
    }
}

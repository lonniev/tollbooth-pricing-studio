import XCTest
@testable import PricingStudioCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class HorizonMetricsClientTests: XCTestCase {

    private let apiKey = "fmcp_test_secret_key_123"

    func testMissingApiKeyThrowsWithoutCallingTransport() async {
        XCTAssertThrowsError(try HorizonMetricsClient(apiKey: "   ")) { error in
            XCTAssertEqual(error as? HorizonMetricsError, .missingApiKey)
        }
    }

    func testListOrganizationsSendsBearerHeader() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/me/organizations",
            json: #"{"items":[{"id":"org-1","name":"DPYC","slug":"dpyc"}],"meta":{"nextCursor":null,"limit":25}}"#
        )
        let client = try makeClient(transport)
        let page = try await client.listOrganizations()
        XCTAssertEqual(page.items[0].slug, "dpyc")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(apiKey)")
        XCTAssertEqual(request.url?.path, "/api/v0/me/organizations")
        XCTAssertFalse(request.url?.absoluteString.contains(apiKey) ?? true)
    }

    func testUsageSummaryEncodesStartAndOptionalEnd() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/usage/summary",
            json: #"{"calls":1,"uniqueActors":1,"errorRate":0,"p95Ms":12}"#
        )
        let start = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        let end = Date(timeIntervalSince1970: 1_767_312_000)
        _ = try await makeClient(transport).fetchUsageSummary(
            organizationId: "org-1",
            projectId: "p1",
            targetId: "t1",
            start: start,
            end: end
        )
        let url = try XCTUnwrap(transport.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["start"], "2026-01-01T00:00:00Z")
        XCTAssertEqual(query["end"], "2026-01-02T00:00:00Z")
    }

    func testLogVolumeEncodesStartDateAndEndDate() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/logs/volume",
            json: #"{"buckets":[],"bucketSeconds":3600}"#
        )
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        let end = Date(timeIntervalSince1970: 1_767_312_000)
        _ = try await makeClient(transport).fetchLogVolume(
            organizationId: "org-1",
            projectId: "p1",
            targetId: "t1",
            startDate: start,
            endDate: end
        )
        let url = try XCTUnwrap(transport.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["startDate"], "2026-01-01T00:00:00Z")
        XCTAssertEqual(query["endDate"], "2026-01-02T00:00:00Z")
        XCTAssertNil(query["start"])
    }

    func testDeploymentsPassTargetIdQuery() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/deployments",
            json: #"{"items":[],"meta":{"nextCursor":null,"limit":25}}"#
        )
        _ = try await makeClient(transport).listDeployments(
            organizationId: "org-1",
            projectId: "p1",
            targetId: "t1",
            limit: 10
        )
        let url = try XCTUnwrap(transport.requests.first?.url)
        XCTAssertTrue(url.absoluteString.contains("targetId=t1"))
        XCTAssertTrue(url.path.hasSuffix("/projects/p1/deployments"))
    }

    func testHTTPStatusClassification() async throws {
        try await assertStatus(401, equals: .unauthorized)
        try await assertStatus(403, equals: .forbidden)
        try await assertStatus(404, equals: .notFound)
        try await assertStatus(429, equals: .rateLimited)
        do {
            try await assertStatus(500, equals: .httpError(statusCode: 500, message: "boom"))
            XCTFail("expected httpError")
        } catch let error as HorizonMetricsError {
            guard case .httpError(let status, let message) = error else {
                return XCTFail("expected httpError, got \(error)")
            }
            XCTAssertEqual(status, 500)
            XCTAssertEqual(message, "boom")
        }
    }

    func testAPIKeyIsRedactedFromHTTPErrorAndDescription() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/me/organizations",
            status: 500,
            json: "{\"message\":\"upstream rejected \(apiKey)\"}"
        )
        do {
            _ = try await makeClient(transport).listOrganizations()
            XCTFail("expected failure")
        } catch let error as HorizonMetricsError {
            let description = error.localizedDescription
            XCTAssertFalse(description.contains(apiKey), description)
            XCTAssertFalse(String(describing: error).contains(apiKey))
            if case .httpError(_, let message) = error {
                XCTAssertFalse(message.contains(apiKey), message)
                XCTAssertTrue(message.contains("[redacted]"), message)
            } else {
                XCTFail("expected httpError, got \(error)")
            }
        }
    }

    func testNetworkErrorRedactsApiKey() async throws {
        let transport = MockHorizonTransport()
        transport.thrown = NSError(
            domain: "test",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "failed with \(apiKey)"]
        )
        do {
            _ = try await makeClient(transport).listOrganizations()
            XCTFail("expected failure")
        } catch let error as HorizonMetricsError {
            XCTAssertFalse(error.localizedDescription.contains(apiKey))
            guard case .networkError(let message) = error else {
                return XCTFail("expected networkError, got \(error)")
            }
            XCTAssertFalse(message.contains(apiKey), message)
        }
    }

    func testDecodingErrorOnMalformedJSON() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(pathSuffix: "/me/organizations", json: "not-json")
        do {
            _ = try await makeClient(transport).listOrganizations()
            XCTFail("expected decodingError")
        } catch {
            XCTAssertEqual(error as? HorizonMetricsError, .decodingError)
        }
    }

    func testFetchSnapshotAggregatesConcurrentReads() async throws {
        let transport = snapshotTransport()
        let window = HorizonMetricsWindow(
            start: Date(timeIntervalSince1970: 1_767_225_600),
            end: Date(timeIntervalSince1970: 1_767_312_000)
        )
        let target = HorizonTarget(
            id: "t1",
            projectId: "p1",
            slug: "production",
            environment: "production",
            servingSlug: "goodearth",
            servingUrl: "https://goodearth.fastmcp.app",
            currentDeploymentId: "d1"
        )
        let snapshot = try await makeClient(transport).fetchSnapshot(
            organizationId: "org-1",
            projectId: "p1",
            targetId: "t1",
            window: window,
            target: target
        )
        XCTAssertEqual(snapshot.usage?.calls, 11)
        XCTAssertEqual(snapshot.topTools.map(\.name), ["check_price"])
        XCTAssertEqual(snapshot.logVolume?.buckets.count, 1)
        XCTAssertEqual(snapshot.latestDeployment?.id, "d1")
        XCTAssertFalse(snapshot.hasPartialFailure)
        XCTAssertEqual(transport.requests.count, 4)
    }

    func testFetchSnapshotKeepsSuccessfulReadsWhenOneFails() async throws {
        let transport = snapshotTransport()
        transport.replace(
            pathSuffix: "/usage/summary",
            status: 500,
            json: #"{"message":"summary down"}"#
        )
        let window = HorizonMetricsWindow.lastHours(24, now: Date(timeIntervalSince1970: 1_767_312_000))
        let target = HorizonTarget(
            id: "t1",
            projectId: "p1",
            slug: "production",
            environment: "production",
            servingSlug: "goodearth",
            servingUrl: "https://goodearth.fastmcp.app",
            currentDeploymentId: "d1"
        )
        let snapshot = try await makeClient(transport).fetchSnapshot(
            organizationId: "org-1",
            projectId: "p1",
            targetId: "t1",
            window: window,
            target: target
        )
        XCTAssertNil(snapshot.usage)
        XCTAssertNotNil(snapshot.usageError)
        XCTAssertEqual(snapshot.topTools.map(\.name), ["check_price"])
        XCTAssertEqual(snapshot.latestDeployment?.status, "succeeded")
        XCTAssertTrue(snapshot.hasPartialFailure)
        XCTAssertFalse(snapshot.usageError?.contains(apiKey) ?? true)
    }

    func testFetchCurrentSubscriptionAndUpcomingInvoiceHitBillingPaths() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/subscriptions/current",
            json: #"{"id":"sub-1","organizationId":"org-1","billingPlan":"PRO","currentPeriodStart":"2026-12-01T00:00:00Z","currentPeriodEnd":"2027-01-01T00:00:00Z"}"#
        )
        transport.enqueue(
            pathSuffix: "/invoices/upcoming",
            json: #"{"id":"inv-1","amountDue":"12.50","status":"draft","dueDate":"2027-01-01T00:00:00Z","lineItems":[]}"#
        )
        let client = try makeClient(transport)
        let subscription = try await client.fetchCurrentSubscription(organizationId: "org-1")
        let invoice = try await client.fetchUpcomingInvoice(organizationId: "org-1")
        XCTAssertEqual(subscription.billingPlan, "PRO")
        XCTAssertEqual(invoice.amountDue, "12.50")
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v0/organizations/org-1/subscriptions/current")
        XCTAssertEqual(transport.requests[1].url?.path, "/api/v0/organizations/org-1/invoices/upcoming")
    }

    func testBillingForbiddenAndNotFoundStayTyped() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(pathSuffix: "/subscriptions/current", status: 403, json: #"{"message":"no billing"}"#)
        do {
            _ = try await makeClient(transport).fetchCurrentSubscription(organizationId: "org-1")
            XCTFail("expected forbidden")
        } catch {
            XCTAssertEqual(error as? HorizonMetricsError, .forbidden)
            XCTAssertEqual(
                HorizonMetricsErrorCopy.billingDisplay(error),
                HorizonMetricsErrorCopy.billingForbidden
            )
        }

        let missing = MockHorizonTransport()
        missing.enqueue(pathSuffix: "/invoices/upcoming", status: 404, json: #"{"error":"none"}"#)
        do {
            _ = try await makeClient(missing).fetchUpcomingInvoice(organizationId: "org-1")
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? HorizonMetricsError, .notFound)
            XCTAssertEqual(
                HorizonMetricsErrorCopy.billingDisplay(error, invoice: true),
                HorizonMetricsErrorCopy.invoiceNotFound
            )
        }
    }

    func testResolveTargetWalksOrganizationsProjectsAndTargets() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/me/organizations",
            json: #"{"items":[{"id":"org-1","name":"DPYC","slug":"dpyc"}],"meta":{"nextCursor":null,"limit":100}}"#
        )
        transport.enqueue(
            pathSuffix: "/organizations/org-1/projects",
            json: #"{"items":[{"id":"p1","organizationId":"org-1","kind":"hosted","authMode":"fastmcp-cloud","slug":"goodearth","name":"Good Earth","summary":""}],"meta":{"nextCursor":null,"limit":100}}"#
        )
        transport.enqueue(
            pathSuffix: "/projects/p1/targets",
            json: #"{"items":[{"id":"t1","projectId":"p1","slug":"production","environment":"production","lifecycle":"persistent","servingSlug":"goodearth","servingUrl":"https://goodearth.fastmcp.app","currentDeploymentId":"d1"}],"meta":{"nextCursor":null,"limit":100}}"#
        )
        let resolved = try await makeClient(transport).resolveTarget(
            endpointURL: "https://goodearth.fastmcp.app/mcp"
        )
        XCTAssertEqual(resolved?.organizationId, "org-1")
        XCTAssertEqual(resolved?.target.id, "t1")
        XCTAssertEqual(resolved?.project.slug, "goodearth")
    }

    func testLoadCatalogWalksOrganizationsProjectsAndTargetsOnce() async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/me/organizations",
            json: #"{"items":[{"id":"org-1","name":"DPYC","slug":"dpyc"}],"meta":{"nextCursor":null,"limit":100}}"#
        )
        transport.enqueue(
            pathSuffix: "/organizations/org-1/projects",
            json: #"{"items":[{"id":"p1","organizationId":"org-1","kind":"hosted","authMode":"fastmcp-cloud","slug":"goodearth","name":"Good Earth","summary":""},{"id":"p2","organizationId":"org-1","kind":"hosted","authMode":"fastmcp-cloud","slug":"excalibur","name":"eXcalibur","summary":""}],"meta":{"nextCursor":null,"limit":100}}"#
        )
        transport.enqueue(
            pathSuffix: "/projects/p1/targets",
            json: #"{"items":[{"id":"t1","projectId":"p1","slug":"production","environment":"production","lifecycle":"persistent","servingSlug":"goodearth","servingUrl":"https://goodearth.fastmcp.app","currentDeploymentId":"d1"}],"meta":{"nextCursor":null,"limit":100}}"#
        )
        transport.enqueue(
            pathSuffix: "/projects/p2/targets",
            json: #"{"items":[{"id":"t2","projectId":"p2","slug":"production","environment":"production","lifecycle":"persistent","servingSlug":"excalibur","servingUrl":"https://excalibur.fastmcp.app","currentDeploymentId":"d2"}],"meta":{"nextCursor":null,"limit":100}}"#
        )

        let catalog = try await makeClient(transport).loadCatalog()
        XCTAssertEqual(catalog.organizations.map(\.slug), ["dpyc"])
        XCTAssertEqual(catalog.projectCount, 2)
        XCTAssertEqual(catalog.targetCount, 2)
        XCTAssertEqual(transport.requests.count, 4)

        let matches = HorizonTopology.matches(
            operators: [
                HorizonTopologyOperator(id: "npub-ge", endpointURL: "https://goodearth.fastmcp.app/mcp"),
                HorizonTopologyOperator(id: "npub-ex", endpointURL: "https://excalibur.fastmcp.app/mcp"),
            ],
            catalog: catalog
        )
        XCTAssertEqual(matches.map(\.operatorId), ["npub-ex", "npub-ge"])
        XCTAssertEqual(transport.requests.count, 4)
    }

    // MARK: - Helpers

    private func makeClient(_ transport: MockHorizonTransport) throws -> HorizonMetricsClient {
        try HorizonMetricsClient(
            apiKey: apiKey,
            baseURL: URL(string: "https://horizon.test/api/v0")!,
            transport: transport
        )
    }

    private func assertStatus(_ status: Int, equals expected: HorizonMetricsError) async throws {
        let transport = MockHorizonTransport()
        transport.enqueue(pathSuffix: "/me/organizations", status: status, json: #"{"message":"boom"}"#)
        do {
            _ = try await makeClient(transport).listOrganizations()
            XCTFail("expected \(expected)")
        } catch {
            if status == 500 { throw error }
            XCTAssertEqual(error as? HorizonMetricsError, expected)
        }
    }

    private func snapshotTransport() -> MockHorizonTransport {
        let transport = MockHorizonTransport()
        transport.enqueue(
            pathSuffix: "/usage/summary",
            json: #"{"calls":11,"uniqueActors":3,"errorRate":0.1,"p95Ms":250}"#
        )
        transport.enqueue(
            pathSuffix: "/usage/tools",
            json: #"{"items":[{"name":"check_price","kind":"tool","calls":8,"errorRate":0,"p95Ms":40}]}"#
        )
        transport.enqueue(
            pathSuffix: "/logs/volume",
            json: #"{"buckets":[{"start":"2026-01-01T00:00:00Z","requestCount":11,"errorCount":1}],"bucketSeconds":3600}"#
        )
        transport.enqueue(
            pathSuffix: "/deployments",
            json: #"{"items":[{"id":"d1","projectId":"p1","targetId":"t1","versionId":"v1","status":"succeeded","error":null,"createdAt":"2026-01-01T00:00:00Z","startedAt":"2026-01-01T00:00:01Z","finishedAt":"2026-01-01T00:01:00Z"}],"meta":{"nextCursor":null,"limit":25}}"#
        )
        return transport
    }
}

final class MockHorizonTransport: HorizonHTTPTransport, @unchecked Sendable {
    struct Stub {
        var pathSuffix: String
        var status: Int
        var body: Data
    }

    private let queue = DispatchQueue(label: "MockHorizonTransport")
    private var stubs: [Stub] = []
    private var recorded: [URLRequest] = []
    var thrown: Error?

    var requests: [URLRequest] {
        queue.sync { recorded }
    }

    func enqueue(pathSuffix: String, status: Int = 200, json: String) {
        queue.sync {
            stubs.append(Stub(pathSuffix: pathSuffix, status: status, body: Data(json.utf8)))
        }
    }

    func replace(pathSuffix: String, status: Int = 200, json: String) {
        queue.sync {
            stubs.removeAll { $0.pathSuffix == pathSuffix }
            stubs.append(Stub(pathSuffix: pathSuffix, status: status, body: Data(json.utf8)))
        }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let snapshot: (Error?, Stub?, String) = queue.sync {
            recorded.append(request)
            let path = request.url?.path ?? ""
            let index = stubs.firstIndex {
                path.hasSuffix($0.pathSuffix) || (request.url?.absoluteString.contains($0.pathSuffix) ?? false)
            }
            let stub = index.map { stubs.remove(at: $0) }
            return (thrown, stub, path)
        }
        if let thrown = snapshot.0 { throw thrown }
        let url = request.url ?? URL(string: "https://horizon.test")!
        guard let stub = snapshot.1 else {
            let http = HTTPURLResponse(url: url, statusCode: 599, httpVersion: nil, headerFields: nil)!
            return (Data("missing stub for \(snapshot.2)".utf8), http)
        }
        let http = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: nil, headerFields: nil)!
        return (stub.body, http)
    }
}

import XCTest
@testable import PricingStudioCore

final class HorizonMetricsDecodingTests: XCTestCase {

    func testOrganizationsPageDecodesMetaAndNullableCursor() throws {
        let json = """
        {"items":[{"id":"org-1","name":"DPYC","slug":"dpyc","workosOrgId":"w","orbCustomerId":"o","stripeCustomerId":"s"}],
         "meta":{"nextCursor":null,"limit":25}}
        """
        let page = try decode(HorizonPage<HorizonOrganization>.self, json)
        XCTAssertEqual(page.items.map(\.slug), ["dpyc"])
        XCTAssertEqual(page.items[0].name, "DPYC")
        XCTAssertNil(page.meta.nextCursor)
        XCTAssertEqual(page.meta.limit, 25)
    }

    func testProjectsDecodeNullableUpdatedAtAndISO8601Fractional() throws {
        let json = """
        {"items":[
          {"id":"p1","organizationId":"org-1","kind":"hosted","authMode":"fastmcp-cloud","slug":"goodearth","name":"Good Earth","summary":"Climate","updatedAt":"2026-12-04T00:00:00Z"},
          {"id":"p2","organizationId":"org-1","kind":"hosted","authMode":"passthrough","slug":"cypher","name":"Cypher","summary":"","updatedAt":"2026-12-04T00:00:00.123Z"},
          {"id":"p3","organizationId":"org-1","kind":"external","authMode":"passthrough","slug":"ext","name":"Ext","summary":"","updatedAt":null}
        ],"meta":{"nextCursor":"abc","limit":100}}
        """
        let page = try decode(HorizonPage<HorizonProject>.self, json)
        XCTAssertEqual(page.items.count, 3)
        XCTAssertEqual(page.meta.nextCursor, "abc")
        XCTAssertNotNil(page.items[0].updatedAt)
        XCTAssertNotNil(page.items[1].updatedAt)
        XCTAssertNil(page.items[2].updatedAt)
        XCTAssertEqual(page.items[1].updatedAt!.timeIntervalSince(page.items[0].updatedAt!), 0.123, accuracy: 0.002)
    }

    func testTargetsDecodeNullableEnvironmentAndDeployment() throws {
        let json = """
        {"items":[{
          "id":"t1","projectId":"p1","slug":"production","environment":"production",
          "lifecycle":"persistent","servingSlug":"goodearth","servingUrl":"https://goodearth.fastmcp.app",
          "currentDeploymentId":null,"updatedAt":"2026-12-04T12:00:00Z"
        },{
          "id":"t2","projectId":"p1","slug":"staging","environment":null,
          "lifecycle":"ephemeral","servingSlug":"goodearth-staging","servingUrl":"https://goodearth-staging.fastmcp.app",
          "currentDeploymentId":"d1","updatedAt":null
        }],"meta":{"nextCursor":null,"limit":100}}
        """
        let page = try decode(HorizonPage<HorizonTarget>.self, json)
        XCTAssertEqual(page.items[0].environment, "production")
        XCTAssertTrue(page.items[0].isProduction)
        XCTAssertNil(page.items[0].currentDeploymentId)
        XCTAssertNil(page.items[1].environment)
        XCTAssertEqual(page.items[1].currentDeploymentId, "d1")
        XCTAssertNil(page.items[1].updatedAt)
    }

    func testDeploymentsDecodeNullableErrorAndTimestamps() throws {
        let json = """
        {"items":[{
          "id":"d1","projectId":"p1","targetId":"t1","versionId":"v1","status":"succeeded",
          "error":null,"createdAt":"2026-12-01T00:00:00Z","startedAt":"2026-12-01T00:00:01.500Z","finishedAt":"2026-12-01T00:01:00Z"
        },{
          "id":"d2","projectId":"p1","targetId":"t1","versionId":"v2","status":"failed",
          "error":"build failed","createdAt":null,"startedAt":null,"finishedAt":null
        }],"meta":{"nextCursor":null,"limit":25}}
        """
        let page = try decode(HorizonPage<HorizonDeployment>.self, json)
        XCTAssertNil(page.items[0].error)
        XCTAssertEqual(page.items[1].error, "build failed")
        XCTAssertNotNil(page.items[0].startedAt)
        XCTAssertNil(page.items[1].createdAt)
    }

    func testDeploymentLogsDecodeOlderNewerCursors() throws {
        let json = """
        {"items":[{"id":"log-1","timestamp":"2026-12-04T00:00:00.250Z","message":"ready"}],
         "meta":{"nextCursor":null,"limit":100,"olderCursor":"old","newerCursor":null}}
        """
        let page = try decode(HorizonPage<HorizonDeploymentLogEntry>.self, json)
        XCTAssertEqual(page.items[0].message, "ready")
        XCTAssertNotNil(page.items[0].timestamp)
        XCTAssertEqual(page.meta.olderCursor, "old")
        XCTAssertNil(page.meta.newerCursor)
    }

    func testUsageSummaryAndToolsDecode() throws {
        let summary = try decode(
            HorizonUsageSummary.self,
            #"{"calls":42,"uniqueActors":7,"errorRate":0.025,"p95Ms":180.5}"#
        )
        XCTAssertEqual(summary.calls, 42)
        XCTAssertEqual(summary.uniqueActors, 7)
        XCTAssertEqual(summary.errorRate, 0.025, accuracy: 0.0001)
        XCTAssertEqual(summary.p95Ms, 180.5, accuracy: 0.0001)

        let tools = try decode(
            HorizonToolUsageList.self,
            #"{"items":[{"name":"check_price","kind":"tool","calls":9,"errorRate":0,"p95Ms":40}]}"#
        )
        XCTAssertEqual(tools.items[0].name, "check_price")
        XCTAssertEqual(tools.items[0].kind, "tool")
    }

    func testLogVolumeDecodesBuckets() throws {
        let volume = try decode(
            HorizonLogVolume.self,
            #"{"buckets":[{"start":"2026-12-04T00:00:00Z","requestCount":10,"errorCount":1}],"bucketSeconds":3600}"#
        )
        XCTAssertEqual(volume.bucketSeconds, 3600)
        XCTAssertEqual(volume.buckets[0].requestCount, 10)
        XCTAssertEqual(volume.buckets[0].errorCount, 1)
        XCTAssertNotNil(volume.buckets[0].start)
    }

    func testSubscriptionAndInvoiceDecodeNullablePeriodAndDates() throws {
        let subscription = try decode(
            HorizonSubscription.self,
            #"{"id":"sub-1","organizationId":"org-1","billingPlan":"PRO","currentPeriodStart":"2026-12-01T00:00:00Z","currentPeriodEnd":null}"#
        )
        XCTAssertEqual(subscription.billingPlan, "PRO")
        XCTAssertNotNil(subscription.currentPeriodStart)
        XCTAssertNil(subscription.currentPeriodEnd)

        let invoice = try decode(
            HorizonInvoice.self,
            """
            {"id":"inv-1","amountDue":"12.50","status":"draft","dueDate":null,
             "targetDate":"2026-12-31T00:00:00Z","billingPeriodStart":"2026-12-01T00:00:00Z",
             "billingPeriodEnd":null,
             "lineItems":[{"id":"li-1","amount":"12.50","name":"Pro","quantity":1}]}
            """
        )
        XCTAssertEqual(invoice.amountDue, "12.50")
        XCTAssertNil(invoice.dueDate)
        XCTAssertNil(invoice.billingPeriodEnd)
        XCTAssertEqual(invoice.lineItems[0].name, "Pro")
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try HorizonJSON.decoder.decode(T.self, from: Data(json.utf8))
    }
}

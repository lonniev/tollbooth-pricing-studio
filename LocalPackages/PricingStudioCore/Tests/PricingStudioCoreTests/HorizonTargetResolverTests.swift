import XCTest
@testable import PricingStudioCore

final class HorizonTargetResolverTests: XCTestCase {

    private let project = HorizonProject(
        id: "p1",
        organizationId: "org-1",
        kind: "hosted",
        authMode: "fastmcp-cloud",
        slug: "goodearth",
        name: "Good Earth"
    )

    func testExactServingUrlMatch() {
        let target = makeTarget(servingUrl: "https://goodearth.fastmcp.app")
        let match = HorizonTargetResolver.resolve(
            endpointURL: "https://goodearth.fastmcp.app",
            projects: [project],
            targetsByProjectId: ["p1": [target]]
        )
        XCTAssertEqual(match?.target.id, target.id)
    }

    func testMCPSuffixAndTrailingSlashAreIgnored() {
        let target = makeTarget(servingUrl: "https://goodearth.fastmcp.app")
        let match = HorizonTargetResolver.resolve(
            endpointURL: "https://GoodEarth.fastmcp.app/mcp/",
            projects: [project],
            targetsByProjectId: ["p1": [target]]
        )
        XCTAssertEqual(match?.target.id, "t-prod")
    }

    func testSchemeIsNormalized() {
        let target = makeTarget(servingUrl: "https://goodearth.fastmcp.app")
        let match = HorizonTargetResolver.resolve(
            endpointURL: "http://goodearth.fastmcp.app/mcp",
            projects: [project],
            targetsByProjectId: ["p1": [target]]
        )
        XCTAssertEqual(match?.project.slug, "goodearth")
    }

    func testCustomDomainMatchesSlugHostLabel() {
        let target = makeTarget(servingUrl: "https://goodearth.fastmcp.app")
        let match = HorizonTargetResolver.resolve(
            endpointURL: "https://goodearth.tollbooth-dpyc.com/mcp",
            projects: [project],
            targetsByProjectId: ["p1": [target]]
        )
        XCTAssertEqual(match?.target.servingSlug, "goodearth")
    }

    func testProductionPreferredWhenSlugMatchesMultipleTargets() {
        let production = makeTarget(
            id: "t-prod",
            environment: "production",
            servingUrl: "https://goodearth.fastmcp.app"
        )
        let staging = makeTarget(
            id: "t-stage",
            slug: "staging",
            environment: "staging",
            servingSlug: "goodearth",
            servingUrl: "https://goodearth-staging.fastmcp.app"
        )
        let match = HorizonTargetResolver.resolve(
            endpointURL: "https://goodearth.example.com/mcp",
            projects: [project],
            targetsByProjectId: ["p1": [staging, production]]
        )
        XCTAssertEqual(match?.target.id, "t-prod")
        XCTAssertEqual(match?.target.environment, "production")
    }

    func testNoMatchReturnsNil() {
        let target = makeTarget(servingUrl: "https://goodearth.fastmcp.app")
        let match = HorizonTargetResolver.resolve(
            endpointURL: "https://unrelated.fastmcp.app/mcp",
            projects: [project],
            targetsByProjectId: ["p1": [target]]
        )
        XCTAssertNil(match)
    }

    func testNormalizeStripsMCPAndLowercasesHost() {
        let normalized = HorizonTargetResolver.normalize("HTTPS://GoodEarth.FastMCP.app/mcp/")
        XCTAssertEqual(normalized.host, "goodearth.fastmcp.app")
        XCTAssertEqual(normalized.path, "")
        XCTAssertEqual(normalized.slugHint, "goodearth")
    }

    private func makeTarget(
        id: String = "t-prod",
        slug: String = "production",
        environment: String? = "production",
        servingSlug: String = "goodearth",
        servingUrl: String
    ) -> HorizonTarget {
        HorizonTarget(
            id: id,
            projectId: "p1",
            slug: slug,
            environment: environment,
            servingSlug: servingSlug,
            servingUrl: servingUrl
        )
    }
}

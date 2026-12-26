import XCTest
@testable import PricingStudioCore

/// Request Adoption used to dump `error.localizedDescription` — including
/// raw JSON and NSError strings — into a section below the fold. These
/// tests pin the steward-facing copy: no braces, a host when the URL is
/// wrong, and a Retry-ready timeout sentence.
final class AdoptionErrorCopyTests: XCTestCase {

    private let wrongURL = "https://performantrelay-mcp.fastmcp.app/mcp"

    func testHTTP404ExplainsUnreachableOperatorEndpoint() {
        let shown = AdoptionErrorCopy.display(
            "Internal error: Endpoint not found",
            endpointURL: wrongURL
        )
        XCTAssertEqual(
            shown,
            "Could not reach this operator's MCP endpoint at performantrelay-mcp.fastmcp.app. Check the URL in Edit Operator."
        )
        assertNoJSONLeak(shown)
    }

    func testHTTP404StatusCodeIsTreatedAsWrongEndpoint() {
        let shown = AdoptionErrorCopy.display(
            "Unexpected HTTP response: 404 (text/html)",
            endpointURL: wrongURL
        )
        XCTAssertTrue(shown.contains("performantrelay-mcp.fastmcp.app"), shown)
        XCTAssertTrue(shown.contains("Edit Operator"), shown)
        assertNoJSONLeak(shown)
    }

    func testDNSFailureNamesTheHost() {
        let shown = AdoptionErrorCopy.display(
            "A server with the specified hostname could not be found.",
            endpointURL: "https://no-such-host.example/mcp"
        )
        XCTAssertEqual(
            shown,
            "Could not reach this operator's MCP endpoint at no-such-host.example. Check the URL in Edit Operator."
        )
    }

    func testURLErrorCannotFindHost() {
        let error = URLError(.cannotFindHost)
        let shown = AdoptionErrorCopy.display(error, endpointURL: wrongURL)
        XCTAssertTrue(shown.contains("performantrelay-mcp.fastmcp.app"), shown)
        XCTAssertTrue(shown.contains("Edit Operator"), shown)
    }

    func testTimeoutAsksToRetry() {
        XCTAssertEqual(
            AdoptionErrorCopy.display("The request timed out.", endpointURL: wrongURL),
            AdoptionErrorCopy.timeout
        )
        XCTAssertEqual(
            AdoptionErrorCopy.display(URLError(.timedOut), endpointURL: wrongURL),
            AdoptionErrorCopy.timeout
        )
        XCTAssertEqual(
            AdoptionErrorCopy.display("Internal error: Request timeout"),
            AdoptionErrorCopy.timeout
        )
    }

    func testRawJSONIsStrippedToTheErrorField() {
        let raw = #"MCP tool call failed: {"success":false,"error_code":"adoption_rejected","error":"Authority is not accepting new operators"}"#
        let shown = AdoptionErrorCopy.display(raw, endpointURL: wrongURL)
        XCTAssertEqual(shown, "Authority is not accepting new operators.")
        assertNoJSONLeak(shown)
        XCTAssertFalse(shown.contains("error_code"))
    }

    func testTruncatedSoftJSONStillYieldsAReadableSentence() {
        let raw = #"{"success": false, "error_code": "nope", "error": "operator npub is not proven"#
        let shown = AdoptionErrorCopy.display(raw)
        XCTAssertEqual(shown, "operator npub is not proven.")
        assertNoJSONLeak(shown)
    }

    func testSoftMCPErrorWithoutJSONPassesThroughCleanly() {
        let shown = AdoptionErrorCopy.display("service_url is required")
        XCTAssertEqual(shown, "service_url is required.")
        assertNoJSONLeak(shown)
    }

    func testMissingRequestAdoptionToolKeepsTheUpgradeHint() {
        let raw = "MCP tool call failed: This operator's MCP has no request_adoption tool — it needs tollbooth-dpyc 0.45.0 or newer."
        XCTAssertEqual(
            AdoptionErrorCopy.display(raw),
            AdoptionErrorCopy.missingRequestAdoption
        )
    }

    func testAuthFailureDoesNotDumpJSON() {
        let shown = AdoptionErrorCopy.display(
            #"Internal error: Authentication required {"token":"secret"}"#,
            endpointURL: wrongURL
        )
        XCTAssertEqual(
            shown,
            "The operator's MCP endpoint rejected this request. Check that this device holds the operator's key."
        )
        assertNoJSONLeak(shown)
        XCTAssertFalse(shown.contains("secret"))
    }

    func testHTTP500IsAShortRetryHint() {
        let shown = AdoptionErrorCopy.display("Internal error: Server error: 502")
        XCTAssertEqual(shown, "The MCP endpoint returned HTTP 502. Try again in a moment.")
    }

    func testNSErrorDumpNeverReachesTheSheet() {
        let raw = #"Error Domain=NSURLErrorDomain Code=-1003 "A server with the specified hostname could not be found." UserInfo={NSErrorFailingURLStringKey=https://bad.example/mcp}"#
        let shown = AdoptionErrorCopy.display(raw, endpointURL: "https://bad.example/mcp")
        XCTAssertFalse(shown.contains("NSURLErrorDomain"), shown)
        XCTAssertFalse(shown.contains("UserInfo"), shown)
        XCTAssertTrue(shown.contains("bad.example"), shown)
        XCTAssertTrue(shown.contains("Edit Operator"), shown)
    }

    func testAuthorityPartyPointsAtTheAuthorityURL() {
        let shown = AdoptionErrorCopy.display(
            "Internal error: Endpoint not found",
            endpointURL: "https://authority.example/mcp",
            party: .authority
        )
        XCTAssertEqual(
            shown,
            "Could not reach the Authority's MCP endpoint at authority.example. Check the Authority's URL."
        )
    }

    func testUnparseableJSONFallsBackWithoutBraces() {
        let shown = AdoptionErrorCopy.display(#"{"request_id":"abc","code":""}"#)
        XCTAssertEqual(shown, AdoptionErrorCopy.genericFailure)
        assertNoJSONLeak(shown)
    }

    func testTruncatedEndpointKeepsSchemeAndTail() {
        let url = "https://performantrelay-mcp-very-long-name.fastmcp.app/mcp"
        let shown = AdoptionErrorCopy.truncatedEndpoint(url, maxLength: 36)
        XCTAssertTrue(shown.contains("…"), shown)
        XCTAssertTrue(shown.hasPrefix("https://"), shown)
        XCTAssertTrue(shown.hasSuffix("/mcp") || shown.contains("mcp"), shown)
        XCTAssertLessThanOrEqual(shown.count, 36)
    }

    func testShortEndpointIsUnchanged() {
        XCTAssertEqual(
            AdoptionErrorCopy.truncatedEndpoint("https://ok.example/mcp"),
            "https://ok.example/mcp"
        )
    }

    private func assertNoJSONLeak(_ shown: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(shown.contains("{"), "raw JSON leaked: \(shown)", file: file, line: line)
        XCTAssertFalse(shown.contains("}"), "raw JSON leaked: \(shown)", file: file, line: line)
        XCTAssertFalse(shown.contains("\\\""), "escaped quotes leaked: \(shown)", file: file, line: line)
    }
}

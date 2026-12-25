import XCTest
@testable import PricingStudioCore

/// Persistence Status used to dump Neon API non-200 bodies straight into the
/// card. These tests pin the steward-facing copy: no JSON braces, no escaped
/// quotes, and a specific sentence for the live 403 / 404 cases.
final class NeonErrorCopyTests: XCTestCase {

    func testScalePlanConsumptionHistory403IsAMutedNote() {
        let raw = #"consumption_history 403 — the Neon key may lack consumption-metrics scope, or the plan doesn't expose per-project consumption: ("This endpoint is not available. It is included with Scale plans and above.")"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(shown, "Compute history requires a Neon Scale plan.")
        assertNoJSONLeak(shown)
    }

    func testScalePlanPhraseAloneIsRecognized() {
        let shown = NeonErrorCopy.display(
            "This endpoint is not available. It is included with Scale plans and above."
        )
        XCTAssertEqual(shown, "Compute history requires a Neon Scale plan.")
    }

    func testNotOrganizationMember404ExtractsOrgId() {
        let raw = #"Neon API read failed: Neon /projects 404: {"request_id":"b9537244-122f-4228-af3e-22ad2c829340","code":"","message":"not an organization member; user_id: \"a1db3a7d-af93-4bdb-be10-3d252339f3ae\", org_id:\"ancient-water-19642"}"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(
            shown,
            #"Neon org ID "ancient-water-19642" wasn't found for this API key — check Neon Org Id."#
        )
        assertNoJSONLeak(shown)
        XCTAssertFalse(shown.contains("request_id"))
        XCTAssertFalse(shown.contains("a1db3a7d"))
    }

    func testNotOrganizationMemberWithDecodedJSONQuotes() {
        // After the MCP payload is decoded, escaped quotes in the wheel's
        // error string become ordinary quotes.
        let raw = #"Neon /projects 404: {"request_id":"abc","message":"not an organization member; user_id: "u1", org_id: "ancient-water-19642"}"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(
            shown,
            #"Neon org ID "ancient-water-19642" wasn't found for this API key — check Neon Org Id."#
        )
        assertNoJSONLeak(shown)
    }

    func testNotOrganizationMemberTruncatedJSONWithoutClosingBrace() {
        // Live screenshot: the wheel truncated the Neon body before the
        // closing quote and brace.
        let raw = #"Neon API read failed: Neon /projects 404: {"request_id":"b9537244-122f-4228-af3e-22ad2c829340","code":"","message":"not an organization member; user_id: \"a1db3a7d-af93-4bdb-be10-3d252339f3ae\", org_id:\"ancient-water-19642"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(
            shown,
            #"Neon org ID "ancient-water-19642" wasn't found for this API key — check Neon Org Id."#
        )
        assertNoJSONLeak(shown)
    }

    func testUnauthorized401AsksToRotateTheNeonKey() {
        let raw = #"Neon API read failed: Neon /projects 401: {"request_id":"abc","code":"","message":"unauthorized"}"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(shown, "Neon API key was rejected — rotate Neon Api Key.")
        assertNoJSONLeak(shown)
    }

    func testForbidden403ThatIsNotScalePlanAsksToRotateTheNeonKey() {
        let raw = #"Neon /projects 403: {"request_id":"abc","message":"forbidden"}"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(shown, "Neon API key was rejected — rotate Neon Api Key.")
        assertNoJSONLeak(shown)
    }

    func testGenericJSONErrorUsesTheMessageField() {
        let raw = #"Neon /projects 500: {"request_id":"rid-1","code":"internal","message":"upstream timeout talking to control plane"}"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(shown, "Neon returned HTTP 500: upstream timeout talking to control plane.")
        assertNoJSONLeak(shown)
        XCTAssertFalse(shown.contains("request_id"))
        XCTAssertFalse(shown.contains("rid-1"))
    }

    func testGenericTruncatedJSONStillYieldsAReadableSentence() {
        let raw = #"Neon /projects 502: {"request_id":"rid-2","code":"","message":"bad gateway from neon control plane"#
        let shown = NeonErrorCopy.display(raw)
        XCTAssertEqual(shown, "Neon returned HTTP 502: bad gateway from neon control plane.")
        assertNoJSONLeak(shown)
    }

    func testPlainNonJSONPassthrough() {
        let raw = "Neon HTTP 402: compute quota exceeded"
        XCTAssertEqual(NeonErrorCopy.display(raw), raw)
        XCTAssertEqual(
            NeonErrorCopy.display("This Authority’s wheel doesn’t offer network persistence health monitoring yet."),
            "This Authority’s wheel doesn’t offer network persistence health monitoring yet."
        )
        XCTAssertEqual(NeonErrorCopy.display(""), "")
    }

    func testAlreadyCleanCopyIsUnchanged() {
        let raw = "Compute history requires a Neon Scale plan."
        XCTAssertEqual(NeonErrorCopy.display(raw), raw)
    }

    private func assertNoJSONLeak(_ shown: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(shown.contains("{"), "raw JSON leaked: \(shown)", file: file, line: line)
        XCTAssertFalse(shown.contains("}"), "raw JSON leaked: \(shown)", file: file, line: line)
        XCTAssertFalse(shown.contains("\\\""), "escaped quotes leaked: \(shown)", file: file, line: line)
        XCTAssertFalse(shown.contains("request_id"), "request_id leaked: \(shown)", file: file, line: line)
    }
}

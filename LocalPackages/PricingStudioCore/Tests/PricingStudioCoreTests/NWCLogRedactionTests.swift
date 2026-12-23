import XCTest
@testable import PricingStudioCore

final class NWCLogRedactionTests: XCTestCase {

    func testRedactsConnectionURI() throws {
        let uri = try NWCFixtures.uri()
        let redacted = NWCLogRedaction.redact("saving \(uri) now")
        XCTAssertFalse(redacted.contains(NWCFixtures.clientSecret))
        XCTAssertFalse(redacted.contains(uri))
        XCTAssertTrue(redacted.contains("redacted"))
    }

    func testRedactsSecretQuery() {
        let text = "relay failed secret=\(NWCFixtures.clientSecret)"
        let redacted = NWCLogRedaction.redact(text)
        XCTAssertFalse(redacted.contains(NWCFixtures.clientSecret))
    }

    func testRedactsBolt11AndPreimage() {
        let invoice = "lnbc2500n1pjqexampleinvoicevalue"
        let preimage = String(repeating: "ab", count: 32)
        let text = #"pay \#(invoice) {"preimage":"\#(preimage)"}"#
        let redacted = NWCLogRedaction.redact(text)
        XCTAssertFalse(redacted.contains(invoice))
        XCTAssertFalse(redacted.contains(preimage))
        XCTAssertTrue(redacted.contains("redacted"))
    }
}

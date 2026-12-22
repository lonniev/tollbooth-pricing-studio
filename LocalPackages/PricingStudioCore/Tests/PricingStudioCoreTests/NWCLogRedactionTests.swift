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
}

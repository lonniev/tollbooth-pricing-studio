import XCTest
@testable import PricingStudioCore

final class WatchifierPhoneRegistrationTests: XCTestCase {

    func testMakeBodyUsesCamelCaseContract() throws {
        let token = String(repeating: "11", count: 32)
        let body = WatchifierPhoneRegistration.makeBody(
            deviceToken: token.uppercased(),
            platform: .ios,
            environment: .sandbox,
            bundleId: "com.tollbooth.dpyc.PricingStudio",
            relays: [URL(string: "wss://relay.primal.net")!]
        )
        XCTAssertEqual(body.deviceToken, token)
        XCTAssertEqual(body.platform, "ios")
        XCTAssertEqual(body.environment, "sandbox")
        XCTAssertEqual(body.bundleId, "com.tollbooth.dpyc.PricingStudio")
        XCTAssertEqual(
            body.relays,
            ["wss://relay.primal.net", WatchifierPhoneRegistration.defaultRelay]
        )

        let data = try JSONEncoder().encode(body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["deviceToken", "platform", "environment", "bundleId", "relays"])
    }

    func testDevelopmentAPNsMapsToSandbox() {
        XCTAssertEqual(
            WatchifierPhoneRegistration.environment(from: .development),
            .sandbox
        )
        XCTAssertEqual(
            WatchifierPhoneRegistration.environment(from: .production),
            .production
        )
    }

    func testRelaysAlwaysIncludeFederationPrimary() {
        XCTAssertEqual(WatchifierPhoneRegistration.defaultRelay, RelayRegistry.defaultRelay)
        XCTAssertEqual(
            WatchifierPhoneRegistration.defaultRelay,
            "wss://relay.tollbooth-dpyc.org"
        )
        XCTAssertEqual(
            WatchifierPhoneRegistration.relays(from: []),
            ["wss://relay.tollbooth-dpyc.org"]
        )
        XCTAssertEqual(
            WatchifierPhoneRegistration.relays(from: [
                URL(string: "wss://relay.damus.io")!,
                URL(string: "wss://relay.primal.net")!,
            ]),
            ["wss://relay.damus.io", "wss://relay.primal.net", "wss://relay.tollbooth-dpyc.org"]
        )
        XCTAssertEqual(
            WatchifierPhoneRegistration.relays(from: [
                URL(string: "wss://relay.tollbooth-dpyc.org")!,
                URL(string: "wss://relay.primal.net")!,
            ]),
            ["wss://relay.tollbooth-dpyc.org", "wss://relay.primal.net"]
        )
    }
}

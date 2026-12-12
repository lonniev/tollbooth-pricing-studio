import XCTest
@testable import PricingStudioCore

final class WatchifierPreferencesTests: XCTestCase {

    func testDefaultsAreProductionAndApprovalsStayOnThisDevice() {
        let defaults = makeDefaults()
        let prefs = WatchifierPreferences.load(from: defaults)
        XCTAssertEqual(prefs.bridgeURLString, WatchifierPreferences.productionBridgeURLString)
        XCTAssertFalse(prefs.approvalsOnWatchEnabled)
        XCTAssertNil(prefs.registeredWatchTokenHex)
        XCTAssertNil(prefs.lastRegisteredAt)
        XCTAssertNil(prefs.lastError)
        XCTAssertEqual(prefs.resolvedBridgeURL.absoluteString, WatchifierPreferences.productionBridgeURLString)
        XCTAssertFalse(WatchifierPreferences.approvalsOnWatchEnabled(in: defaults))
    }

    func testRoundTripAndSelfHostedURL() {
        let defaults = makeDefaults()
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let token = "00112233445566778899aabbccddeeff"
        var prefs = WatchifierPreferences(
            bridgeURLString: "https://bridge.example/watch",
            approvalsOnWatchEnabled: true,
            registeredWatchTokenHex: token,
            lastRegisteredAt: when,
            lastError: "registration paused"
        )
        prefs.save(to: defaults)

        let loaded = WatchifierPreferences.load(from: defaults)
        XCTAssertEqual(loaded, prefs)
        XCTAssertEqual(loaded.resolvedBridgeURL.absoluteString, "https://bridge.example/watch")
        XCTAssertEqual(loaded.registeredTokenPreview, "0011…eeff")
        XCTAssertTrue(WatchifierPreferences.approvalsOnWatchEnabled(in: defaults))
        XCTAssertFalse((loaded.registeredTokenPreview ?? "").contains(token))
    }

    func testInvalidURLIsNotStored() {
        let defaults = makeDefaults()
        XCTAssertEqual(
            WatchifierPreferences.setBridgeURLString("not a url", in: defaults),
            "Watchifier URL must be an http or https address."
        )
        XCTAssertNil(defaults.string(forKey: WatchifierPreferences.bridgeURLKey))

        XCTAssertNil(WatchifierPreferences.setBridgeURLString("https://self-host.example", in: defaults))
        XCTAssertEqual(
            WatchifierPreferences.load(from: defaults).bridgeURLString,
            "https://self-host.example"
        )
    }

    func testClearingTokenAndErrorRemovesTheKeys() {
        let defaults = makeDefaults()
        WatchifierPreferences.setRegisteredWatchToken("abcdabcdabcdabcd", at: Date(), in: defaults)
        WatchifierPreferences.setLastError("nope", in: defaults)
        WatchifierPreferences.setRegisteredWatchToken(nil, at: nil, in: defaults)
        WatchifierPreferences.setLastError(nil, in: defaults)
        let loaded = WatchifierPreferences.load(from: defaults)
        XCTAssertNil(loaded.registeredWatchTokenHex)
        XCTAssertNil(loaded.lastRegisteredAt)
        XCTAssertNil(loaded.lastError)
    }

    func testShortTokenIsNotShownWhole() {
        XCTAssertEqual(WatchifierPreferences.redactedDeviceToken("abcd"), "registered")
        XCTAssertFalse(WatchifierPreferences.redactedDeviceToken("abcd").contains("abcd"))
    }

    func testEnvironmentsNameTheirDefaultBridges() {
        XCTAssertEqual(
            WatchifierEnvironment.production.defaultBridgeURLString,
            WatchifierPreferences.productionBridgeURLString
        )
        XCTAssertEqual(
            WatchifierEnvironment.sandbox.defaultBridgeURLString,
            WatchifierPreferences.sandboxBridgeURLString
        )
        XCTAssertEqual(
            WatchifierPreferences.productionBridgeURLString,
            "https://watchifier.tollbooth-dpyc.com"
        )
    }

    private func makeDefaults() -> UserDefaults {
        let name = "test.watchifier.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

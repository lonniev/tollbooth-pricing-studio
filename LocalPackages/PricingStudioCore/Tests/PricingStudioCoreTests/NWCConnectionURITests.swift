import XCTest
@testable import PricingStudioCore

final class NWCConnectionURITests: XCTestCase {

    func testParsesValidURI() throws {
        let uri = try NWCFixtures.uri()
        let parsed = try NWCConnectionURIParser.parse(uri)
        XCTAssertEqual(parsed.walletPubkey, try NWCFixtures.walletPubkey())
        XCTAssertEqual(parsed.secret, NWCFixtures.clientSecret)
        XCTAssertEqual(parsed.relays, [NWCFixtures.relay])
        XCTAssertFalse(parsed.description.contains(NWCFixtures.clientSecret))
    }

    func testParsesAlternateSchemeAndMultipleRelays() throws {
        let uri = try NWCFixtures.uri(
            relays: ["wss://relay.example.com", "wss://relay2.example.com"],
            scheme: "nostrwalletconnect"
        )
        let parsed = try NWCConnectionURIParser.parse("  \(uri)  ")
        XCTAssertEqual(parsed.relays, ["wss://relay.example.com", "wss://relay2.example.com"])
    }

    func testParsesLud16() throws {
        let base = try NWCFixtures.uri()
        let parsed = try NWCConnectionURIParser.parse(base + "&lud16=agent@example.com")
        XCTAssertEqual(parsed.lud16, "agent@example.com")
    }

    func testRejectsEmpty() {
        XCTAssertThrowsError(try NWCConnectionURIParser.parse("   ")) { error in
            XCTAssertEqual(error as? NWCConnectionURIError, .empty)
        }
    }

    func testRejectsWrongScheme() {
        XCTAssertThrowsError(try NWCConnectionURIParser.parse("https://example.com")) { error in
            XCTAssertEqual(error as? NWCConnectionURIError, .invalidScheme)
        }
    }

    func testRejectsMissingSecret() throws {
        let pubkey = try NWCFixtures.walletPubkey()
        let uri = "nostr+walletconnect://\(pubkey)?relay=wss://relay.example.com"
        XCTAssertThrowsError(try NWCConnectionURIParser.parse(uri)) { error in
            XCTAssertEqual(error as? NWCConnectionURIError, .missingSecret)
        }
    }

    func testRejectsMissingRelay() throws {
        let pubkey = try NWCFixtures.walletPubkey()
        let uri = "nostr+walletconnect://\(pubkey)?secret=\(NWCFixtures.clientSecret)"
        XCTAssertThrowsError(try NWCConnectionURIParser.parse(uri)) { error in
            XCTAssertEqual(error as? NWCConnectionURIError, .missingRelay)
        }
    }

    func testRejectsNonWssRelay() throws {
        let uri = try NWCFixtures.uri(relays: ["ws://relay.example.com"])
        XCTAssertThrowsError(try NWCConnectionURIParser.parse(uri)) { error in
            XCTAssertEqual(error as? NWCConnectionURIError, .invalidRelay)
        }
    }

    func testRejectsShortPubkey() {
        let uri = "nostr+walletconnect://abcd?relay=wss://relay.example.com&secret=\(NWCFixtures.clientSecret)"
        XCTAssertThrowsError(try NWCConnectionURIParser.parse(uri)) { error in
            XCTAssertEqual(error as? NWCConnectionURIError, .missingWalletPubkey)
        }
    }

    func testErrorDoesNotQuoteSecret() throws {
        let uri = try NWCFixtures.uri(relays: ["https://not-a-relay"])
        do {
            _ = try NWCConnectionURIParser.parse(uri)
            XCTFail("expected failure")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains(NWCFixtures.clientSecret))
            XCTAssertFalse(String(describing: error).contains(NWCFixtures.clientSecret))
        }
    }
}

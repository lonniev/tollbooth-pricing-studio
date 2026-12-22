import XCTest
@testable import PricingStudioCore

final class NWCClientTests: XCTestCase {

    func testGetInfoNIP04() async throws {
        let relay = MockNWCRelay(mode: .answering(
            encryption: "nip04",
            alias: "Agent Hub",
            methods: ["get_info", "pay_invoice"],
            refuse: false
        ))
        let info = try await makeClient(relay).getInfo(try NWCConnectionURIParser.parse(NWCFixtures.uri()))
        XCTAssertEqual(info.alias, "Agent Hub")
        XCTAssertEqual(info.payInvoiceAllowed, true)
    }

    func testGetInfoNIP44() async throws {
        let relay = MockNWCRelay(mode: .answering(
            encryption: "nip44_v2 nip04",
            alias: "Zeus",
            methods: ["pay_invoice", "get_info"],
            refuse: false
        ))
        let info = try await makeClient(relay).getInfo(try NWCConnectionURIParser.parse(NWCFixtures.uri()))
        XCTAssertEqual(info.alias, "Zeus")
        XCTAssertTrue(info.methods.contains("pay_invoice"))
    }

    func testWalletWithoutPayInvoice() async throws {
        let relay = MockNWCRelay(mode: .answering(
            encryption: "",
            alias: "Receive only",
            methods: ["get_info", "make_invoice"],
            refuse: false
        ))
        let info = try await makeClient(relay).getInfo(try NWCConnectionURIParser.parse(NWCFixtures.uri()))
        XCTAssertEqual(info.payInvoiceAllowed, false)
    }

    func testRelayUnreachable() async throws {
        let relay = MockNWCRelay(mode: .unreachable)
        do {
            _ = try await makeClient(relay).getInfo(try NWCConnectionURIParser.parse(NWCFixtures.uri()))
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .relayUnreachable)
        }
    }

    func testTimeoutWhenRelayIsSilent() async throws {
        let relay = MockNWCRelay(mode: .silent)
        do {
            _ = try await makeClient(relay).getInfo(try NWCConnectionURIParser.parse(NWCFixtures.uri()))
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .timeout)
        }
    }

    func testWalletRefused() async throws {
        let relay = MockNWCRelay(mode: .answering(
            encryption: "nip04",
            alias: nil,
            methods: ["get_info", "pay_invoice"],
            refuse: true
        ))
        do {
            _ = try await makeClient(relay).getInfo(try NWCConnectionURIParser.parse(NWCFixtures.uri()))
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .walletRefused)
        }
    }
}

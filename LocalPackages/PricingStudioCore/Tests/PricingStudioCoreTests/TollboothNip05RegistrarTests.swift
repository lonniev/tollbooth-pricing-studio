import DPYCAuthKit
import XCTest
@testable import PricingStudioCore

/// Pins Studio's half of the tollbooth-relay NIP-05 contract: which names are
/// sent to the relay, how a NIP-98 header binds a NIP-86 request, and how
/// `setnip05` / `allowpubkey` replies (404, 403, 409, errors) map to outcomes.
final class TollboothNip05RegistrarTests: XCTestCase {

    private let ownSecret = String(repeating: "11", count: 32)
    private let curatorSecret = String(repeating: "22", count: 32)
    private let strangerSecret = String(repeating: "33", count: 32)

    private func pubkey(_ secret: String) throws -> String {
        try NostrKeyService.publicKeyHexFromPrivateKeyHex(secret)
    }

    private func signer(_ secret: String) throws -> Nip86Signer {
        Nip86Signer(privateKeyHex: secret, publicKeyHex: try pubkey(secret))
    }

    // MARK: - @tollbooth-dpyc.org parsing

    func testLocalPartOnlyForTollboothDomain() {
        XCTAssertEqual(TollboothNip05.localPart(of: "lonnie-patron@tollbooth-dpyc.org"), "lonnie-patron")
        XCTAssertEqual(TollboothNip05.localPart(of: "  Lonnie.Patron@Tollbooth-DPYC.org "), "lonnie.patron")
        XCTAssertNil(TollboothNip05.localPart(of: "lonnie@example.com"))
        XCTAssertNil(TollboothNip05.localPart(of: "lonnie@relay.tollbooth-dpyc.org"))
        XCTAssertNil(TollboothNip05.localPart(of: "lonnie@tollbooth-dpyc.org.evil"))
        XCTAssertNil(TollboothNip05.localPart(of: "@tollbooth-dpyc.org"))
        XCTAssertNil(TollboothNip05.localPart(of: "lonnie"))
        XCTAssertNil(TollboothNip05.localPart(of: ""))
        XCTAssertNil(TollboothNip05.localPart(of: nil))
    }

    func testChangeRegistersOurNameEvenWhenUnchanged() {
        XCTAssertEqual(
            TollboothNip05.change(from: nil, to: "new@tollbooth-dpyc.org"),
            .register(local: "new")
        )
        XCTAssertEqual(
            TollboothNip05.change(from: "old@tollbooth-dpyc.org", to: "new@tollbooth-dpyc.org"),
            .register(local: "new")
        )
        XCTAssertEqual(
            TollboothNip05.change(from: "same@tollbooth-dpyc.org", to: "same@tollbooth-dpyc.org"),
            .register(local: "same")
        )
        XCTAssertEqual(
            TollboothNip05.change(from: "me@example.com", to: "me@tollbooth-dpyc.org"),
            .register(local: "me")
        )
    }

    func testChangeClearsWhenOurNameIsDroppedOrMovedOffDomain() {
        XCTAssertEqual(TollboothNip05.change(from: "old@tollbooth-dpyc.org", to: nil), .clear(local: "old"))
        XCTAssertEqual(TollboothNip05.change(from: "Old@tollbooth-dpyc.org", to: "  "), .clear(local: "old"))
        XCTAssertEqual(TollboothNip05.change(from: "old@tollbooth-dpyc.org", to: "old@example.com"), .clear(local: "old"))
    }

    func testChangeLeavesOtherDomainsAlone() {
        XCTAssertEqual(TollboothNip05.change(from: nil, to: nil), .none)
        XCTAssertEqual(TollboothNip05.change(from: "a@example.com", to: "b@example.com"), .none)
        XCTAssertEqual(TollboothNip05.change(from: "a@example.com", to: nil), .none)
    }

    // MARK: - NIP-98

    func testNIP98HeaderBindsURLMethodAndBody() throws {
        var request = URLRequest(url: TollboothNip05.managementURL)
        request.httpMethod = "post"
        request.httpBody = Data(#"{"method":"setnip05","params":["ab",""]}"#.utf8)
        let header = try NIP98Authorization.header(
            for: request, privateKeyHex: ownSecret, publicKeyHex: try pubkey(ownSecret), createdAt: 1_700_000_000
        )

        XCTAssertTrue(header.hasPrefix("Nostr "))
        let event = try FakeRelay.decode(header)
        XCTAssertEqual(event.kind, 27235)
        XCTAssertEqual(event.pubkey, try pubkey(ownSecret))
        XCTAssertEqual(event.created_at, 1_700_000_000)
        XCTAssertEqual(event.content, "")
        XCTAssertTrue(verifyEventSignature(event))
        XCTAssertEqual(FakeRelay.tag("u", event), "https://relay.tollbooth-dpyc.org/")
        XCTAssertEqual(FakeRelay.tag("method", event), "POST")
        XCTAssertEqual(FakeRelay.tag("payload", event), NIP98Authorization.payloadHash(request.httpBody!))
        XCTAssertNotNil(FakeRelay.tag("nonce", event))
    }

    func testPayloadHashIsLowercaseSHA256Hex() {
        XCTAssertEqual(
            NIP98Authorization.payloadHash(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            NIP98Authorization.payloadHash(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    // MARK: - Signer order

    func testCandidatesTryTheIdentityFirstThenEachVoucherOnce() {
        XCTAssertEqual(
            Nip86Signer.candidateNpubs(for: "npub1me", vouchers: ["npub1auth", "npub1me", "", "npub1op", "npub1auth"]),
            ["npub1me", "npub1auth", "npub1op"]
        )
    }

    // MARK: - setnip05 / allowpubkey

    func testTrustedIdentitySignsForItself() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me])
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.register(local: "lonnie-patron"), pubkeyHex: me, signers: [try signer(ownSecret)])

        XCTAssertEqual(outcome, .registered(nip05: "lonnie-patron@tollbooth-dpyc.org"))
        XCTAssertEqual(relay.names["lonnie-patron"], me)
        XCTAssertEqual(relay.calls, ["setnip05"])
        let request = try XCTUnwrap(relay.posts.first)
        XCTAssertEqual(request.url, TollboothNip05.managementURL)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/nostr+json+rpc")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/nostr+json+rpc")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["method"] as? String, "setnip05")
        XCTAssertEqual(body["params"] as? [String], [me, "lonnie-patron"])
    }

    func testNewIdentityIsVouchedByACuratorThenNamed() async throws {
        let me = try pubkey(ownSecret)
        let curator = try pubkey(curatorSecret)
        let relay = FakeRelay(trusted: [curator], allowed: [curator])
        let outcome = try await TollboothNip05Registrar(transport: relay).apply(
            .register(local: "new-agent"),
            pubkeyHex: me,
            signers: [try signer(ownSecret), try signer(curatorSecret)]
        )

        XCTAssertEqual(outcome, .registered(nip05: "new-agent@tollbooth-dpyc.org"))
        // Its own key is refused (403); the curator's 404 → allowpubkey → setnip05.
        XCTAssertEqual(relay.calls, ["setnip05", "setnip05", "allowpubkey", "setnip05"])
        XCTAssertEqual(relay.signedBy, [me, curator, curator, curator])
        XCTAssertTrue(relay.allowed.contains(me))
        XCTAssertEqual(relay.names["new-agent"], me)
    }

    func testNameHeldByAnotherPubkeyIsNameTaken() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me], names: ["prime-curator": String(repeating: "ab", count: 32)])
        do {
            _ = try await TollboothNip05Registrar(transport: relay)
                .apply(.register(local: "prime-curator"), pubkeyHex: me, signers: [try signer(ownSecret)])
            XCTFail("expected nameTaken")
        } catch let error as Nip86Error {
            XCTAssertEqual(error, .nameTaken("prime-curator@tollbooth-dpyc.org"))
            XCTAssertTrue(error.localizedDescription.contains("prime-curator@tollbooth-dpyc.org is already held"))
        }
    }

    func testClearSendsEmptyName() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me], names: ["old": me])
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.clear(local: "old"), pubkeyHex: me, signers: [try signer(ownSecret)])

        XCTAssertEqual(outcome, .cleared)
        XCTAssertNil(relay.names["old"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: relay.posts[0].httpBody!) as? [String: Any])
        XCTAssertEqual(body["params"] as? [String], [me, ""])
    }

    func testClearingAPubkeyOffTheAllowlistIsAlreadyClear() async throws {
        let me = try pubkey(ownSecret)
        let curator = try pubkey(curatorSecret)
        let relay = FakeRelay(trusted: [curator], allowed: [curator])
        relay.wellKnownStatus = 503
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.clear(local: "old"), pubkeyHex: me, signers: [try signer(curatorSecret)])

        XCTAssertEqual(outcome, .cleared)
        XCTAssertEqual(relay.calls, ["setnip05"])
        XCTAssertFalse(relay.allowed.contains(me))
    }

    // MARK: - nostr.json already right

    func testNameAlreadyServedForThePubkeySignsNothing() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [], allowed: [me], names: ["lonnie-patron": me])
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.register(local: "lonnie-patron"), pubkeyHex: me, signers: [])

        XCTAssertEqual(outcome, .registered(nip05: "lonnie-patron@tollbooth-dpyc.org"))
        XCTAssertEqual(relay.lookups, ["lonnie-patron"])
        XCTAssertTrue(relay.calls.isEmpty)
        let lookup = try XCTUnwrap(relay.requests.first)
        XCTAssertEqual(lookup.httpMethod, "GET")
        XCTAssertEqual(lookup.url?.absoluteString, "https://tollbooth-dpyc.org/.well-known/nostr.json?name=lonnie-patron")
    }

    func testDroppedNameNotServedForThePubkeyNeedsNoClear() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [], allowed: [me], names: ["old": String(repeating: "ab", count: 32)])
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.clear(local: "old"), pubkeyHex: me, signers: [])

        XCTAssertEqual(outcome, .cleared)
        XCTAssertTrue(relay.calls.isEmpty)
    }

    func testUnreadableNostrJSONStillRegisters() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me], names: ["lonnie-patron": me])
        relay.wellKnownStatus = 500
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.register(local: "lonnie-patron"), pubkeyHex: me, signers: [try signer(ownSecret)])

        XCTAssertEqual(outcome, .registered(nip05: "lonnie-patron@tollbooth-dpyc.org"))
        XCTAssertEqual(relay.calls, ["setnip05"])
    }

    func testOtherDomainsMakeNoRelayCall() async throws {
        let relay = FakeRelay(trusted: [], allowed: [])
        let outcome = try await TollboothNip05Registrar(transport: relay)
            .apply(.none, pubkeyHex: try pubkey(ownSecret), signers: [])
        XCTAssertEqual(outcome, .unchanged)
        XCTAssertTrue(relay.requests.isEmpty)
    }

    func testNoHeldKeyIsNoSigner() async throws {
        let relay = FakeRelay(trusted: [], allowed: [])
        do {
            _ = try await TollboothNip05Registrar(transport: relay)
                .apply(.register(local: "x"), pubkeyHex: try pubkey(ownSecret), signers: [])
            XCTFail("expected noSigner")
        } catch let error as Nip86Error {
            XCTAssertEqual(error, .noSigner)
        }
        XCTAssertTrue(relay.posts.isEmpty)
    }

    func testEveryKeyRefusedIsNoTrustedSigner() async throws {
        let relay = FakeRelay(trusted: [], allowed: [])
        do {
            _ = try await TollboothNip05Registrar(transport: relay).apply(
                .register(local: "x"),
                pubkeyHex: try pubkey(ownSecret),
                signers: [try signer(ownSecret), try signer(strangerSecret)]
            )
            XCTFail("expected noTrustedSigner")
        } catch let error as Nip86Error {
            XCTAssertEqual(error, .noTrustedSigner(tried: 2))
        }
        XCTAssertEqual(relay.calls, ["setnip05", "setnip05"])
    }

    func testInvalidNameIsRejectedWithTheRelaysReason() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me])
        do {
            _ = try await TollboothNip05Registrar(transport: relay)
                .apply(.register(local: "not ok"), pubkeyHex: me, signers: [try signer(ownSecret)])
            XCTFail("expected rejected")
        } catch let error as Nip86Error {
            XCTAssertEqual(error, .rejected(FakeRelay.invalidName))
        }
    }

    func testBadSignatureIsUnauthorized() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me])
        let forged = Nip86Signer(pubkeyHex: me) { _ in "Nostr bm90LWFuLWV2ZW50" }
        do {
            _ = try await TollboothNip05Registrar(transport: relay)
                .apply(.register(local: "x"), pubkeyHex: me, signers: [forged])
            XCTFail("expected unauthorized")
        } catch let error as Nip86Error {
            XCTAssertEqual(error, .unauthorized("malformed NIP-98 Authorization header"))
        }
    }

    func testTransportFailureIsReported() async throws {
        let me = try pubkey(ownSecret)
        let relay = FakeRelay(trusted: [me], allowed: [me])
        relay.thrown = URLError(.notConnectedToInternet)
        do {
            _ = try await TollboothNip05Registrar(transport: relay)
                .apply(.register(local: "x"), pubkeyHex: me, signers: [try signer(ownSecret)])
            XCTFail("expected transport")
        } catch let error as Nip86Error {
            guard case .transport = error else { return XCTFail("got \(error)") }
        }
    }
}

/// A stand-in for tollbooth-relay's NIP-86 handler: verifies each NIP-98
/// header as the relay does and answers with the relay's status codes.
private final class FakeRelay: Nip86HTTPTransport, @unchecked Sendable {
    static let invalidName = "setnip05: name local-part must match ^[a-z0-9._-]+$ (max 64 characters)"

    let trusted: Set<String>
    var allowed: Set<String>
    var names: [String: String]
    var thrown: Error?
    var wellKnownStatus = 200
    private(set) var requests: [URLRequest] = []
    private(set) var lookups: [String] = []
    private(set) var calls: [String] = []
    private(set) var signedBy: [String] = []

    init(trusted: Set<String>, allowed: Set<String>, names: [String: String] = [:]) {
        self.trusted = trusted
        self.allowed = allowed
        self.names = names
    }

    static func decode(_ header: String) throws -> NostrEvent {
        let encoded = String(header.dropFirst("Nostr ".count))
        guard let data = Data(base64Encoded: encoded) else { throw URLError(.cannotDecodeContentData) }
        return try JSONDecoder().decode(NostrEvent.self, from: data)
    }

    static func tag(_ name: String, _ event: NostrEvent) -> String? {
        event.tags.first { $0.first == name && $0.count > 1 }?[1]
    }

    var posts: [URLRequest] { requests.filter { $0.httpMethod == "POST" } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let thrown { throw thrown }
        if request.httpMethod == "GET" { return wellKnown(request) }
        let body = request.httpBody ?? Data()
        guard let event = try? Self.decode(request.value(forHTTPHeaderField: "Authorization") ?? "") else {
            return reply(401, ["error": "malformed NIP-98 Authorization header"])
        }
        guard verifyEventSignature(event), event.kind == 27235,
              Self.tag("u", event) == request.url?.absoluteString,
              Self.tag("method", event) == request.httpMethod,
              Self.tag("payload", event) == NIP98Authorization.payloadHash(body)
        else { return reply(401, ["error": "invalid NIP-98 event"]) }

        let rpc = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let method = try XCTUnwrap(rpc["method"] as? String)
        let params = rpc["params"] as? [String] ?? []
        calls.append(method)
        signedBy.append(event.pubkey)
        guard trusted.contains(event.pubkey) else {
            return reply(403, ["error": "forbidden: only trusted operator pubkeys (source=nip05) may manage this relay"])
        }
        switch method {
        case "allowpubkey":
            allowed.insert(params[0])
            return reply(200, ["result": true])
        case "setnip05":
            let target = params[0]
            let local = params[1]
            if !local.isEmpty, local.contains(" ") { return reply(200, ["error": Self.invalidName]) }
            guard allowed.contains(target) else {
                return reply(404, ["error": "setnip05: \(target) is not on the allowlist; call allowpubkey first"])
            }
            if local.isEmpty {
                names = names.filter { $0.value != target }
                return reply(200, ["result": ["pubkey": target, "name": NSNull(), "nip05": NSNull()] as [String: Any]])
            }
            if let owner = names[local], owner != target {
                return reply(409, ["error": "setnip05: \(local)@tollbooth-dpyc.org is already claimed by another pubkey"])
            }
            names = names.filter { $0.value != target }
            names[local] = target
            return reply(200, ["result": ["pubkey": target, "name": local, "nip05": "\(local)@tollbooth-dpyc.org"]])
        default:
            return reply(200, ["error": "unsupported method: \(method)"])
        }
    }

    /// `GET /.well-known/nostr.json?name=` as tollbooth-relay serves it.
    private func wellKnown(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let url = request.url ?? TollboothNip05.wellKnownURL
        let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "name" }?.value ?? ""
        lookups.append(name)
        guard wellKnownStatus == 200 else { return reply(wellKnownStatus, ["error": "unavailable"]) }
        let mapped = names[name].map { [name: $0] } ?? [:]
        return reply(200, ["names": mapped, "relays": [String: [String]]()])
    }

    private func reply(_ status: Int, _ body: [String: Any]) -> (Data, HTTPURLResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        let http = HTTPURLResponse(url: TollboothNip05.managementURL, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, http)
    }
}

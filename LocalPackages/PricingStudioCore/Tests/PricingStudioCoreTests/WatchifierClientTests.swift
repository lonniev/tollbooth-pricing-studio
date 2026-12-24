import XCTest
@testable import PricingStudioCore

final class WatchifierClientTests: XCTestCase {

    private let base = URL(string: "https://watchifier.test")!
    private let token = "aabbccddeeff00112233445566778899"
    private let header = "Nostr dGVzdC1uaXA5OA=="

    func testRegisterPostsTokenAndNIP98Header() async throws {
        let transport = MockWatchifierTransport(status: 200, body: Data("{}".utf8))
        try await makeClient(transport).register(
            deviceToken: token,
            environment: .production,
            bundleId: "com.tollbooth.dpyc.PricingStudio.watchkitapp",
            relays: [URL(string: "wss://relay.example")!]
        )
        let request = try XCTUnwrap(transport.requests.first)
        expectAuthorized(request, method: "POST", path: "/register")
        let body = try jsonObject(request)
        XCTAssertEqual(body["device_token"] as? String, token)
        XCTAssertEqual(body["environment"] as? String, "production")
        XCTAssertEqual(body["bundle_id"] as? String, "com.tollbooth.dpyc.PricingStudio.watchkitapp")
        XCTAssertEqual(body["relays"] as? [String], ["wss://relay.example"])
    }

    func testRegisterPhonePostsCamelCasePlatformContract() async throws {
        let phoneToken = String(repeating: "ab", count: 32)
        let transport = MockWatchifierTransport(status: 200, body: Data("{}".utf8))
        try await makeClient(transport).registerPhone(
            deviceToken: phoneToken,
            platform: .ios,
            environment: .sandbox,
            bundleId: "com.tollbooth.dpyc.PricingStudio",
            relays: [URL(string: "wss://relay.primal.net")!]
        )
        let request = try XCTUnwrap(transport.requests.first)
        expectAuthorized(request, method: "POST", path: "/register")
        let body = try jsonObject(request)
        XCTAssertEqual(body["deviceToken"] as? String, phoneToken)
        XCTAssertEqual(body["platform"] as? String, "ios")
        XCTAssertEqual(body["environment"] as? String, "sandbox")
        XCTAssertEqual(body["bundleId"] as? String, "com.tollbooth.dpyc.PricingStudio")
        XCTAssertEqual(
            body["relays"] as? [String],
            ["wss://relay.primal.net", "wss://relay.tollbooth-dpyc.org"]
        )
        XCTAssertNil(body["device_token"])
        XCTAssertNil(body["bundle_id"])
    }

    func testRegisterPhoneIPadUsesIpadosPlatform() async throws {
        let phoneToken = String(repeating: "cd", count: 32)
        let transport = MockWatchifierTransport(status: 200, body: Data("{}".utf8))
        try await makeClient(transport).registerPhone(
            deviceToken: phoneToken,
            platform: .ipados,
            environment: .production,
            bundleId: "com.tollbooth.dpyc.PricingStudio",
            relays: []
        )
        let body = try jsonObject(try XCTUnwrap(transport.requests.first))
        XCTAssertEqual(body["platform"] as? String, "ipados")
        XCTAssertEqual(body["environment"] as? String, "production")
        XCTAssertEqual(body["relays"] as? [String], ["wss://relay.tollbooth-dpyc.org"])
    }

    func testUnregisterDeletesTokenAndNIP98Header() async throws {
        let transport = MockWatchifierTransport(status: 204, body: Data())
        try await makeClient(transport).unregister(deviceToken: token.uppercased())
        let request = try XCTUnwrap(transport.requests.first)
        expectAuthorized(request, method: "DELETE", path: "/register")
        let body = try jsonObject(request)
        XCTAssertEqual(body["device_token"] as? String, token)
    }

    func testFetchPendingDecodesKind1059Envelope() async throws {
        let payload = Data("{\"events\":[\(sampleEventJSON())]}".utf8)
        let transport = MockWatchifierTransport(status: 200, body: payload)
        let events = try await makeClient(transport).fetchPending()
        let request = try XCTUnwrap(transport.requests.first)
        expectAuthorized(request, method: "GET", path: "/pending")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].kind, 1059)
        XCTAssertEqual(events[0].id, "abc")
        XCTAssertEqual(events[0].tags, [["p", "deadbeef"], ["t", "dpyc-approval"]])
        XCTAssertTrue(CourierBridgeDoctrine.carriesApprovalOnlyOuterTag(events[0].tags))
    }

    func testFetchPendingAcceptsBareArray() async throws {
        let transport = MockWatchifierTransport(status: 200, body: Data("[\(sampleEventJSON())]".utf8))
        let events = try await makeClient(transport).fetchPending()
        XCTAssertEqual(events.map(\.id), ["abc"])
    }

    func testPublishPostsSignedEventAndDecodesReceipt() async throws {
        let signed = Data(#"{"id":"evt1","kind":1059,"content":"cipher"}"#.utf8)
        let receipt = Data(#"{"ok":true,"event_id":"evt1","relay":"wss://relay.example"}"#.utf8)
        let transport = MockWatchifierTransport(status: 200, body: receipt)
        let pendingEventId = "pending-wrap-evt1"
        let result = try await makeClient(transport).publish(
            signedEventJSON: signed,
            relayURL: URL(string: "wss://relay.example")!,
            resolveEventId: pendingEventId
        )
        let request = try XCTUnwrap(transport.requests.first)
        expectAuthorized(request, method: "POST", path: "/publish")
        let body = try jsonObject(request)
        XCTAssertEqual(body["relay"] as? String, "wss://relay.example")
        let resolveId = try XCTUnwrap(body["resolve_event_id"])
        XCTAssertTrue(resolveId is String, "resolve_event_id must be the pending event id string, got \(type(of: resolveId))")
        XCTAssertFalse(resolveId is Bool)
        XCTAssertEqual(resolveId as? String, pendingEventId)
        let raw = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertNotNil(raw.range(
            of: #""resolve_event_id"\s*:\s*""# + pendingEventId + #"""#,
            options: .regularExpression
        ))
        XCTAssertNil(raw.range(of: #""resolve_event_id"\s*:\s*true\b"#, options: .regularExpression))
        XCTAssertNil(raw.range(of: #""resolve_event_id"\s*:\s*false\b"#, options: .regularExpression))
        let event = try XCTUnwrap(body["event"] as? [String: Any])
        XCTAssertEqual(event["id"] as? String, "evt1")
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.eventId, "evt1")
        XCTAssertEqual(result.relay, "wss://relay.example")
    }

    func testHTTPErrorDecodesCodeAndScrubsDeviceToken() async throws {
        let echoed = "token \(token) refused"
        let payload = Data("{\"error\":\"\(echoed)\",\"code\":\"denied\"}".utf8)
        let transport = MockWatchifierTransport(status: 403, body: payload)
        do {
            try await makeClient(transport).register(
                deviceToken: token,
                environment: .sandbox,
                bundleId: "com.example.watch",
                relays: []
            )
            XCTFail("expected HTTP error")
        } catch let error as WatchifierClientError {
            guard case .http(let status, let code, let message) = error else {
                return XCTFail("expected http, got \(error)")
            }
            XCTAssertEqual(status, 403)
            XCTAssertEqual(code, "denied")
            XCTAssertFalse(message.contains(token), "error text must not carry the full device token")
            XCTAssertTrue(message.contains("aabb…8899"))
            XCTAssertFalse((error.errorDescription ?? "").contains(token))
        }
    }

    func testInvalidDeviceTokenDoesNotEchoTheValue() async throws {
        let bogus = "not-a-token-and-not-hex"
        let transport = MockWatchifierTransport(status: 200, body: Data())
        do {
            try await makeClient(transport).unregister(deviceToken: bogus)
            XCTFail("expected rejection")
        } catch let error as WatchifierClientError {
            XCTAssertEqual(error, .invalidDeviceToken)
            XCTAssertFalse((error.errorDescription ?? "").contains(bogus))
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testInvalidSignedEventIsRejectedBeforeTheNetwork() async throws {
        let transport = MockWatchifierTransport(status: 200, body: Data())
        do {
            _ = try await makeClient(transport).publish(
                signedEventJSON: Data("[]".utf8),
                relayURL: URL(string: "wss://relay.example")!,
                resolveEventId: "pending-wrap-evt1"
            )
            XCTFail("expected rejection")
        } catch let error as WatchifierClientError {
            XCTAssertEqual(error, .invalidSignedEvent)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testPublishWithoutAPendingEventIdDoesNotSend() async throws {
        let transport = MockWatchifierTransport(status: 200, body: Data())
        let signed = Data(#"{"id":"evt1","kind":1059}"#.utf8)
        for missing in ["", "   "] {
            do {
                _ = try await makeClient(transport).publish(
                    signedEventJSON: signed,
                    relayURL: URL(string: "wss://relay.example")!,
                    resolveEventId: missing
                )
                XCTFail("expected rejection for \(missing.debugDescription)")
            } catch let error as WatchifierClientError {
                XCTAssertEqual(error, .missingResolveEventId)
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testMalformedPendingListIsADecodingError() async throws {
        let transport = MockWatchifierTransport(status: 200, body: Data("{\"events\":{}}".utf8))
        do {
            _ = try await makeClient(transport).fetchPending()
            XCTFail("expected decoding error")
        } catch let error as WatchifierClientError {
            guard case .decoding = error else {
                return XCTFail("expected decoding, got \(error)")
            }
        }
    }

    func testCancelledURLSessionIsNotATransportFailure() async {
        let transport = MockWatchifierTransport(status: 200, body: Data())
        transport.thrown = URLError(.cancelled)
        do {
            _ = try await makeClient(transport).fetchPending()
            XCTFail("expected cancellation")
        } catch let error as WatchifierClientError {
            XCTAssertEqual(error, .cancelled)
            XCTAssertFalse((error.errorDescription ?? "").contains("offline"))
            XCTAssertFalse((error.errorDescription ?? "").contains("connection"))
        } catch {
            XCTFail("expected WatchifierClientError.cancelled, got \(error)")
        }
    }

    func testCancellationErrorIsNotATransportFailure() async {
        let transport = MockWatchifierTransport(status: 200, body: Data())
        transport.thrown = CancellationError()
        do {
            _ = try await makeClient(transport).fetchPending()
            XCTFail("expected cancellation")
        } catch let error as WatchifierClientError {
            XCTAssertEqual(error, .cancelled)
        } catch {
            XCTFail("expected WatchifierClientError.cancelled, got \(error)")
        }
    }

    func testTimedOutURLSessionStaysATransportFailure() async {
        let transport = MockWatchifierTransport(status: 200, body: Data())
        transport.thrown = URLError(.timedOut)
        do {
            _ = try await makeClient(transport).fetchPending()
            XCTFail("expected transport failure")
        } catch let error as WatchifierClientError {
            guard case .transport = error else {
                return XCTFail("expected transport, got \(error)")
            }
            XCTAssertEqual(WatchWireFault.classify(error), .transient(error.errorDescription ?? ""))
        } catch {
            XCTFail("expected WatchifierClientError.transport, got \(error)")
        }
    }

    func testSignerFailureIsReportedWithoutSending() async throws {
        let transport = MockWatchifierTransport(status: 200, body: Data())
        let client = WatchifierClient(baseURL: base, transport: transport) { _ in
            throw TestSignerError.failed("could not sign")
        }
        do {
            _ = try await client.fetchPending()
            XCTFail("expected signer failure")
        } catch let error as WatchifierClientError {
            guard case .signerFailed(let message) = error else {
                return XCTFail("expected signerFailed, got \(error)")
            }
            XCTAssertEqual(message, "could not sign")
            XCTAssertFalse(message.contains("nsec"))
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: - Helpers

    private func makeClient(_ transport: MockWatchifierTransport) -> WatchifierClient {
        let authorization = header
        return WatchifierClient(baseURL: base, transport: transport) { _ in authorization }
    }

    private func expectAuthorized(_ request: URLRequest, method: String, path: String) {
        XCTAssertEqual(request.httpMethod, method)
        XCTAssertEqual(request.url?.path, path)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), header)
    }

    private func jsonObject(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func sampleEventJSON() -> String {
        """
        {"id":"abc","pubkey":"11","created_at":10,"kind":1059,"tags":[["p","deadbeef"],["t","dpyc-approval"]],"content":"cipher","sig":"sig"}
        """
    }
}

private enum TestSignerError: Error, LocalizedError, Sendable {
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .failed(let text): return text
        }
    }
}

private final class MockWatchifierTransport: WatchifierHTTPTransport, @unchecked Sendable {
    private let status: Int
    private let body: Data
    var thrown: Error?
    private(set) var requests: [URLRequest] = []

    init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let thrown { throw thrown }
        let url = request.url ?? URL(string: "https://watchifier.test")!
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, http)
    }
}

import XCTest
@testable import PricingStudioCore

/// The Watch used to register and poll `loadIdentities().first` only, and
/// `POST /publish` sent `resolve_event_id: true`. These tests pin the opposite:
/// every identity, the owning identity's NIP-98 header, the pending event id
/// as a string, and no second approve of that id.
final class WatchApprovalRosterTests: XCTestCase {

    private let token = "aabbccddeeff00112233445566778899"
    private let bundleId = "com.tollbooth.dpyc.PricingStudio.watchkitapp"
    private let relay = URL(string: "wss://relay.example")!
    private let firstNpub = "npub1aamuu-first-key"
    private let patronNpub = "npub1d9996-patron-key"
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testEveryIdentityRegistersPollsAndTheOwnerPublishesItsEventId() async throws {
        let firstTransport = ScriptedTransport()
        let patronTransport = ScriptedTransport()
        firstTransport.pendingBody = envelope([wrap(id: "pending-first-event")])
        patronTransport.pendingBody = envelope([wrap(id: "pending-patron-event")])
        let first = bridge(npub: firstNpub, transport: firstTransport)
        let patron = bridge(npub: patronNpub, transport: patronTransport)

        // `.first` was the wrong key. Both still have to register and be polled.
        let registered = await WatchApprovalRoster.registerAll(
            [first, patron],
            deviceToken: token,
            environment: .production,
            bundleId: bundleId,
            relays: [relay]
        )
        XCTAssertEqual(registered.registeredNpubs, [firstNpub, patronNpub])
        XCTAssertTrue(registered.failed.isEmpty)
        XCTAssertEqual(try authorization(firstTransport, path: "/register"), "Nostr \(firstNpub)")
        XCTAssertEqual(try authorization(patronTransport, path: "/register"), "Nostr \(patronNpub)")

        let report = await WatchApprovalRoster.poll([first, patron])
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertEqual(report.batches.map(\.ownerNpub), [firstNpub, patronNpub])
        let merged = WatchApprovalRoster.merge(report.batches, hiding: WatchResolvedEvents(), now: now)
        XCTAssertEqual(merged.map(\.event.id), ["pending-first-event", "pending-patron-event"])
        XCTAssertEqual(merged.map(\.ownerNpub), [firstNpub, patronNpub])

        let patronItem = try XCTUnwrap(merged.first { $0.event.id == "pending-patron-event" })
        let prepared = try WatchApprovalRoster.prepare(
            eventId: patronItem.event.id,
            ownerNpub: patronItem.ownerNpub,
            replyContent: reply(duration: "2h"),
            duration: "30d",
            resolved: WatchResolvedEvents(),
            submittingEventId: nil,
            now: now
        )
        XCTAssertEqual(prepared.ownerNpub, patronNpub)
        XCTAssertEqual(prepared.resolveEventId, "pending-patron-event")
        XCTAssertEqual(prepared.eventId, prepared.resolveEventId)
        let applied = try jsonStrings(prepared.replyContent)
        XCTAssertEqual(applied["cache_duration"], "30d")
        XCTAssertEqual(applied["confirm"], "approved")
        XCTAssertEqual(applied["nonce"], "bold-hawk-42")
        XCTAssertEqual(applied["rendezvous_relay"], relay.absoluteString)

        let owner = patronItem.ownerNpub == patron.npub ? patron : first
        _ = try await owner.publish(
            signedEventJSON: Data(#"{"id":"reply-1","kind":1059}"#.utf8),
            relayURL: relay,
            resolveEventId: prepared.resolveEventId
        )
        let publish = try request(patronTransport, path: "/publish")
        XCTAssertEqual(publish.value(forHTTPHeaderField: "Authorization"), "Nostr \(patronNpub)")
        let body = try jsonObject(publish)
        let resolveId = try XCTUnwrap(body["resolve_event_id"])
        XCTAssertTrue(
            resolveId is String,
            "resolve_event_id must be the pending event id string, got \(type(of: resolveId))"
        )
        XCTAssertFalse(resolveId is Bool)
        XCTAssertEqual(resolveId as? String, "pending-patron-event")
        let raw = String(decoding: publish.httpBody ?? Data(), as: UTF8.self)
        XCTAssertNotNil(raw.range(
            of: #""resolve_event_id"\s*:\s*"pending-patron-event""#,
            options: .regularExpression
        ))
        XCTAssertNil(raw.range(of: #""resolve_event_id"\s*:\s*true\b"#, options: .regularExpression))
        XCTAssertNil(raw.range(of: #""resolve_event_id"\s*:\s*false\b"#, options: .regularExpression))
        XCTAssertTrue(firstTransport.requests.allSatisfy { $0.url?.path != "/publish" })

        var resolved = WatchResolvedEvents(lifetime: 60)
        resolved.insert(prepared.eventId, now: now)
        let again = WatchApprovalRoster.merge(report.batches, hiding: resolved, now: now.addingTimeInterval(1))
        XCTAssertEqual(again.map(\.event.id), ["pending-first-event"])
        XCTAssertThrowsError(try WatchApprovalRoster.prepare(
            eventId: "pending-patron-event",
            ownerNpub: patronNpub,
            replyContent: reply(duration: "2h"),
            duration: "30d",
            resolved: resolved,
            submittingEventId: nil,
            now: now.addingTimeInterval(1)
        )) { error in
            XCTAssertEqual(error as? WatchApprovalRefusal, .alreadyResolved("pending-patron-event"))
        }
        XCTAssertEqual(requests(patronTransport, path: "/publish").count, 1)
    }

    func testMergeKeepsTheFirstOwnerAndDropsDuplicates() {
        let shared = wrap(id: "same-event")
        let batches = [
            WatchApprovalRoster.Batch(ownerNpub: firstNpub, events: [shared]),
            WatchApprovalRoster.Batch(ownerNpub: patronNpub, events: [shared, wrap(id: "only-patron")]),
        ]
        let merged = WatchApprovalRoster.merge(batches, hiding: WatchResolvedEvents(), now: now)
        XCTAssertEqual(merged.map(\.event.id), ["same-event", "only-patron"])
        XCTAssertEqual(merged.map(\.ownerNpub), [firstNpub, patronNpub])
    }

    func testResolvedIdExpiresAndCanBePolledAgain() {
        var resolved = WatchResolvedEvents(lifetime: 10)
        resolved.insert("evt", now: now)
        let batches = [WatchApprovalRoster.Batch(ownerNpub: patronNpub, events: [wrap(id: "evt")])]
        XCTAssertTrue(resolved.contains("evt", now: now.addingTimeInterval(9)))
        XCTAssertTrue(
            WatchApprovalRoster.merge(batches, hiding: resolved, now: now.addingTimeInterval(9)).isEmpty
        )
        XCTAssertFalse(resolved.contains("evt", now: now.addingTimeInterval(10)))
        XCTAssertEqual(
            WatchApprovalRoster.merge(batches, hiding: resolved, now: now.addingTimeInterval(10)).map(\.event.id),
            ["evt"]
        )
    }

    func testRegisterAndPollContinueWhenOneIdentityFails() async throws {
        let down = FakeBridge(npub: firstNpub)
        down.registerError = Down()
        down.fetchError = Down()
        let ok = FakeBridge(npub: patronNpub)
        ok.pending = [wrap(id: "from-patron")]

        let registered = await WatchApprovalRoster.registerAll(
            [down, ok],
            deviceToken: token,
            environment: .sandbox,
            bundleId: bundleId,
            relays: []
        )
        XCTAssertEqual(registered.registeredNpubs, [patronNpub])
        XCTAssertEqual(registered.failed.map(\.npub), [firstNpub])
        XCTAssertEqual(registered.failed.first?.message, "bridge down")
        XCTAssertEqual(down.registerCount, 1)
        XCTAssertEqual(ok.registerCount, 1)

        let report = await WatchApprovalRoster.poll([down, ok])
        XCTAssertEqual(report.failed.map(\.npub), [firstNpub])
        XCTAssertEqual(report.batches.map(\.ownerNpub), [patronNpub])
        XCTAssertEqual(report.batches.first?.events.map(\.id), ["from-patron"])
    }

    func testASecondRefreshPostsNoNewNotificationForTheSameEvent() {
        var notified = WatchNotifiedEvents(lifetime: 60)
        let pending = ["evt-true-flame-24"]
        let first = WatchApprovalRoster.eventIdsToNotify(pending, alreadyNotified: notified, now: now)
        XCTAssertEqual(first, pending)
        for id in first {
            notified.insert(id, now: now)
        }

        let second = WatchApprovalRoster.eventIdsToNotify(
            pending,
            alreadyNotified: notified,
            now: now.addingTimeInterval(30)
        )
        XCTAssertEqual(second, [], "a later refresh of the same event must not post again")

        let withNew = WatchApprovalRoster.eventIdsToNotify(
            pending + ["evt-new"],
            alreadyNotified: notified,
            now: now.addingTimeInterval(30)
        )
        XCTAssertEqual(withNew, ["evt-new"])
    }

    func testPrepareRefusesAnInFlightOrEmptyEventAndEnablesControls() throws {
        XCTAssertThrowsError(try WatchApprovalRoster.prepare(
            eventId: "   ",
            ownerNpub: patronNpub,
            replyContent: reply(duration: "2h"),
            duration: "1w",
            resolved: WatchResolvedEvents(),
            submittingEventId: nil,
            now: now
        )) { error in
            XCTAssertEqual(error as? WatchApprovalRefusal, .emptyEventId)
        }
        XCTAssertThrowsError(try WatchApprovalRoster.prepare(
            eventId: "pending-patron-event",
            ownerNpub: patronNpub,
            replyContent: reply(duration: "2h"),
            duration: "1w",
            resolved: WatchResolvedEvents(),
            submittingEventId: "pending-patron-event",
            now: now
        )) { error in
            XCTAssertEqual(error as? WatchApprovalRefusal, .alreadySubmitting("pending-patron-event"))
        }

        let fresh = WatchResolvedEvents()
        XCTAssertTrue(WatchApprovalRoster.approveEnabled(
            isExpired: false,
            submittingEventId: nil,
            eventId: "pending-patron-event",
            resolved: fresh,
            now: now
        ))
        XCTAssertFalse(WatchApprovalRoster.approveEnabled(
            isExpired: true,
            submittingEventId: nil,
            eventId: "pending-patron-event",
            resolved: fresh,
            now: now
        ))
        XCTAssertFalse(WatchApprovalRoster.approveEnabled(
            isExpired: false,
            submittingEventId: "pending-patron-event",
            eventId: "pending-patron-event",
            resolved: fresh,
            now: now
        ))
        XCTAssertFalse(WatchApprovalRoster.declineEnabled(
            submittingEventId: "pending-patron-event",
            eventId: "pending-patron-event",
            resolved: fresh,
            now: now
        ))
        XCTAssertTrue(WatchApprovalRoster.declineEnabled(
            submittingEventId: nil,
            eventId: "pending-patron-event",
            resolved: fresh,
            now: now
        ))
        var resolved = fresh
        resolved.insert("pending-patron-event", now: now)
        XCTAssertFalse(WatchApprovalRoster.approveEnabled(
            isExpired: false,
            submittingEventId: nil,
            eventId: "pending-patron-event",
            resolved: resolved,
            now: now
        ))
        XCTAssertFalse(WatchApprovalRoster.declineEnabled(
            submittingEventId: nil,
            eventId: "pending-patron-event",
            resolved: resolved,
            now: now
        ))
    }

    // MARK: - Fixtures

    private func bridge(npub: String, transport: ScriptedTransport) -> WatchifierIdentityBridge {
        let client = WatchifierClient(
            baseURL: URL(string: "https://watchifier.test")!,
            transport: transport
        ) { _ in "Nostr \(npub)" }
        return WatchifierIdentityBridge(npub: npub, client: client)
    }

    private func wrap(id: String) -> WatchifierWrappedEvent {
        WatchifierWrappedEvent(
            id: id,
            pubkey: "11",
            created_at: 1_700_000_000,
            kind: 1059,
            tags: [["p", "deadbeef"]],
            content: "cipher",
            sig: "sig"
        )
    }

    private func envelope(_ events: [WatchifierWrappedEvent]) -> Data {
        let encoded = events.map { event in
            """
            {"id":"\(event.id)","pubkey":"\(event.pubkey)","created_at":\(event.created_at),"kind":\(event.kind),"tags":[["p","deadbeef"]],"content":"\(event.content)","sig":"\(event.sig)"}
            """
        }.joined(separator: ",")
        return Data("{\"events\":[\(encoded)]}".utf8)
    }

    private func reply(duration: String) -> String {
        """
        {"cache_duration":"\(duration)","confirm":"approved","nonce":"bold-hawk-42","rendezvous_relay":"\(relay.absoluteString)"}
        """
    }

    private func requests(_ transport: ScriptedTransport, path: String) -> [URLRequest] {
        transport.requests.filter { $0.url?.path == path }
    }

    private func request(_ transport: ScriptedTransport, path: String) throws -> URLRequest {
        try XCTUnwrap(transport.requests.first { $0.url?.path == path })
    }

    private func authorization(_ transport: ScriptedTransport, path: String) throws -> String {
        try XCTUnwrap(request(transport, path: path).value(forHTTPHeaderField: "Authorization"))
    }

    private func jsonObject(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func jsonStrings(_ text: String) throws -> [String: String] {
        let data = try XCTUnwrap(text.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
    }
}

private struct Down: Error, LocalizedError {
    var errorDescription: String? { "bridge down" }
}

private final class FakeBridge: WatchIdentityBridge, @unchecked Sendable {
    let npub: String
    var registerCount = 0
    var pending: [WatchifierWrappedEvent] = []
    var registerError: Error?
    var fetchError: Error?

    init(npub: String) {
        self.npub = npub
    }

    func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {
        registerCount += 1
        if let registerError { throw registerError }
    }

    func fetchPending() async throws -> [WatchifierWrappedEvent] {
        if let fetchError { throw fetchError }
        return pending
    }

    func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt {
        WatchifierPublishReceipt(ok: true, eventId: resolveEventId, relay: relayURL.absoluteString)
    }
}

private final class ScriptedTransport: WatchifierHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    var pendingBody = Data("{\"events\":[]}".utf8)
    var publishBody = Data(#"{"ok":true,"event_id":"reply-1","relay":"wss://relay.example"}"#.utf8)

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        stored.append(request)
        let pendingBody = self.pendingBody
        let publishBody = self.publishBody
        lock.unlock()
        let path = request.url?.path ?? ""
        let body: Data
        if path.hasSuffix("/pending") {
            body = pendingBody
        } else if path.hasSuffix("/publish") {
            body = publishBody
        } else {
            body = Data(#"{"ok":true}"#.utf8)
        }
        let url = request.url ?? URL(string: "https://watchifier.test")!
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (body, http)
    }
}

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
            relays: [relay],
            spacing: 0
        )
        XCTAssertEqual(registered.registeredNpubs, [firstNpub, patronNpub])
        XCTAssertTrue(registered.failed.isEmpty)
        XCTAssertEqual(try authorization(firstTransport, path: "/register"), "Nostr \(firstNpub)")
        XCTAssertEqual(try authorization(patronTransport, path: "/register"), "Nostr \(patronNpub)")

        let report = await WatchApprovalRoster.poll([first, patron], spacing: 0)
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
            relays: [],
            spacing: 0
        )
        XCTAssertEqual(registered.registeredNpubs, [patronNpub])
        XCTAssertEqual(registered.failed.map(\.npub), [firstNpub])
        XCTAssertEqual(registered.failed.first?.message, "bridge down")
        XCTAssertEqual(down.registerCount, 1)
        XCTAssertEqual(ok.registerCount, 1)

        let report = await WatchApprovalRoster.poll([down, ok], spacing: 0)
        XCTAssertEqual(report.failed.map(\.npub), [firstNpub])
        XCTAssertEqual(report.batches.map(\.ownerNpub), [patronNpub])
        XCTAssertEqual(report.batches.first?.events.map(\.id), ["from-patron"])
        XCTAssertEqual(report.failed.first?.kind, .terminal)
    }

    func testCancelledFetchIsNotAFailureAndStopsBeforeSkippingAhead() async {
        // Pinned first against the old loop, which counted the cancel and
        // then fetched the next key. A suspension resumes that task with
        // Task.isCancelled still false, so the interrupted key was skipped.
        let earlier = FakeBridge(npub: firstNpub)
        earlier.pending = [wrap(id: "from-first")]
        let cancelled = FakeBridge(npub: patronNpub)
        cancelled.fetchError = URLError(.cancelled)
        let later = FakeBridge(npub: "npub1later-key")
        later.pending = [wrap(id: "from-later")]

        let report = await WatchApprovalRoster.poll([earlier, cancelled, later], spacing: 0)
        XCTAssertTrue(report.failed.isEmpty, "cancellation must not be a failure the face can show")
        XCTAssertEqual(report.cancelledCount, 1)
        XCTAssertEqual(cancelled.fetchCount, 2, "the interrupted key is tried again, not dropped")
        XCTAssertEqual(report.batches.map(\.ownerNpub), [firstNpub])
        XCTAssertEqual(later.fetchCount, 0, "a second cancel stops the pass instead of skipping the key")
        XCTAssertEqual(
            WatchPollPresentation.faceUpdate(
                failed: report.failed.map(\.fault),
                successfulKeyCount: report.batches.count,
                loadedItemCount: 0
            ),
            .clear
        )
        XCTAssertNil(
            WatchPollPresentation.replacementItems(successfulKeyCount: 0, merged: ["loaded"]),
            "a poll with no successful key must not replace items already on the wrist"
        )
    }

    func testAOneTimeCancellationIsRetriedAndTheKeyIsNotSkipped() async {
        let first = OnceBridge(npub: "npub1a", results: [.success([wrap(id: "a")])])
        let interrupted = OnceBridge(
            npub: "npub1b",
            results: [.failure(URLError(.cancelled)), .success([wrap(id: "b")])]
        )
        let last = OnceBridge(npub: "npub1c", results: [.success([wrap(id: "c")])])
        let report = await WatchApprovalRoster.poll([first, interrupted, last], spacing: 0)
        XCTAssertEqual(report.batches.map(\.ownerNpub), ["npub1a", "npub1b", "npub1c"])
        XCTAssertEqual(report.batches.map { $0.events.map(\.id) }, [["a"], ["b"], ["c"]])
        XCTAssertEqual(first.fetches, 1)
        XCTAssertEqual(interrupted.fetches, 2)
        XCTAssertEqual(last.fetches, 1)
        XCTAssertEqual(report.cancelledCount, 0)
        XCTAssertTrue(report.failed.isEmpty)
    }

    func testResumeFetchesOnlyUncoveredKeysAndIncludesTheInterruptedOne() async {
        let order = ["npub1a", "npub1b", "npub1c", "npub1d"]
        var coverage = WatchRosterCoverage(order: order)
        coverage.noteCovered("npub1a")
        coverage.noteCovered("npub1b")
        XCTAssertEqual(coverage.remaining, ["npub1c", "npub1d"])
        XCTAssertEqual(
            WatchApprovalTiming.resumeOrder(roster: order, covered: coverage.covered),
            ["npub1c", "npub1d"]
        )

        let bridges = order.map { OnceBridge(npub: $0, results: [.success([wrap(id: $0)])]) }
        let report = await WatchApprovalRoster.poll(bridges, spacing: 0, covered: coverage.covered)
        XCTAssertEqual(report.batches.map(\.ownerNpub), ["npub1c", "npub1d"])
        XCTAssertEqual(bridges[0].fetches, 0)
        XCTAssertEqual(bridges[1].fetches, 0)
        XCTAssertEqual(bridges[2].fetches, 1)
        XCTAssertEqual(bridges[3].fetches, 1)
    }

    func testHaltAfterTheMatchingBatchDoesNotFetchTheRest() async {
        let halt = WatchRosterHalt()
        let first = OnceBridge(npub: "npub1a", results: [.success([wrap(id: "a")])])
        let match = OnceBridge(npub: "npub1b", results: [.success([wrap(id: "pushed")])])
        let later = OnceBridge(npub: "npub1c", results: [.success([wrap(id: "c")])])
        let report = await WatchApprovalRoster.poll(
            [first, match, later],
            spacing: 0,
            halt: halt,
            onBatch: { batch in
                if batch.events.contains(where: { $0.id == "pushed" }) {
                    halt.stop()
                }
            }
        )
        XCTAssertEqual(report.batches.map(\.ownerNpub), ["npub1a", "npub1b"])
        XCTAssertEqual(later.fetches, 0)
        XCTAssertTrue(WatchApprovalTiming.stopRosterWhenEventFound)
    }

    func testInterruptStopsThePassBeforeTheNextKey() async {
        let interrupt = WatchPassInterrupt()
        let first = InterruptOnFetch(npub: "npub1a", interrupt: interrupt)
        let second = InterruptOnFetch(npub: "npub1b", interrupt: interrupt)
        let report = await WatchApprovalRoster.poll(
            [first, second],
            spacing: 0,
            interrupt: interrupt
        )
        XCTAssertEqual(first.fetches, 1)
        XCTAssertEqual(second.fetches, 0)
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertEqual(report.batches.map(\.ownerNpub), ["npub1a"])
    }

    func testCancellationErrorIsNotAFailure() async {
        let cancelled = FakeBridge(npub: firstNpub)
        cancelled.fetchError = CancellationError()
        let report = await WatchApprovalRoster.poll([cancelled], spacing: 0)
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertEqual(report.cancelledCount, 1)
        XCTAssertTrue(report.batches.isEmpty)
        XCTAssertEqual(
            WatchPollPresentation.followUp(successfulKeyCount: 0, failed: [], cancelledCount: 1),
            .retryTransport
        )
    }

    func testCancelledRegisterIsNotAFailureAndTheOtherKeyStillRegisters() async {
        let cancelled = FakeBridge(npub: firstNpub)
        cancelled.registerError = URLError(.cancelled)
        let ok = FakeBridge(npub: patronNpub)
        let report = await WatchApprovalRoster.registerAll(
            [cancelled, ok],
            deviceToken: token,
            environment: .production,
            bundleId: bundleId,
            relays: [],
            spacing: 0
        )
        XCTAssertEqual(report.registeredNpubs, [patronNpub])
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertEqual(report.cancelledCount, 1)
        XCTAssertEqual(cancelled.registerCount, 1)
        XCTAssertEqual(ok.registerCount, 1)
    }

    func testOneKeyTransportFailureStaysTransientAndKeepsTheOtherBatch() async {
        let down = FakeBridge(npub: firstNpub)
        down.fetchError = WatchifierClientError.transport(
            "The Internet connection appears to be offline."
        )
        let ok = FakeBridge(npub: patronNpub)
        ok.pending = [wrap(id: "from-patron")]
        let report = await WatchApprovalRoster.poll([down, ok], spacing: 0)
        XCTAssertEqual(report.failed.map(\.kind), [.transient])
        XCTAssertEqual(report.failed.map(\.npub), [firstNpub])
        XCTAssertEqual(report.batches.map(\.ownerNpub), [patronNpub])
        XCTAssertEqual(
            WatchPollPresentation.faceUpdate(
                failed: report.failed.map(\.fault),
                successfulKeyCount: report.batches.count,
                loadedItemCount: 0
            ),
            .clear
        )
        let kept = WatchPollPresentation.replacementItems(
            successfulKeyCount: report.batches.count,
            merged: report.batches.flatMap { $0.events.map(\.id) }
        )
        XCTAssertEqual(kept, ["from-patron"])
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

private struct ScriptedAttempt {
    var error: Error?
    var events: [WatchifierWrappedEvent]

    static func success(_ events: [WatchifierWrappedEvent]) -> ScriptedAttempt {
        ScriptedAttempt(error: nil, events: events)
    }

    static func failure(_ error: Error) -> ScriptedAttempt {
        ScriptedAttempt(error: error, events: [])
    }
}

private final class OnceBridge: WatchIdentityBridge, @unchecked Sendable {
    let npub: String
    var attempts: [ScriptedAttempt]
    var fetches = 0

    init(npub: String, results: [ScriptedAttempt]) {
        self.npub = npub
        self.attempts = results
    }

    func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {}

    func fetchPending() async throws -> [WatchifierWrappedEvent] {
        let index = min(fetches, max(attempts.count - 1, 0))
        fetches += 1
        let attempt = attempts[index]
        if let error = attempt.error { throw error }
        return attempt.events
    }

    func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt {
        WatchifierPublishReceipt(ok: true, eventId: resolveEventId, relay: relayURL.absoluteString)
    }
}

private final class InterruptOnFetch: WatchIdentityBridge, @unchecked Sendable {
    let npub: String
    let interrupt: WatchPassInterrupt
    var fetches = 0

    init(npub: String, interrupt: WatchPassInterrupt) {
        self.npub = npub
        self.interrupt = interrupt
    }

    func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {}

    func fetchPending() async throws -> [WatchifierWrappedEvent] {
        fetches += 1
        if npub == "npub1a" {
            interrupt.cancelRosterPass()
        }
        return []
    }

    func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt {
        WatchifierPublishReceipt(ok: true, eventId: resolveEventId, relay: relayURL.absoluteString)
    }
}

private struct Down: Error, LocalizedError {
    var errorDescription: String? { "bridge down" }
}

private final class FakeBridge: WatchIdentityBridge, @unchecked Sendable {
    let npub: String
    var registerCount = 0
    var fetchCount = 0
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
        fetchCount += 1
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
    private(set) var requests: [URLRequest] = []
    var pendingBody = Data("{\"events\":[]}".utf8)
    var publishBody = Data(#"{"ok":true,"event_id":"reply-1","relay":"wss://relay.example"}"#.utf8)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let pendingBody = self.pendingBody
        let publishBody = self.publishBody
        requests.append(request)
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

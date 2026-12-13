import XCTest
@testable import PricingStudioCore

/// One Watchifier call on the wire at a time, a gap inside a roster pass,
/// and a register ledger that survives a new process.
final class WatchWireSerializationTests: XCTestCase {

    private let token = "00112233445566778899aabbccddeeff"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRegisterAndPendingDoNotOverlap() async {
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        let guard_ = WatchTrafficGuard(now: { clock })
        let probe = Probe()
        let gate = Gate()
        let report = WatchApprovalRoster.RegistrationReport(registeredNpubs: ["npub"], failed: [])
        let poll = WatchApprovalRoster.PollReport(batches: [], failed: [])

        let leader = Task {
            await guard_.runRegister(key: "token") {
                await probe.enter("register")
                await gate.wait()
                await probe.leave("register")
                return report
            }
        }
        guard await until({ await probe.contains("enter register") }) else {
            await gate.openGate()
            return XCTFail("the register call did not take the wire")
        }
        let joiner = Task {
            await guard_.runPending {
                await probe.enter("pending")
                await probe.leave("pending")
                return poll
            }
        }
        guard await until({ await guard_.enteredPendingCount() >= 1 }) else {
            await gate.openGate()
            return XCTFail("the pending call did not arrive while register held the wire")
        }
        for _ in 0..<200 { await Task.yield() }
        let whileHeld = await probe.order
        XCTAssertEqual(whileHeld, ["enter register"], "pending must not start while register is on the wire, got \(whileHeld)")

        await gate.openGate()
        guard case .performed = await leader.value else {
            return XCTFail("the register that held the wire should be the one that ran")
        }
        guard case .performed = await joiner.value else {
            return XCTFail("pending should run once the register pass releases the wire")
        }
        let order = await probe.order
        XCTAssertEqual(order, ["enter register", "leave register", "enter pending", "leave pending"])
        let depth = await probe.maxDepth
        XCTAssertEqual(depth, 1)
    }

    func testPublishWaitsForThePendingPass() async {
        let instant = now
        let guard_ = WatchTrafficGuard(now: { instant })
        let probe = Probe()
        let gate = Gate()
        let poll = WatchApprovalRoster.PollReport(batches: [], failed: [])

        let leader = Task {
            await guard_.runPending {
                await probe.enter("pending")
                await gate.wait()
                await probe.leave("pending")
                return poll
            }
        }
        guard await until({ await probe.contains("enter pending") }) else {
            await gate.openGate()
            return XCTFail("the pending pass did not start")
        }
        let publish = Task {
            try await guard_.runExclusive {
                await probe.enter("publish")
                await probe.leave("publish")
            }
        }
        for _ in 0..<200 { await Task.yield() }
        let whileHeld = await probe.order
        XCTAssertEqual(whileHeld, ["enter pending"])
        await gate.openGate()
        _ = await leader.value
        try? await publish.value
        let order = await probe.order
        let depth = await probe.maxDepth
        XCTAssertEqual(order, ["enter pending", "leave pending", "enter publish", "leave publish"])
        XCTAssertEqual(depth, 1)
    }

    func testRosterSpacesEachRequestAndFetchesThePushedIdentityFirst() async {
        let gaps = Gaps()
        let probe = Probe()
        let first = OrderBridge(npub: "npub1first", probe: probe)
        let pushed = OrderBridge(npub: "npub1pushed", probe: probe)
        let last = OrderBridge(npub: "npub1last", probe: probe)
        pushed.events = [wrap(id: "pushed-event")]
        let report = await WatchApprovalRoster.poll(
            [first, last, pushed],
            leadingNpub: pushed.npub,
            spacing: CourierBridgeDoctrine.rosterRequestSpacing,
            sleep: { gap in await gaps.add(gap) },
            onBatch: { batch in
                await probe.enter("batch \(batch.ownerNpub)")
            }
        )
        let order = await probe.order
        XCTAssertEqual(order.first, "enter pending npub1pushed")
        guard let batchAt = order.firstIndex(of: "enter batch npub1pushed"),
              let nextAt = order.firstIndex(of: "enter pending npub1first") else {
            return XCTFail("the pushed identity's batch should arrive before the next identity, got \(order)")
        }
        XCTAssertLessThan(batchAt, nextAt)
        let recorded = await gaps.values
        XCTAssertEqual(recorded.count, 2, "three identities leave two gaps, not a gap before the first")
        for gap in recorded {
            XCTAssertGreaterThanOrEqual(gap, 0.25)
        }
        XCTAssertEqual(report.batches.map(\.ownerNpub), ["npub1pushed", "npub1first", "npub1last"])
        XCTAssertEqual(report.failed.count, 0)
        XCTAssertGreaterThanOrEqual(CourierBridgeDoctrine.rosterRequestSpacing, 0.25)
    }

    func testCancellingThePassDoesNotStartTheNextIdentity() async {
        let probe = Probe()
        let first = CancelBridge(npub: "npub1first", probe: probe)
        let second = CancelBridge(npub: "npub1second", probe: probe)
        let task = Task {
            await WatchApprovalRoster.poll([first, second], spacing: 0)
        }
        guard await until({ await probe.contains("enter npub1first") }) else {
            task.cancel()
            return XCTFail("the first identity did not start")
        }
        task.cancel()
        let report = await task.value
        let order = await probe.order
        XCTAssertFalse(order.contains("enter npub1second"), "a cancelled pass must not fetch the next identity, got \(order)")
        XCTAssertTrue(report.failed.isEmpty, "cancellation is not a failure")
        XCTAssertGreaterThanOrEqual(report.cancelledCount, 1)
    }

    func testRegisterLedgerSurvivesASecondLoad() {
        let name = "test.register.ledger.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let marked = WatchRegisterLedger.marking(["npub1a"], token: token.uppercased(), at: now, records: [])
        WatchRegisterLedger.save(marked, to: defaults)

        // A new launch is another read of the same defaults, not the array we just built.
        let loaded = WatchRegisterLedger.load(from: defaults)
        let soon = now.addingTimeInterval(60)
        XCTAssertEqual(
            WatchRegisterLedger.due(identities: ["npub1a", "npub1b"], token: token, now: soon, records: loaded),
            ["npub1b"],
            "the identity that succeeded is not posted again; the one that did not still is"
        )
        XCTAssertEqual(
            WatchRegisterLedger.due(identities: ["npub1a"], token: "ffeeddccbbaa99887766554433221100", now: soon, records: loaded),
            ["npub1a"],
            "a new device token registers again"
        )
        let expired = now.addingTimeInterval(WatchRegisterLedger.ttl)
        XCTAssertEqual(
            WatchRegisterLedger.due(identities: ["npub1a"], token: token, now: expired, records: loaded),
            ["npub1a"]
        )
        XCTAssertEqual(WatchRegisterLedger.ttl, 24 * 60 * 60)
    }

    private func wrap(id: String) -> WatchifierWrappedEvent {
        WatchifierWrappedEvent(
            id: id,
            pubkey: "11",
            created_at: 1_700_000_000,
            kind: 1059,
            tags: [],
            content: "cipher",
            sig: "sig"
        )
    }
}

private func until(_ ready: () async -> Bool) async -> Bool {
    for _ in 0..<20_000 {
        if await ready() { return true }
        await Task.yield()
    }
    return false
}

private actor Probe {
    private(set) var order: [String] = []
    private var depth = 0
    private(set) var maxDepth = 0

    func enter(_ name: String) {
        depth += 1
        if depth > maxDepth { maxDepth = depth }
        order.append("enter \(name)")
    }

    func leave(_ name: String) {
        depth -= 1
        order.append("leave \(name)")
    }

    func contains(_ name: String) -> Bool {
        order.contains(name)
    }
}

private actor Gate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    func openGate() {
        open = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

private actor Gaps {
    private(set) var values: [TimeInterval] = []

    func add(_ value: TimeInterval) {
        values.append(value)
    }
}

private final class OrderBridge: WatchIdentityBridge, @unchecked Sendable {
    let npub: String
    let probe: Probe
    var events: [WatchifierWrappedEvent] = []

    init(npub: String, probe: Probe) {
        self.npub = npub
        self.probe = probe
    }

    func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {
        await probe.enter("register \(npub)")
        await probe.leave("register \(npub)")
    }

    func fetchPending() async throws -> [WatchifierWrappedEvent] {
        await probe.enter("pending \(npub)")
        await probe.leave("pending \(npub)")
        return events
    }

    func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt {
        WatchifierPublishReceipt(ok: true, eventId: resolveEventId, relay: relayURL.absoluteString)
    }
}

private final class CancelBridge: WatchIdentityBridge, @unchecked Sendable {
    let npub: String
    let probe: Probe

    init(npub: String, probe: Probe) {
        self.npub = npub
        self.probe = probe
    }

    func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {}

    func fetchPending() async throws -> [WatchifierWrappedEvent] {
        await probe.enter(npub)
        try await Task.sleep(for: .seconds(5))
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

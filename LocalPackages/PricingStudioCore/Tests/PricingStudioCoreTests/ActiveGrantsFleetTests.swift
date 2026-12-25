import XCTest
@testable import PricingStudioCore

@MainActor
final class ActiveGrantsFleetTests: XCTestCase {

    func testParallelFanOutPublishesFastOperatorWhileSlowOperatorIsHeld() async {
        let fetcher = ScriptedGrantsFetcher(
            lists: [
                "fast": ActiveGrantsFixtures.sampleList,
                "slow": ActiveGrantsFixtures.emptyList,
            ],
            holdLists: ["slow"]
        )
        let survey = ActiveGrantsSurvey()
        let operators = [
            ActiveGrantsOperator(npub: "fast", name: "Fast", endpoint: "https://fast.example/mcp"),
            ActiveGrantsOperator(npub: "slow", name: "Slow", endpoint: "https://slow.example/mcp"),
        ]

        let refresh = Task {
            await survey.refresh(
                patronNpub: ActiveGrantsFixtures.samplePatronNpub,
                operators: operators,
                fetcher: fetcher
            )
        }

        await waitUntil { survey.states["fast"]?.grants != nil }
        XCTAssertEqual(survey.states["fast"]?.grants?.holderGrants.count, 2)
        XCTAssertEqual(survey.states["slow"], .loading)

        await fetcher.releaseList("slow")
        await refresh.value
        XCTAssertEqual(survey.states["slow"]?.grants?.grantCount, 0)
    }

    func testUnsupportedOlderOperatorDoesNotFailTheFleet() async {
        let fetcher = ScriptedGrantsFetcher(
            lists: [
                "new": ActiveGrantsFixtures.sampleList,
            ],
            failures: [
                "old": .unsupported,
                "broken": .message("MCP tool call failed: {\"success\":false}"),
            ]
        )
        let survey = ActiveGrantsSurvey()
        let operators = [
            ActiveGrantsOperator(npub: "new", name: "New", endpoint: "https://new.example/mcp"),
            ActiveGrantsOperator(npub: "old", name: "Old", endpoint: "https://old.example/mcp"),
            ActiveGrantsOperator(npub: "broken", name: "Broken", endpoint: "https://broken.example/mcp"),
        ]

        await survey.refresh(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            fetcher: fetcher
        )

        XCTAssertEqual(survey.states["new"]?.grants?.grantCount, 3)
        XCTAssertEqual(survey.states["old"], .unsupported)
        XCTAssertEqual(survey.states["broken"], .error(ActiveGrantsErrorCopy.loadFailed))
        if case .error(let message) = survey.states["broken"] {
            XCTAssertFalse(message.contains("{"))
        } else {
            XCTFail("broken operator should surface a short error")
        }
    }

    func testMultiSelectBatchesHoldersAndPeersPerOperator() {
        let selection: Set<GrantSelectionKey> = [
            .holder(operatorNpub: "op-b", holderId: "h2"),
            .peer(operatorNpub: "op-a", peerNpub: "npub1peerA"),
            .holder(operatorNpub: "op-a", holderId: "h1"),
            .holder(operatorNpub: "op-a", holderId: "h0"),
        ]
        let batches = ActiveGrantsSelection.batches(from: selection)
        XCTAssertEqual(batches.map(\.operatorNpub), ["op-a", "op-b"])
        XCTAssertEqual(batches[0].holderIds, ["h0", "h1"])
        XCTAssertEqual(batches[0].peerNpubs, ["npub1peerA"])
        XCTAssertEqual(batches[1].holderIds, ["h2"])
        XCTAssertEqual(batches[1].peerNpubs, [])
        XCTAssertTrue(batches[0].callsHolderRevoke)
        XCTAssertTrue(batches[0].callsPeerRevoke)
        XCTAssertFalse(batches[1].callsPeerRevoke)
    }

    func testSelectedRevokeFansOutPerOperatorAndRefreshesCounts() async {
        let fetcher = ScriptedGrantsFetcher(
            lists: [
                "op-a": ActiveGrantsFixtures.sampleList,
                "op-b": ActiveGrantsFixtures.sampleList,
            ]
        )
        let survey = ActiveGrantsSurvey()
        let operators = [
            ActiveGrantsOperator(npub: "op-a", name: "A", endpoint: "https://a.example/mcp"),
            ActiveGrantsOperator(npub: "op-b", name: "B", endpoint: "https://b.example/mcp"),
        ]
        await survey.refresh(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            fetcher: fetcher
        )

        let selection: Set<GrantSelectionKey> = [
            .holder(operatorNpub: "op-a", holderId: "holder-chipin-web"),
            .peer(operatorNpub: "op-a", peerNpub: ActiveGrantsFixtures.samplePeerNpub),
            .holder(operatorNpub: "op-b", holderId: "holder-studio-ipad"),
        ]
        let result = await survey.revoke(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            batches: ActiveGrantsSelection.batches(from: selection),
            fetcher: fetcher
        )

        XCTAssertEqual(result.revokedCount, 3)
        XCTAssertTrue(result.failedOperators.isEmpty)

        let holderCalls = await fetcher.holderRevokes
        let peerCalls = await fetcher.peerRevokes
        XCTAssertEqual(holderCalls.count, 2)
        XCTAssertEqual(peerCalls.count, 1)
        XCTAssertEqual(holderCalls.first { $0.operatorHint == "https://a.example/mcp" }?.holderIds, ["holder-chipin-web"])
        XCTAssertEqual(holderCalls.first { $0.operatorHint == "https://a.example/mcp" }?.revokeAll, false)
        XCTAssertEqual(peerCalls[0].peerNpubs, [ActiveGrantsFixtures.samplePeerNpub])
        XCTAssertEqual(holderCalls.first { $0.operatorHint == "https://b.example/mcp" }?.holderIds, ["holder-studio-ipad"])
    }

    func testPerOperatorRevokeAllCallsBothToolsWithRevokeAll() async {
        let fetcher = ScriptedGrantsFetcher(
            lists: ["op-a": ActiveGrantsFixtures.sampleList]
        )
        let survey = ActiveGrantsSurvey()
        let operators = [
            ActiveGrantsOperator(npub: "op-a", name: "A", endpoint: "https://a.example/mcp"),
        ]
        let result = await survey.revoke(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            batches: [ActiveGrantsSelection.revokeAllBatch(operatorNpub: "op-a")],
            fetcher: fetcher
        )

        XCTAssertEqual(result.revokedCount, 3)
        let holderCalls = await fetcher.holderRevokes
        let peerCalls = await fetcher.peerRevokes
        XCTAssertEqual(holderCalls.count, 1)
        XCTAssertEqual(peerCalls.count, 1)
        XCTAssertEqual(holderCalls[0].revokeAll, true)
        XCTAssertEqual(peerCalls[0].revokeAll, true)
        XCTAssertEqual(holderCalls[0].holderIds, [])
        XCTAssertEqual(peerCalls[0].peerNpubs, [])
    }

    func testFleetRevokeAllSkipsOperatorsWithoutActiveGrants() async {
        let fetcher = ScriptedGrantsFetcher(
            lists: [
                "live": ActiveGrantsFixtures.sampleList,
                "empty": ActiveGrantsFixtures.emptyList,
            ],
            failures: [
                "old": .unsupported,
            ]
        )
        let survey = ActiveGrantsSurvey()
        let operators = [
            ActiveGrantsOperator(npub: "live", name: "Live", endpoint: "https://live.example/mcp"),
            ActiveGrantsOperator(npub: "empty", name: "Empty", endpoint: "https://empty.example/mcp"),
            ActiveGrantsOperator(npub: "old", name: "Old", endpoint: "https://old.example/mcp"),
        ]
        await survey.refresh(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            fetcher: fetcher
        )

        let batches = ActiveGrantsSelection.fleetRevokeAllBatches(states: survey.states)
        XCTAssertEqual(batches.map(\.operatorNpub), ["live"])

        let result = await survey.revoke(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            batches: batches,
            fetcher: fetcher
        )
        XCTAssertEqual(result.affectedOperators, ["live"])
        let holderCalls = await fetcher.holderRevokes
        let peerCalls = await fetcher.peerRevokes
        XCTAssertEqual(holderCalls.count, 1)
        XCTAssertEqual(peerCalls.count, 1)
        XCTAssertTrue(holderCalls[0].revokeAll)
        XCTAssertTrue(peerCalls[0].revokeAll)
    }

    func testPartialRevokeFailureKeepsSuccessfulOperatorCount() async {
        let fetcher = ScriptedGrantsFetcher(
            lists: [
                "ok": ActiveGrantsFixtures.sampleList,
                "bad": ActiveGrantsFixtures.sampleList,
            ],
            revokeFailures: ["bad"]
        )
        let survey = ActiveGrantsSurvey()
        let operators = [
            ActiveGrantsOperator(npub: "ok", name: "OK", endpoint: "https://ok.example/mcp"),
            ActiveGrantsOperator(npub: "bad", name: "Bad", endpoint: "https://bad.example/mcp"),
        ]
        let result = await survey.revoke(
            patronNpub: ActiveGrantsFixtures.samplePatronNpub,
            operators: operators,
            batches: [
                ActiveGrantsSelection.revokeAllBatch(operatorNpub: "ok"),
                ActiveGrantsSelection.revokeAllBatch(operatorNpub: "bad"),
            ],
            fetcher: fetcher
        )
        XCTAssertEqual(result.revokedCount, 3)
        XCTAssertEqual(result.failedOperators, ["bad"])
        XCTAssertEqual(
            ActiveGrantsPresentation.revokeFeedback(
                revokedCount: result.revokedCount,
                failedOperators: result.failedOperators.count
            ),
            "Revoked 3 grants; 1 operator failed"
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ predicate: @escaping () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for survey update", file: file, line: line)
    }
}

private enum ScriptedGrantsError: Error, LocalizedError, Sendable {
    case unsupported
    case message(String)
    case missing

    var errorDescription: String? {
        switch self {
        case .unsupported: return ActiveGrantsErrorCopy.unsupportedLabel
        case .message(let text): return text
        case .missing: return "missing fixture"
        }
    }
}

private struct HolderRevokeCall: Equatable, Sendable {
    var operatorHint: String
    var holderIds: [String]
    var revokeAll: Bool
}

private struct PeerRevokeCall: Equatable, Sendable {
    var operatorHint: String
    var peerNpubs: [String]
    var revokeAll: Bool
}

private actor ScriptedGrantsFetcher: ActiveGrantsFetching {
    private let lists: [String: ListActiveGrantsResponse]
    private let failures: [String: ScriptedGrantsError]
    private let revokeFailures: Set<String>
    private var held: Set<String>
    private var released: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var holderRevokes: [HolderRevokeCall] = []
    private(set) var peerRevokes: [PeerRevokeCall] = []

    init(
        lists: [String: ListActiveGrantsResponse] = [:],
        holdLists: Set<String> = [],
        failures: [String: ScriptedGrantsError] = [:],
        revokeFailures: Set<String> = []
    ) {
        self.lists = lists
        self.held = holdLists
        self.failures = failures
        self.revokeFailures = revokeFailures
    }

    func listActiveGrants(endpointURL: URL, patronNpub: String) async throws -> ListActiveGrantsResponse {
        let key = nodeId(for: endpointURL)
        if held.contains(key), !released.contains(key) {
            await withCheckedContinuation { continuation in
                if released.contains(key) {
                    continuation.resume()
                } else {
                    waiters[key, default: []].append(continuation)
                }
            }
        }
        if let failure = failures[key] {
            if case .unsupported = failure {
                throw ActiveGrantsFetchError.unsupported
            }
            throw failure
        }
        guard let list = lists[key] else { throw ScriptedGrantsError.missing }
        return list
    }

    func revokeHolderGrants(
        endpointURL: URL,
        patronNpub: String,
        holderIds: [String],
        revokeAll: Bool
    ) async throws -> RevokeHolderGrantsResponse {
        let key = nodeId(for: endpointURL)
        holderRevokes.append(
            HolderRevokeCall(operatorHint: endpointURL.absoluteString, holderIds: holderIds, revokeAll: revokeAll)
        )
        if revokeFailures.contains(key) {
            throw ScriptedGrantsError.message("Couldn't revoke grants")
        }
        let list = lists[key] ?? ActiveGrantsFixtures.sampleList
        let ids = revokeAll ? list.holderGrants.map(\.holderId) : holderIds
        return RevokeHolderGrantsResponse(
            revokedHolderIds: ids,
            revokedAll: revokeAll,
            revokedCount: ids.count
        )
    }

    func revokePeerGrants(
        endpointURL: URL,
        patronNpub: String,
        peerNpubs: [String],
        revokeAll: Bool
    ) async throws -> RevokePeerGrantsResponse {
        let key = nodeId(for: endpointURL)
        peerRevokes.append(
            PeerRevokeCall(operatorHint: endpointURL.absoluteString, peerNpubs: peerNpubs, revokeAll: revokeAll)
        )
        if revokeFailures.contains(key) {
            throw ScriptedGrantsError.message("Couldn't revoke grants")
        }
        let list = lists[key] ?? ActiveGrantsFixtures.sampleList
        let ids = revokeAll ? list.peerGrants.map(\.peerNpub) : peerNpubs
        return RevokePeerGrantsResponse(
            revokedPeerNpubs: ids,
            revokedAll: revokeAll,
            revokedCount: ids.count
        )
    }

    func releaseList(_ nodeId: String) {
        released.insert(nodeId)
        let pending = waiters.removeValue(forKey: nodeId) ?? []
        for waiter in pending {
            waiter.resume()
        }
    }

    private func nodeId(for url: URL) -> String {
        url.host?.split(separator: ".").first.map(String.init) ?? url.absoluteString
    }
}

import XCTest
@testable import PricingStudioCore

@MainActor
final class TopologyVitalsRefreshTests: XCTestCase {

    func testFastEndpointPublishesWhileSlowEndpointIsStillInFlight() async {
        let fast = FleetObservabilityFixtures.sensedVitals(nodeId: "fast")
        let slow = FleetObservabilityFixtures.bleedVitals(nodeId: "slow")
        let fetcher = ScriptedTopologyFetcher(
            vitals: ["fast": fast, "slow": slow],
            holdVitals: ["slow"]
        )
        let survey = TopologyVitalsSurvey()
        let probes = [
            TopologyVitalsProbe(nodeId: "fast", endpointURL: URL(string: "https://fast.example/mcp"), role: .operator),
            TopologyVitalsProbe(nodeId: "slow", endpointURL: URL(string: "https://slow.example/mcp"), role: .operator),
        ]

        let refresh = Task {
            await survey.refresh(
                probes: probes,
                vendorSpendTarget: nil,
                forceVendorRefresh: false,
                fetcher: fetcher
            )
        }

        await waitUntil { survey.vitalsByNpub["fast"] != nil }
        XCTAssertEqual(survey.vitalsByNpub["fast"], fast)
        XCTAssertNil(survey.vitalsByNpub["slow"])
        XCTAssertEqual(survey.fleetSnapshot.selfSensingCount, 1)
        XCTAssertEqual(
            survey.fleetSnapshot.burnSatsPerDay,
            fast.burnSatsPerDay,
            accuracy: 0.01
        )

        await fetcher.releaseVitals("slow")
        await refresh.value

        XCTAssertEqual(survey.vitalsByNpub["slow"], slow)
        XCTAssertEqual(survey.fleetSnapshot.selfSensingCount, 2)
    }

    func testVendorSpendResolvesWithoutWaitingOnSlowServiceStatus() async {
        let slow = FleetObservabilityFixtures.sensedVitals(nodeId: "slow")
        let snapshot = FleetObservabilityFixtures.sampleVendorSpend()
        let fetcher = ScriptedTopologyFetcher(
            vitals: ["slow": slow],
            holdVitals: ["slow"],
            vendorSpend: snapshot
        )
        let survey = TopologyVitalsSurvey()
        let probes = [
            TopologyVitalsProbe(nodeId: "slow", endpointURL: URL(string: "https://slow.example/mcp"), role: .operator),
        ]
        let target = TopologyVendorSpendTarget(
            authorityNpub: "npub1authority",
            authorityURL: URL(string: "https://authority.example/mcp")!
        )

        let refresh = Task {
            await survey.refresh(
                probes: probes,
                vendorSpendTarget: target,
                forceVendorRefresh: false,
                fetcher: fetcher
            )
        }

        await waitUntil { survey.vendorSpend != nil }
        XCTAssertEqual(survey.vendorSpend, snapshot)
        XCTAssertNil(survey.vitalsByNpub["slow"])
        XCTAssertFalse(survey.vendorSpendUnavailable)

        await fetcher.releaseVitals("slow")
        await refresh.value
        XCTAssertEqual(survey.vitalsByNpub["slow"], slow)
    }

    func testSupersededRefreshDoesNotOverwriteFresherResults() async {
        let stale = FleetObservabilityFixtures.bleedVitals(nodeId: "node")
        let fresh = FleetObservabilityFixtures.sensedVitals(nodeId: "node")
        let staleFetcher = ScriptedTopologyFetcher(
            vitals: ["node": stale],
            holdVitals: ["node"]
        )
        let freshFetcher = ScriptedTopologyFetcher(vitals: ["node": fresh])
        let survey = TopologyVitalsSurvey()
        let probes = [
            TopologyVitalsProbe(nodeId: "node", endpointURL: URL(string: "https://node.example/mcp"), role: .operator),
        ]

        let staleRefresh = Task {
            await survey.refresh(
                probes: probes,
                vendorSpendTarget: nil,
                forceVendorRefresh: false,
                fetcher: staleFetcher
            )
        }

        await staleFetcher.waitUntilHeld("node")

        await survey.refresh(
            probes: probes,
            vendorSpendTarget: nil,
            forceVendorRefresh: false,
            fetcher: freshFetcher
        )
        XCTAssertEqual(survey.vitalsByNpub["node"], fresh)

        await staleFetcher.releaseVitals("node")
        await staleRefresh.value

        XCTAssertEqual(survey.vitalsByNpub["node"], fresh)
        XCTAssertEqual(
            survey.fleetSnapshot.burnSatsPerDay,
            fresh.burnSatsPerDay,
            accuracy: 0.01
        )
    }

    func testCancelledRefreshDoesNotWriteLateResults() async {
        let late = FleetObservabilityFixtures.sensedVitals(nodeId: "late")
        let fetcher = ScriptedTopologyFetcher(
            vitals: ["late": late],
            holdVitals: ["late"]
        )
        let survey = TopologyVitalsSurvey()
        let probes = [
            TopologyVitalsProbe(nodeId: "late", endpointURL: URL(string: "https://late.example/mcp"), role: .operator),
        ]

        let refresh = Task {
            await survey.refresh(
                probes: probes,
                vendorSpendTarget: nil,
                forceVendorRefresh: false,
                fetcher: fetcher
            )
        }

        await fetcher.waitUntilHeld("late")
        refresh.cancel()
        survey.invalidate()
        await fetcher.releaseVitals("late")
        await refresh.value

        XCTAssertNil(survey.vitalsByNpub["late"])
        XCTAssertEqual(survey.fleetSnapshot.selfSensingCount, 0)
    }

    func testAutomaticSurveyHonorsVendorSpendCache() async {
        let snapshot = FleetObservabilityFixtures.sampleVendorSpend()
        let fetcher = ScriptedTopologyFetcher(vitals: [:], vendorSpend: snapshot)
        let survey = TopologyVitalsSurvey()
        let target = TopologyVendorSpendTarget(
            authorityNpub: "npub1authority",
            authorityURL: URL(string: "https://authority.example/mcp")!
        )

        await survey.refresh(
            probes: [],
            vendorSpendTarget: target,
            forceVendorRefresh: AuthorityReadRefresh.forceRefresh(for: .automatic),
            fetcher: fetcher
        )

        let recorded = await fetcher.recordedForceRefresh
        XCTAssertEqual(survey.vendorSpend, snapshot)
        XCTAssertEqual(recorded, [false])
    }

    func testManualSurveyForceRefreshesVendorSpend() async {
        let snapshot = FleetObservabilityFixtures.sampleVendorSpend()
        let fetcher = ScriptedTopologyFetcher(vitals: [:], vendorSpend: snapshot)
        let survey = TopologyVitalsSurvey()
        let target = TopologyVendorSpendTarget(
            authorityNpub: "npub1authority",
            authorityURL: URL(string: "https://authority.example/mcp")!
        )

        await survey.refresh(
            probes: [],
            vendorSpendTarget: target,
            forceVendorRefresh: AuthorityReadRefresh.forceRefresh(for: .manual),
            fetcher: fetcher
        )

        let recorded = await fetcher.recordedForceRefresh
        XCTAssertEqual(recorded, [true])
    }

    func testStandaloneVendorSpendRefreshHonorsForceFlag() async {
        let snapshot = FleetObservabilityFixtures.sampleVendorSpend()
        let fetcher = ScriptedTopologyFetcher(vitals: [:], vendorSpend: snapshot)
        let survey = TopologyVitalsSurvey()
        let target = TopologyVendorSpendTarget(
            authorityNpub: "npub1authority",
            authorityURL: URL(string: "https://authority.example/mcp")!
        )

        await survey.refreshVendorSpend(
            target: target,
            forceRefresh: AuthorityReadRefresh.forceRefresh(for: .automatic),
            fetcher: fetcher
        )
        await survey.refreshVendorSpend(
            target: target,
            forceRefresh: AuthorityReadRefresh.forceRefresh(for: .manual),
            fetcher: fetcher
        )
        await survey.refreshVendorSpend(
            target: target,
            forceRefresh: AuthorityReadRefresh.forceRefresh(for: .credentialsChanged),
            fetcher: fetcher
        )

        let recorded = await fetcher.recordedForceRefresh
        XCTAssertEqual(recorded, [false, true, true])
    }

    func testOperatorWithoutEndpointIsUnsensedImmediately() async {
        let survey = TopologyVitalsSurvey()
        let fetcher = ScriptedTopologyFetcher(vitals: [:])
        await survey.refresh(
            probes: [
                TopologyVitalsProbe(nodeId: "offline", endpointURL: nil, role: .operator),
            ],
            vendorSpendTarget: nil,
            forceVendorRefresh: false,
            fetcher: fetcher
        )
        XCTAssertEqual(
            survey.vitalsByNpub["offline"],
            .unsensed(nodeId: "offline", reachable: false)
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for survey update", file: file, line: line)
    }
}

/// Scripted fetcher that can hold selected `service_status` reads until the
/// test releases them, proving incremental publish rather than end-of-batch.
private actor ScriptedTopologyFetcher: TopologyVitalsFetching {
    private let vitals: [String: NodeVitals]
    private let vendorSpend: VendorSpendSnapshot?
    private var held: Set<String>
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var holdObservers: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var released: Set<String> = []
    private(set) var recordedForceRefresh: [Bool] = []

    init(
        vitals: [String: NodeVitals],
        holdVitals: Set<String> = [],
        vendorSpend: VendorSpendSnapshot? = nil
    ) {
        self.vitals = vitals
        self.held = holdVitals
        self.vendorSpend = vendorSpend
    }

    func fetchServiceStatus(endpointURL: URL, nodeId: String) async throws -> NodeVitals {
        if held.contains(nodeId), !released.contains(nodeId) {
            notifyHoldObservers(nodeId)
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if released.contains(nodeId) {
                        continuation.resume()
                    } else {
                        waiters[nodeId, default: []].append(continuation)
                    }
                }
            } onCancel: {
                Task { await self.releaseVitals(nodeId) }
            }
        }
        try Task.checkCancellation()
        guard let value = vitals[nodeId] else {
            throw ScriptedFetchError.missing
        }
        return value
    }

    func fetchVendorSpend(
        authorityURL: URL,
        authorityNpub: String,
        forceRefresh: Bool
    ) async throws -> VendorSpendSnapshot {
        recordedForceRefresh.append(forceRefresh)
        guard let vendorSpend else { throw ScriptedFetchError.missing }
        return vendorSpend
    }

    func releaseVitals(_ nodeId: String) {
        released.insert(nodeId)
        let pending = waiters.removeValue(forKey: nodeId) ?? []
        for waiter in pending {
            waiter.resume()
        }
    }

    func waitUntilHeld(_ nodeId: String) async {
        if waiters[nodeId]?.isEmpty == false { return }
        await withCheckedContinuation { continuation in
            holdObservers[nodeId, default: []].append(continuation)
        }
    }

    private func notifyHoldObservers(_ nodeId: String) {
        let observers = holdObservers.removeValue(forKey: nodeId) ?? []
        for observer in observers {
            observer.resume()
        }
    }
}

private enum ScriptedFetchError: Error {
    case missing
}

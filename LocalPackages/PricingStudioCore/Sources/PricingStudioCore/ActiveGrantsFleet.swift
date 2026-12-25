import Foundation

/// One operator in the Patron's fleet that can list and revoke grants.
public struct ActiveGrantsOperator: Equatable, Sendable, Identifiable {
    public var npub: String
    public var name: String
    public var endpoint: String

    public var id: String { npub }

    public init(npub: String, name: String, endpoint: String) {
        self.npub = npub
        self.name = name
        self.endpoint = endpoint
    }

    public var endpointURL: URL? { URL(string: endpoint) }
}

/// Per-operator load state for `list_active_grants`.
public enum ActiveGrantsOperatorState: Equatable, Sendable {
    case loading
    case loaded(ListActiveGrantsResponse)
    case unsupported
    case error(String)

    public var grants: ListActiveGrantsResponse? {
        if case .loaded(let response) = self { return response }
        return nil
    }

    public var hasActiveGrants: Bool {
        grants?.hasActiveGrants == true
    }
}

/// A selected holder or peer grant, scoped to the operator that issued it.
public enum GrantSelectionKey: Hashable, Sendable {
    case holder(operatorNpub: String, holderId: String)
    case peer(operatorNpub: String, peerNpub: String)

    public var operatorNpub: String {
        switch self {
        case .holder(let operatorNpub, _), .peer(let operatorNpub, _):
            return operatorNpub
        }
    }
}

/// One operator's share of a multi-select revoke.
public struct OperatorRevokeBatch: Equatable, Sendable {
    public var operatorNpub: String
    public var holderIds: [String]
    public var peerNpubs: [String]
    public var revokeAllHolders: Bool
    public var revokeAllPeers: Bool

    public init(
        operatorNpub: String,
        holderIds: [String] = [],
        peerNpubs: [String] = [],
        revokeAllHolders: Bool = false,
        revokeAllPeers: Bool = false
    ) {
        self.operatorNpub = operatorNpub
        self.holderIds = holderIds
        self.peerNpubs = peerNpubs
        self.revokeAllHolders = revokeAllHolders
        self.revokeAllPeers = revokeAllPeers
    }

    public var callsHolderRevoke: Bool { revokeAllHolders || !holderIds.isEmpty }
    public var callsPeerRevoke: Bool { revokeAllPeers || !peerNpubs.isEmpty }
}

/// Outcome of one operator's revoke pass.
public struct OperatorRevokeOutcome: Equatable, Sendable {
    public var operatorNpub: String
    public var revokedCount: Int
    public var failed: Bool
    public var message: String?

    public init(
        operatorNpub: String,
        revokedCount: Int = 0,
        failed: Bool = false,
        message: String? = nil
    ) {
        self.operatorNpub = operatorNpub
        self.revokedCount = revokedCount
        self.failed = failed
        self.message = message
    }
}

/// Combined result of a multi-operator revoke.
public struct ActiveGrantsRevokeResult: Equatable, Sendable {
    public var outcomes: [OperatorRevokeOutcome]

    public init(outcomes: [OperatorRevokeOutcome] = []) {
        self.outcomes = outcomes
    }

    public var revokedCount: Int { outcomes.reduce(0) { $0 + $1.revokedCount } }
    public var failedOperators: [String] { outcomes.filter(\.failed).map(\.operatorNpub) }
    public var affectedOperators: [String] { outcomes.map(\.operatorNpub) }
}

/// Groups a mixed holder/peer selection into one batch per operator.
public enum ActiveGrantsSelection {
    public static func batches(from selection: Set<GrantSelectionKey>) -> [OperatorRevokeBatch] {
        var holders: [String: [String]] = [:]
        var peers: [String: [String]] = [:]
        for key in selection {
            switch key {
            case .holder(let operatorNpub, let holderId):
                holders[operatorNpub, default: []].append(holderId)
            case .peer(let operatorNpub, let peerNpub):
                peers[operatorNpub, default: []].append(peerNpub)
            }
        }
        let operators = Set(holders.keys).union(peers.keys).sorted()
        return operators.map { npub in
            OperatorRevokeBatch(
                operatorNpub: npub,
                holderIds: (holders[npub] ?? []).sorted(),
                peerNpubs: (peers[npub] ?? []).sorted()
            )
        }
    }

    public static func revokeAllBatch(operatorNpub: String) -> OperatorRevokeBatch {
        OperatorRevokeBatch(
            operatorNpub: operatorNpub,
            revokeAllHolders: true,
            revokeAllPeers: true
        )
    }

    /// Operators that currently show at least one holder or peer grant.
    public static func operatorsWithActiveGrants(
        states: [String: ActiveGrantsOperatorState]
    ) -> [String] {
        states.compactMap { npub, state in
            state.hasActiveGrants ? npub : nil
        }.sorted()
    }

    public static func fleetRevokeAllBatches(
        states: [String: ActiveGrantsOperatorState]
    ) -> [OperatorRevokeBatch] {
        operatorsWithActiveGrants(states: states).map(revokeAllBatch(operatorNpub:))
    }

    /// Drop keys whose grant is no longer listed after a refresh.
    public static func pruned(
        _ selection: Set<GrantSelectionKey>,
        states: [String: ActiveGrantsOperatorState]
    ) -> Set<GrantSelectionKey> {
        selection.filter { key in
            guard let grants = states[key.operatorNpub]?.grants else { return false }
            switch key {
            case .holder(_, let holderId):
                return grants.holderGrants.contains { $0.holderId == holderId }
            case .peer(_, let peerNpub):
                return grants.peerGrants.contains { $0.peerNpub == peerNpub }
            }
        }
    }
}

/// Async seam for the three Patron grant tools. Production uses MCP signed
/// with the Patron Keychain key; tests inject a scripted fetcher.
public protocol ActiveGrantsFetching: Sendable {
    func listActiveGrants(endpointURL: URL, patronNpub: String) async throws -> ListActiveGrantsResponse
    func revokeHolderGrants(
        endpointURL: URL,
        patronNpub: String,
        holderIds: [String],
        revokeAll: Bool
    ) async throws -> RevokeHolderGrantsResponse
    func revokePeerGrants(
        endpointURL: URL,
        patronNpub: String,
        peerNpubs: [String],
        revokeAll: Bool
    ) async throws -> RevokePeerGrantsResponse
}

/// Parallel fleet fan-out for listing and revoking Patron grants.
/// Each operator publishes as soon as its `list_active_grants` returns so
/// one slow or unsupported wheel cannot stall the rest of the pane.
@MainActor
public final class ActiveGrantsSurvey {
    public private(set) var states: [String: ActiveGrantsOperatorState] = [:]
    public private(set) var generation: Int = 0

    public init() {}

    public func reset() {
        generation += 1
        states = [:]
    }

    public func refresh(
        patronNpub: String,
        operators: [ActiveGrantsOperator],
        fetcher: any ActiveGrantsFetching,
        only operatorNpubs: Set<String>? = nil,
        onChange: (@MainActor () -> Void)? = nil
    ) async {
        generation += 1
        let token = generation

        func isCurrent() -> Bool {
            token == generation && !Task.isCancelled
        }

        let targets = operators.filter { op in
            guard op.endpointURL != nil else { return false }
            if let operatorNpubs { return operatorNpubs.contains(op.npub) }
            return true
        }

        if operatorNpubs == nil {
            let keep = Set(targets.map(\.npub))
            states = states.filter { keep.contains($0.key) }
        }

        for op in operators where op.endpointURL == nil {
            if operatorNpubs == nil || operatorNpubs?.contains(op.npub) == true {
                states[op.npub] = .error("No MCP endpoint")
            }
        }

        for op in targets {
            states[op.npub] = .loading
        }
        onChange?()

        await withTaskGroup(of: (String, ActiveGrantsOperatorState).self) { group in
            for op in targets {
                guard let url = op.endpointURL else { continue }
                let npub = op.npub
                group.addTask {
                    do {
                        let response = try await fetcher.listActiveGrants(
                            endpointURL: url,
                            patronNpub: patronNpub
                        )
                        return (npub, .loaded(response))
                    } catch is CancellationError {
                        return (npub, .error(ActiveGrantsErrorCopy.loadFailed))
                    } catch {
                        if ActiveGrantsErrorCopy.isUnsupported(error) {
                            return (npub, .unsupported)
                        }
                        return (npub, .error(ActiveGrantsErrorCopy.display(error)))
                    }
                }
            }

            for await (npub, state) in group {
                guard isCurrent() else { continue }
                states[npub] = state
                onChange?()
            }
        }
    }

    public func revoke(
        patronNpub: String,
        operators: [ActiveGrantsOperator],
        batches: [OperatorRevokeBatch],
        fetcher: any ActiveGrantsFetching
    ) async -> ActiveGrantsRevokeResult {
        let byNpub = Dictionary(uniqueKeysWithValues: operators.map { ($0.npub, $0) })
        let outcomes = await withTaskGroup(of: OperatorRevokeOutcome.self) { group in
            for batch in batches {
                group.addTask {
                    await Self.revokeBatch(
                        batch,
                        patronNpub: patronNpub,
                        operator: byNpub[batch.operatorNpub],
                        fetcher: fetcher
                    )
                }
            }
            var collected: [OperatorRevokeOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected.sorted { $0.operatorNpub < $1.operatorNpub }
        }
        return ActiveGrantsRevokeResult(outcomes: outcomes)
    }

    private static func revokeBatch(
        _ batch: OperatorRevokeBatch,
        patronNpub: String,
        operator op: ActiveGrantsOperator?,
        fetcher: any ActiveGrantsFetching
    ) async -> OperatorRevokeOutcome {
        guard let op, let url = op.endpointURL else {
            return OperatorRevokeOutcome(
                operatorNpub: batch.operatorNpub,
                failed: true,
                message: "No MCP endpoint"
            )
        }

        async let holders: RevokePart = {
            guard batch.callsHolderRevoke else { return .count(0) }
            do {
                let response = try await fetcher.revokeHolderGrants(
                    endpointURL: url,
                    patronNpub: patronNpub,
                    holderIds: batch.holderIds,
                    revokeAll: batch.revokeAllHolders
                )
                return .count(response.revokedCount)
            } catch {
                return .failed(ActiveGrantsErrorCopy.display(error, fallback: ActiveGrantsErrorCopy.revokeFailed))
            }
        }()

        async let peers: RevokePart = {
            guard batch.callsPeerRevoke else { return .count(0) }
            do {
                let response = try await fetcher.revokePeerGrants(
                    endpointURL: url,
                    patronNpub: patronNpub,
                    peerNpubs: batch.peerNpubs,
                    revokeAll: batch.revokeAllPeers
                )
                return .count(response.revokedCount)
            } catch {
                return .failed(ActiveGrantsErrorCopy.display(error, fallback: ActiveGrantsErrorCopy.revokeFailed))
            }
        }()

        let holderResult = await holders
        let peerResult = await peers
        var revoked = 0
        var failure: String?
        switch holderResult {
        case .count(let count): revoked += count
        case .failed(let message): failure = message
        }
        switch peerResult {
        case .count(let count): revoked += count
        case .failed(let message): failure = message
        }
        return OperatorRevokeOutcome(
            operatorNpub: batch.operatorNpub,
            revokedCount: revoked,
            failed: failure != nil,
            message: failure
        )
    }
}

private enum RevokePart: Sendable {
    case count(Int)
    case failed(String)
}

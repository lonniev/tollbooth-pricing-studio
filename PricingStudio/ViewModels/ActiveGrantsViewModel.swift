import Foundation
import PricingStudioCore

@MainActor
@Observable
final class ActiveGrantsViewModel {
    private(set) var operators: [ActiveGrantsOperator] = []
    private(set) var states: [String: ActiveGrantsOperatorState] = [:]
    var selection: Set<GrantSelectionKey> = []
    private(set) var isRevoking = false
    private(set) var feedback: String?
    private(set) var loadedForNpub: String?

    private let survey = ActiveGrantsSurvey()
    private let fetcher: any ActiveGrantsFetching
    private var loadGate = PatronAccountLoadGate()

    init(fetcher: any ActiveGrantsFetching = MCPActiveGrantsFetcher()) {
        self.fetcher = fetcher
    }

    var selectedCount: Int { selection.count }

    var hasAnyActiveGrants: Bool {
        states.values.contains { $0.hasActiveGrants }
    }

    func load(patronNpub: String, sources: [InvoiceSource]) async {
        if loadGate.npub != patronNpub {
            selection = []
            feedback = nil
            survey.reset()
            states = [:]
        }
        loadGate.activate(npub: patronNpub)
        let token = loadGate.generation
        operators = sources.map { source in
            ActiveGrantsOperator(
                npub: source.npub,
                name: source.displayName,
                endpoint: source.mcpEndpointURL ?? ""
            )
        }
        loadedForNpub = patronNpub
        await survey.refresh(
            patronNpub: patronNpub,
            operators: operators,
            fetcher: fetcher
        ) { [weak self] in
            self?.publishSurvey()
        }
        guard loadGate.accepts(npub: patronNpub, generation: token) else { return }
        publishSurvey()
        pruneSelection()
    }

    func refresh(patronNpub: String, sources: [InvoiceSource], only operatorNpubs: Set<String>? = nil) async {
        if operatorNpubs == nil {
            await load(patronNpub: patronNpub, sources: sources)
            return
        }
        guard loadGate.npub == patronNpub else { return }
        let token = loadGate.generation
        await survey.refresh(
            patronNpub: patronNpub,
            operators: operators,
            fetcher: fetcher,
            only: operatorNpubs
        ) { [weak self] in
            self?.publishSurvey()
        }
        guard loadGate.accepts(npub: patronNpub, generation: token) else { return }
        publishSurvey()
        pruneSelection()
    }

    func toggle(_ key: GrantSelectionKey) {
        if selection.contains(key) {
            selection.remove(key)
        } else {
            selection.insert(key)
        }
    }

    func isSelected(_ key: GrantSelectionKey) -> Bool {
        selection.contains(key)
    }

    func revokeSelected(patronNpub: String, sources: [InvoiceSource]) async {
        let batches = ActiveGrantsSelection.batches(from: selection)
        await revoke(patronNpub: patronNpub, sources: sources, batches: batches)
    }

    func revokeAll(operatorNpub: String, patronNpub: String, sources: [InvoiceSource]) async {
        await revoke(
            patronNpub: patronNpub,
            sources: sources,
            batches: [ActiveGrantsSelection.revokeAllBatch(operatorNpub: operatorNpub)]
        )
    }

    func revokeAllFleet(patronNpub: String, sources: [InvoiceSource]) async {
        let batches = ActiveGrantsSelection.fleetRevokeAllBatches(states: states)
        await revoke(patronNpub: patronNpub, sources: sources, batches: batches)
    }

    private func revoke(
        patronNpub: String,
        sources: [InvoiceSource],
        batches: [OperatorRevokeBatch]
    ) async {
        guard !batches.isEmpty else { return }
        isRevoking = true
        feedback = nil
        let result = await survey.revoke(
            patronNpub: patronNpub,
            operators: operators,
            batches: batches,
            fetcher: fetcher
        )
        feedback = ActiveGrantsPresentation.revokeFeedback(
            revokedCount: result.revokedCount,
            failedOperators: result.failedOperators.count
        )
        selection = []
        isRevoking = false
        await refresh(
            patronNpub: patronNpub,
            sources: sources,
            only: Set(result.affectedOperators)
        )
    }

    private func publishSurvey() {
        states = survey.states
    }

    private func pruneSelection() {
        selection = ActiveGrantsSelection.pruned(selection, states: states)
    }
}

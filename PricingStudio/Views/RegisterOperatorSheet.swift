import SwiftUI
import SwiftData
import PricingStudioCore

/// Inline operator registration / re-registration / Authority-switch sheet.
///
/// The operator asks to be adopted (`request_adoption`) and the Authority
/// approves at once — one flow for a device holding both keys. When only the
/// operator's key is here, `SeekAdoptionSheet` asks and leaves the decision to
/// the Authority owner's Pending Requests queue.
///
/// Three cases, all handled by the same Form:
///   1. Operator has no current Authority — straight register flow.
///   2. Operator is registered with A and user picks A again —
///      treated as re-register (no deregister call).
///   3. Operator is registered with A and user picks B —
///      deregister(A) is attempted first, then register(B). A failure
///      on the deregister step does NOT block the register; the user
///      gets a warning that A's registry record may be stale.
struct RegisterOperatorSheet: View {
    let operatorTarget: any PricingTarget
    @Bindable var pricingVM: PricingViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Authority.addedAt) private var authorities: [Authority]
    @State private var selectedAuthority: Authority?
    @State private var status: AdoptionStatus = .idle
    @State private var deregisterWarning: String?

    enum AdoptionStatus: Equatable {
        case idle
        case deregistering
        /// The Operator is asking to be adopted.
        case asking
        /// The Authority is approving, which also sets up the Operator's database.
        case approving
        case success(String)
        /// `asked` says whether the ask landed before the failure.
        case failed(String, asked: Bool)
    }

    /// Each step's state, for `AdoptionStepsView`; `nil` before anything has started.
    private var steps: (ask: AdoptionStepsView.StepState, approve: AdoptionStepsView.StepState)? {
        switch status {
        case .idle, .deregistering: return nil
        case .asking: return (.running, .pending)
        case .approving: return (.done, .running)
        case .success: return (.done, .done)
        case .failed(_, let asked): return asked ? (.done, .failed) : (.failed, .pending)
        }
    }

    private var isSuccess: Bool {
        if case .success = status { return true }
        return false
    }

    private var inFlight: Bool {
        status == .deregistering || status == .asking || status == .approving
    }

    private var currentAuthority: Authority? {
        guard let op = operatorTarget as? Operator,
              let authNpub = op.authorityNpub else { return nil }
        return authorities.first(where: { $0.npub == authNpub })
    }

    private var isSwitching: Bool {
        guard let cur = currentAuthority, let sel = selectedAuthority else { return false }
        return cur.npub != sel.npub
    }

    private var sheetTitle: String {
        if isSuccess { return "Registered" }
        return currentAuthority == nil ? "Register Operator" : "Switch Authority"
    }

    private var confirmLabel: String {
        if case .failed = status { return "Retry" }
        if currentAuthority == nil { return "Request" }
        return isSwitching ? "Switch" : "Re-register"
    }

    private var operatorEndpointURL: String {
        (operatorTarget as? Operator)?.mcpEndpointURL?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? operatorTarget.mcpEndpointURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBanner
                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(operatorTarget.displayName)
                                .font(.headline)
                            Text(operatorTarget.npub)
                                .font(.caption)
                                .monospaced()
                                .foregroundStyle(.secondary)
                            AdoptionEndpointCaption(url: operatorEndpointURL)
                        }
                    } header: {
                        Text("Operator")
                    } footer: {
                        if operatorEndpointURL.isEmpty {
                            Text("This operator has no MCP endpoint URL. Set its public URL in Edit Operator before requesting adoption.")
                                .foregroundStyle(.orange)
                        }
                    }

                    if let cur = currentAuthority {
                        Section {
                            HStack {
                                Text(cur.displayName)
                                    .font(.subheadline)
                                Spacer()
                                Text(String(cur.npub.prefix(20)) + "…")
                                    .font(.caption)
                                    .monospaced()
                                    .foregroundStyle(.secondary)
                            }
                        } header: {
                            Text("Currently registered with")
                        } footer: {
                            Text("Picking a different Authority below will deregister the operator from \(cur.displayName) first, then register with the new Authority. Picking the same Authority re-runs registration.")
                        }
                    }

                    Section {
                        if authorities.isEmpty {
                            Text("No Authorities added yet. Add an Authority first.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(authorities) { auth in
                                Button {
                                    selectedAuthority = auth
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(auth.displayName)
                                                .font(.subheadline)
                                            Text(String(auth.npub.prefix(20)) + "…")
                                                .font(.caption)
                                                .monospaced()
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if selectedAuthority?.npub == auth.npub {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(inFlight || isSuccess)
                            }
                        }
                    } header: {
                        Text(currentAuthority == nil
                             ? "Choose an Authority to adopt this Operator"
                             : "Choose a target Authority")
                    }
                }
            }
            .navigationTitle(sheetTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if isSuccess {
                        Button("Done") { dismiss() }
                    } else {
                        Button("Cancel") { dismiss() }
                    }
                }
                if !isSuccess {
                    ToolbarItem(placement: .confirmationAction) {
                        AdoptionConfirmToolbarButton(
                            title: confirmLabel,
                            inFlight: inFlight,
                            disabled: selectedAuthority == nil
                        ) {
                            guard let auth = selectedAuthority else { return }
                            Task { await runFlow(target: auth) }
                        }
                    }
                }
            }
            .onAppear {
                selectedAuthority = currentAuthority
            }
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch status {
        case .idle:
            EmptyView()
        case .deregistering:
            AdoptionSheetStatusBanner(
                tone: .running,
                headline: "Deregistering from \(currentAuthority?.displayName ?? "current Authority")…"
            )
        case .asking:
            AdoptionSheetStatusBanner(
                tone: .running,
                headline: "Asking \(selectedAuthority?.displayName ?? "the Authority")…",
                steps: steps.map { (ask: $0.ask, approve: Optional($0.approve)) }
            )
        case .approving:
            AdoptionSheetStatusBanner(
                tone: .running,
                headline: "Approving as \(selectedAuthority?.displayName ?? "the Authority")…",
                steps: steps.map { (ask: $0.ask, approve: Optional($0.approve)) }
            )
        case .success:
            AdoptionSheetStatusBanner(
                tone: .success,
                headline: "Registered",
                detail: successDetail,
                steps: steps.map { (ask: $0.ask, approve: Optional($0.approve)) }
            )
        case .failed(let error, _):
            AdoptionSheetStatusBanner(
                tone: .failure,
                headline: "Request failed",
                detail: error,
                steps: steps.map { (ask: $0.ask, approve: Optional($0.approve)) },
                retryTitle: "Retry",
                onRetry: {
                    guard let auth = selectedAuthority else { return }
                    Task { await runFlow(target: auth) }
                }
            )
        }
    }

    private var successDetail: String {
        var text = "\(operatorTarget.displayName) is now registered with \(selectedAuthority?.displayName ?? "Authority"). The operator can now purchase credits and serve toll calls."
        if let warning = deregisterWarning {
            text += " \(warning)"
        }
        return text
    }

    /// Orchestrates deregister-then-register when the user picks a different
    /// Authority, or just register otherwise. A deregister failure does not
    /// block the register step — it surfaces as a warning so the user can
    /// hand-clean the old Authority's registry record.
    private func runFlow(target: Authority) async {
        deregisterWarning = nil

        if let cur = currentAuthority, cur.npub != target.npub {
            status = .deregistering
            if let cause = await tryDeregister(from: cur) {
                deregisterWarning = "Could not deregister from \(cur.displayName): \(cause). The old registry entry may need manual cleanup."
            }
        }

        await register(with: target)
    }

    /// Returns nil on clean success, or an error string on failure (caller
    /// converts to a non-blocking warning).
    private func tryDeregister(from authority: Authority) async -> String? {
        guard let endpointString = authority.mcpEndpointURL,
              let endpointURL = URL(string: endpointString) else {
            return "Authority has no MCP endpoint"
        }
        let mcpService = MCPService()
        do {
            // The operator is leaving this Authority: it acts for itself.
            _ = try await mcpService.callDeregisterOperator(
                endpointURL: endpointURL,
                operatorNpub: operatorTarget.npub,
                actingNpub: operatorTarget.npub
            )
            if let op = operatorTarget as? Operator {
                op.authorityNpub = nil
                try? modelContext.save()
            }
            return nil
        } catch let MCPError.structuredError(code, _, _) {
            return code
        } catch {
            return AdoptionErrorCopy.display(
                error,
                endpointURL: endpointString,
                party: .authority
            )
        }
    }

    private func register(with authority: Authority) async {
        guard let endpointString = authority.mcpEndpointURL,
              let endpointURL = URL(string: endpointString) else {
            status = .failed("Authority has no MCP endpoint", asked: false)
            return
        }

        let serviceURL = operatorEndpointURL
        guard let operatorEndpoint = URL(string: serviceURL), !serviceURL.isEmpty else {
            status = .failed("Set the operator's MCP endpoint URL first: it asks to be adopted from there.", asked: false)
            return
        }

        status = .asking
        let mcpService = MCPService()

        do {
            let result = try await mcpService.callAdoptOperator(
                operatorEndpointURL: operatorEndpoint,
                operatorNpub: operatorTarget.npub,
                authorityEndpointURL: endpointURL,
                authorityNpub: authority.npub,
                serviceURL: serviceURL,
                displayName: operatorTarget.displayName,
                onAsked: { status = .approving }
            )

            if let op = operatorTarget as? Operator {
                op.authorityNpub = authority.npub
                try? modelContext.save()
            }

            status = .success(result)
        } catch {
            let asked = status == .approving
            let party: AdoptionErrorCopy.Party = asked ? .authority : .operator
            let url = asked ? endpointString : serviceURL
            status = .failed(
                AdoptionErrorCopy.display(error, endpointURL: url, party: party),
                asked: asked
            )
        }
    }
}

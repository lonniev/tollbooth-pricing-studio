import SwiftUI
import SwiftData
import PricingStudioCore

struct AuthorityDetailView: View {
    let authority: Authority
    @Bindable var pricingVM: PricingViewModel
    var authorityVM: AuthorityCollectionViewModel?
    var onOperatorSelected: ((Operator) -> Void)?
    var onRequestCourier: ((CourierParams) -> Void)?
    @State private var balanceVM = AuthorityBalanceViewModel()
    @State private var showingTopOff = false
    @State private var fundingOperator: Operator?
    @State private var movingOperator: Operator?
    @State private var onboardingStatus: MCPService.OnboardingStatus?
    @State private var loadingOnboarding = false
    @State private var showingForgetConfirm = false
    @State private var showingProfile = false
    @State private var forgetState: ForgetState = .idle
    /// Ticked configured-secret keys for bulk Rotate. Default empty so an
    /// accidental send does nothing (issue #153).
    @State private var rotateSelection: Set<String> = []
    @State private var showingRotatePicker = false
    /// Per-row Set/Rotate target — opens `RotateCredentialSheet` for one field.
    @State private var credentialFieldAction: OperatorSecretRotation.CredentialFieldTarget?
    @State private var adoptionsVM = PendingAdoptionsViewModel()
    @State private var rejectingRequest: MCPService.OperatorRequest?
    @State private var rejectReason = ""
    @State private var persistenceHealth: MCPService.NeonPersistenceHealth?
    @State private var persistenceHealthProblem: PersistenceHealthProblem?
    @State private var loadingPersistenceHealth = false
    @Query private var allAuthorities: [Authority]
    @Query private var allOperators: [Operator]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var hSizeClass

    private enum ForgetState {
        case idle, forgetting, done(String), error(String)
    }

    /// How a Network Persistence Health read resolved short of returning data.
    /// A missing `network_persistence_health` tool is a *capability* gap (the
    /// Authority's wheel predates the panel) — informational, not retryable,
    /// and NOT a datastore fault — whereas a tool that ran and failed, a
    /// connection drop, or a soft quota error is a genuine health problem the
    /// steward should retry. Keeping the two apart is the whole point: the
    /// panel must not dress up "this reading isn't offered here" as a backend
    /// alarm with a futile Retry.
    enum PersistenceHealthProblem: Equatable {
        case unavailable(String)  // tool-discovery gap — calm, no Retry
        case error(String)        // real backend/health failure — offer Retry
    }

    /// Maps a `loadPersistenceHealth` failure onto the panel's two problem states.
    /// Pure and static so it can be unit-tested without a live MCP endpoint.
    static func classifyPersistenceHealthLoad(_ error: Error) -> PersistenceHealthProblem {
        switch error {
        case MCPError.capabilityUnavailable(_, let detail):
            return .unavailable(detail)
        case MCPError.structuredError(let code, let message, _):
            let raw = message.isEmpty ? code : message
            return .error(NeonErrorCopy.display(raw))
        default:
            return .error(NeonErrorCopy.display(error.localizedDescription))
        }
    }

    /// The user-facing section title. "Persistence Status" — plain language for
    /// the liveness of the Neon/Postgres persistence this Authority stewards —
    /// replacing the operator-internal jargon "Network Persistence Health". The
    /// underlying tool (`network_persistence_health`) and wire model keep their names;
    /// this is a display rename only.
    static let persistenceStatusTitle = "Persistence Status"

    /// The two org-scoped secrets the proactive per-project Neon watch needs,
    /// delivered together: the organization id (so the projects call carries
    /// `org_id`) and the org-scoped API key. Named once so the Persistence Status
    /// courier affordance and its test agree on the exact fields.
    static let neonApiKeySecret = "NEON_API_KEY"
    static let neonOrgIdSecret = "NEON_ORG_ID"

    /// Builds the Secure Courier request that delivers BOTH Neon secrets, reusing
    /// the same `onRequestCourier` path Operator Secrets drives rather than a
    /// parallel flow. Pure and static so the target fields and endpoint wiring can
    /// be unit-tested without a live courier channel.
    static func neonKeysCourierParams(
        authorityName: String,
        authorityNpub: String,
        endpointURL: URL,
        credentialService: String
    ) -> CourierParams {
        CourierParams(
            operatorName: authorityName,
            operatorNpub: authorityNpub,
            endpointURL: endpointURL,
            credentialService: credentialService,
            missingSecrets: [neonOrgIdSecret, neonApiKeySecret]
        )
    }

    private var isLinked: Bool {
        KeychainService.loadNsec(forNpub: authority.npub) != nil
    }

    /// Where this Authority's *certification* balance lives — the api_sats it
    /// spends to `certify_sats` its children's purchases. For a standard
    /// (certified) Authority that's its **parent**; for a penultimate one
    /// (self-funding, parent is Prime) that's **itself**. The economic model
    /// is uniform: you replenish your certification capacity wherever you pay
    /// for it. `nil` only when the source isn't resolvable (e.g. parent not in
    /// the roster yet), in which case we fall back to the Authority itself.
    private var certificationSource: InvoiceSource {
        authority.asRole()
            .invoiceSources(authorities: allAuthorities, operators: allOperators)
            .first
            ?? authority.asInvoiceSource
    }

    /// True when the certification balance lives upstream (a standard
    /// Authority paying its parent), false when self-funding (penultimate).
    private var replenishesUpstream: Bool {
        certificationSource.npub != authority.npub
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                authorityHeader
                if authority.mcpEndpointURL != nil {
                    Divider()
                    // The "Adopt Me" upstream claim lives inside the balance
                    // card — claiming your parent and funding the account you
                    // hold there are one relationship. See authorityBalanceSection.
                    authorityBalanceSection
                    Divider()
                    // Operator Secrets and Persistence Status share the width side-by-side —
                    // neither needs the full pane (they stack on a compact iPhone layout).
                    sharedWidthSections
                    Divider()
                    pendingAdoptionsSection
                }
                Divider()
                connectedOperatorsSection
            }
        }
        // navigationTitle removed — shared entityHeader provides the name
        .alert(
            "Reject adoption request?",
            isPresented: Binding(
                get: { rejectingRequest != nil },
                set: { if !$0 { rejectingRequest = nil } }
            ),
            presenting: rejectingRequest
        ) { req in
            TextField("Reason (optional)", text: $rejectReason)
            Button("Reject", role: .destructive) {
                rejectingRequest = nil
                let reason = rejectReason
                rejectReason = ""
                Task {
                    await adoptionsVM.decide(
                        .reject(reason: reason),
                        on: req,
                        authority: authority,
                        context: modelContext
                    )
                }
            }
            Button("Cancel", role: .cancel) {
                rejectingRequest = nil
                rejectReason = ""
            }
        } message: { _ in
            Text("The operator will see this request as rejected. A reason is optional.")
        }
        .sheet(isPresented: Binding(
            get: { authorityVM?.showingAdoptSheet ?? false },
            set: { authorityVM?.showingAdoptSheet = $0 }
        )) {
            AdoptOperatorSheet(
                authority: authority,
                authorityVM: authorityVM!,
                pricingVM: pricingVM
            )
        }
        .sheet(isPresented: $showingProfile) {
            EditNostrProfileSheet(npub: authority.npub, initialDisplayName: authority.displayName)
        }
        .sheet(isPresented: $showingTopOff) {
            // Replenish this Authority's certification capacity at the place it
            // actually pays for it: its parent (standard) or itself
            // (penultimate). Cashier = the source; beneficiary = this Authority.
            if let endpoint = certificationSource.mcpEndpointURL {
                PurchaseCreditsSheet(
                    cashierName: certificationSource.displayName,
                    cashierNpub: certificationSource.npub,
                    endpoint: endpoint,
                    purchaserNpub: authority.npub,
                    beneficiaryDisplayName: authority.displayName,
                    beneficiaryBadge: .authority,
                    cashierBadge: .authority,
                    presets: [500, 1000, 5000, 10000],
                    onSettled: {
                        Task {
                            await balanceVM.loadCertificationBalance(
                                authorityNpub: authority.npub, source: certificationSource
                            )
                        }
                    }
                )
            }
        }
        .sheet(item: $fundingOperator) { op in
            if let endpoint = authority.mcpEndpointURL {
                PurchaseCreditsSheet(
                    cashierName: authority.displayName,
                    cashierNpub: authority.npub,
                    endpoint: endpoint,
                    purchaserNpub: op.npub,
                    beneficiaryDisplayName: op.displayName,
                    beneficiaryBadge: .operator,
                    cashierBadge: .authority,
                    presets: [500, 1000, 5000, 10000]
                )
            }
        }
        .sheet(item: $movingOperator) { op in
            RegisterOperatorSheet(operatorTarget: op, pricingVM: pricingVM)
        }
    }

    // MARK: - Header

    private var authorityHeader: some View {
        HStack(spacing: 8) {
            Text(authority.npub)
                .font(.caption)
                .monospaced()
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if authority.isAutoDiscovered {
                Label("Auto-discovered", systemImage: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if isLinked {
                Label("Identity Linked", systemImage: "checkmark.seal.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
                Button {
                    showingProfile = true
                } label: {
                    Image(systemName: "person.text.rectangle")
                }
                .font(.caption2)
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    // MARK: - Authority Balance

    @ViewBuilder
    private var authorityBalanceSection: some View {
        ParentAccountCard(
            parentDisplayName: certificationSource.displayName,
            balance: balanceVM.balanceState,
            selfFunded: authority.isPenultimate,
            feeExplanation: "spent as the certification fee each time you sell",
            isReconciling: balanceVM.isReconciling,
            reconcileResult: balanceVM.reconcileResult,
            onTopUp: { showingTopOff = true },
            onReconcile: {
                guard case .loaded(let result) = balanceVM.balanceState else { return }
                Task {
                    await balanceVM.reconcileCertification(
                        authorityNpub: authority.npub,
                        source: certificationSource,
                        pendingIds: result.pendingInvoiceIds
                    )
                }
            },
            onRefresh: {
                Task {
                    await balanceVM.loadCertificationBalance(
                        authorityNpub: authority.npub, source: certificationSource
                    )
                }
            },
            // Upstream claim — "have my parent adopt me into the chain."
            // isLinked: identity already in keychain, pure claim. Otherwise the
            // same handshake also links the nsec first.
            claimLabel: authorityVM == nil ? nil : (isLinked ? "Adopt Me" : "Link & Adopt Me"),
            claimIcon: isLinked ? "link.badge.plus" : "person.badge.key.fill",
            onClaim: authorityVM.map { vm in { vm.requestClaim(authority) } }
        )
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Shared-width row (Operator Secrets + Persistence Status)

    /// The two sections sit side-by-side on a regular-width layout — neither needs the full
    /// pane — and stack on a compact (iPhone) layout. Each section already carries
    /// `.frame(maxWidth: .infinity)`, so inside the HStack they split the row evenly.
    @ViewBuilder
    private var sharedWidthSections: some View {
        if hSizeClass == .compact {
            operatorCredentialSection
            Divider()
            persistenceStatusSection
        } else {
            HStack(alignment: .top, spacing: 0) {
                operatorCredentialSection
                Divider()
                persistenceStatusSection
            }
        }
    }

    // MARK: - Operator Credential Section

    @ViewBuilder
    private var operatorCredentialSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: onboardingStatus?.ready == true ? "checkmark.shield.fill" : "shield.slash")
                    .foregroundStyle(onboardingStatus?.ready == true ? .green : .secondary)
                Text("Operator Secrets")
                    .font(.caption.bold())
                Spacer()
                if loadingOnboarding {
                    ProgressView().controlSize(.mini)
                }
            }

            if let status = onboardingStatus {
                let plan = Self.secretPlan(for: status, selectedKeys: rotateSelection)

                ForEach(status.configured, id: \.field) { field in
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text(fieldLabel(field.field))
                            .font(.caption2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        // Per-row Rotate: a healthy operator can correct one
                        // wrong secret without wiping the rest (issue #153).
                        // Prefers update_operator_credential; courier is fallback.
                        inlineSecretActionButton(
                            field: field.field,
                            category: field.category,
                            isConfigured: true
                        )
                    }
                }

                ForEach(status.missing, id: \.field) { field in
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text(fieldLabel(field.field))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        inlineSecretActionButton(
                            field: field.field,
                            category: field.category,
                            isConfigured: false
                        )
                    }
                }

                ForEach(status.optionalMissing, id: \.field) { field in
                    HStack(spacing: 4) {
                        Image(systemName: "circle.dashed")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(fieldLabel(field.field)) (optional)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        inlineSecretActionButton(
                            field: field.field,
                            category: field.category,
                            isConfigured: false
                        )
                    }
                }

                // Bulk Rotate picker — tick which configured secrets to send.
                // Default none ticked so an accidental Begin does nothing.
                if plan.mode == .rotate, showingRotatePicker, !plan.candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tick secrets to rotate. Unticked fields keep their current values.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(plan.candidates, id: \.key) { candidate in
                            Button {
                                if rotateSelection.contains(candidate.key) {
                                    rotateSelection.remove(candidate.key)
                                } else {
                                    rotateSelection.insert(candidate.key)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: rotateSelection.contains(candidate.key)
                                          ? "checkmark.square.fill" : "square")
                                        .font(.caption)
                                        .foregroundStyle(rotateSelection.contains(candidate.key) ? .orange : .secondary)
                                    Text(fieldLabel(candidate.key))
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("operatorSecretTick_\(candidate.key)")
                        }
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack(spacing: 8) {
                if onboardingStatus == nil && !loadingOnboarding {
                    Button {
                        Task { await loadAuthorityOnboardingStatus() }
                    } label: {
                        Label("Check", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // Courier control whenever status is known — Deliver if anything
                // is missing, Rotate (with tick UI) when the operator is healthy.
                // Forget is no longer the only door (issue #153).
                if let status = onboardingStatus,
                   onRequestCourier != nil,
                   authority.mcpEndpointURL != nil {
                    let plan = Self.secretPlan(for: status, selectedKeys: rotateSelection)
                    if plan.mode == .deliver {
                        Button {
                            beginCourier(for: status, selectedKeys: Set(plan.selectedKeys))
                        } label: {
                            Label("Deliver", systemImage: "lock.shield")
                                .font(.caption)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(.orange)
                        .accessibilityIdentifier("operatorSecretsDeliver")
                    } else if !plan.candidates.isEmpty {
                        if showingRotatePicker {
                            Button {
                                beginCourier(for: status, selectedKeys: rotateSelection)
                            } label: {
                                Label("Rotate", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(.orange)
                            .disabled(rotateSelection.isEmpty)
                            .accessibilityIdentifier("operatorSecretsRotateConfirm")

                            Button {
                                showingRotatePicker = false
                                rotateSelection = []
                            } label: {
                                Text("Cancel")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button {
                                rotateSelection = []
                                showingRotatePicker = true
                            } label: {
                                Label("Rotate", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(.orange)
                            .accessibilityIdentifier("operatorSecretsRotate")
                        }
                    }
                }

                if onboardingStatus != nil {
                    Button(role: .destructive) {
                        showingForgetConfirm = true
                    } label: {
                        Label("Forget", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            switch forgetState {
            case .idle: EmptyView()
            case .forgetting:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Forgetting\u{2026}").font(.caption2).foregroundStyle(.secondary)
                }
            case .done(let msg):
                Label(msg, systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
            case .error(let msg):
                Label(msg, systemImage: "xmark.circle.fill").font(.caption2).foregroundStyle(.red)
            }
        }
        // Fill the pane width like the sibling sections (Pending Requests,
        // Persistence Status) instead of shrinking to the checklist column.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .task(id: authority.npub) {
            onboardingStatus = nil
            balanceVM = AuthorityBalanceViewModel()
            forgetState = .idle
            rotateSelection = []
            showingRotatePicker = false
            await loadAuthorityOnboardingStatus()
        }
        .confirmationDialog("Forget Credentials", isPresented: $showingForgetConfirm, titleVisibility: .visible) {
            Button("Forget operator credentials", role: .destructive) {
                Task { await forgetAuthorityCredentials() }
            }
        } message: {
            Text("This removes the vaulted credentials. Re-deliver via Secure Courier to restore.")
        }
        .sheet(isPresented: Binding(
            get: { credentialFieldAction != nil },
            set: { if !$0 { credentialFieldAction = nil } }
        )) {
            if let target = credentialFieldAction,
               let endpoint = authority.mcpEndpointURL,
               let url = URL(string: endpoint) {
                RotateCredentialSheet(
                    fieldKey: target.key,
                    action: target.action,
                    operatorName: authority.displayName,
                    operatorNpub: authority.npub,
                    endpointURL: url,
                    credentialService: onboardingStatus?.credentialService ?? "",
                    onRequestCourier: onRequestCourier,
                    onFinished: {
                        credentialFieldAction = nil
                        AuthorityReadInvalidation.shared.noteCredentialsChanged()
                    }
                )
            }
        }
    }

    // MARK: - Credential Helpers

    /// Map onboarding status + steward ticks onto a courier plan. Pure/static so
    /// the Deliver-vs-Rotate gate and default-empty rotate selection can be
    /// unit-tested without a live MCP endpoint (mirrors neonKeysCourierParams).
    static func secretPlan(
        for status: MCPService.OnboardingStatus,
        selectedKeys: Set<String> = []
    ) -> OperatorSecretRotation.Plan {
        // Membership in configured / missing / optionalMissing is the source of
        // truth for isConfigured — the wire `status` string is free-form.
        OperatorSecretRotation.plan(
            configured: status.configured.map { rotationField($0, isConfigured: true) },
            missing: status.missing.map { rotationField($0, isConfigured: false) },
            optionalMissing: status.optionalMissing.map { rotationField($0, isConfigured: false) },
            selectedKeys: selectedKeys
        )
    }

    /// Build the Secure Courier request for a secret plan. Pure/static so the
    /// mode, labels, and endpoint wiring can be unit-tested.
    static func secretsCourierParams(
        authorityName: String,
        authorityNpub: String,
        endpointURL: URL,
        credentialService: String,
        plan: OperatorSecretRotation.Plan,
        greeting: String = ""
    ) -> CourierParams {
        CourierParams(
            operatorName: authorityName,
            operatorNpub: authorityNpub,
            endpointURL: endpointURL,
            credentialService: credentialService,
            missingSecrets: OperatorSecretRotation.courierSecretLabels(for: plan),
            greeting: greeting,
            mode: plan.mode
        )
    }

    private static func rotationField(
        _ field: MCPService.OnboardingField,
        isConfigured: Bool
    ) -> OperatorSecretRotation.Field {
        OperatorSecretRotation.Field(
            key: field.field,
            category: field.category,
            isConfigured: isConfigured,
            lifecycle: field.lifecycle
        )
    }

    private func beginCourier(for status: MCPService.OnboardingStatus, selectedKeys: Set<String>) {
        guard let onRequestCourier,
              let endpoint = authority.mcpEndpointURL,
              let url = URL(string: endpoint) else { return }
        let plan = Self.secretPlan(for: status, selectedKeys: selectedKeys)
        guard plan.canBegin else { return }
        onRequestCourier(Self.secretsCourierParams(
            authorityName: authority.displayName,
            authorityNpub: authority.npub,
            endpointURL: url,
            credentialService: status.credentialService ?? "",
            plan: plan,
            greeting: status.credentialGreeting ?? ""
        ))
        showingRotatePicker = false
        rotateSelection = []
    }

    private func loadAuthorityOnboardingStatus() async {
        guard let endpoint = authority.mcpEndpointURL,
              let endpointURL = URL(string: endpoint) else { return }
        loadingOnboarding = true
        do {
            onboardingStatus = try await MCPService().callGetOnboardingStatus(endpointURL: endpointURL)
        } catch {
            // Non-fatal — credential section just won't show field details
        }
        loadingOnboarding = false
    }

    private func forgetAuthorityCredentials() async {
        let svc = onboardingStatus?.credentialService ?? ""
        guard !svc.isEmpty,
              let endpoint = authority.mcpEndpointURL,
              let endpointURL = URL(string: endpoint) else {
            forgetState = .error("No credential service or endpoint")
            return
        }
        forgetState = .forgetting
        do {
            _ = try await MCPService().callForgetCredentials(
                endpointURL: endpointURL, service: svc, npub: authority.npub
            )
            forgetState = .done("Credentials forgotten. Re-deliver via Secure Courier.")
            AuthorityReadInvalidation.shared.noteCredentialsChanged()
            await loadAuthorityOnboardingStatus()
        } catch {
            forgetState = .error(error.localizedDescription)
        }
    }

    private func fieldLabel(_ field: String) -> String {
        OperatorSecretRotation.fieldLabel(field)
    }

    /// Inline Rotate (configured) or Set (unset) on a couriered secret row.
    /// Non-secret / read-only fields stay without a per-row control.
    @ViewBuilder
    private func inlineSecretActionButton(
        field: String,
        category: String,
        isConfigured: Bool
    ) -> some View {
        if let action = OperatorSecretRotation.rowAction(
            isConfigured: isConfigured,
            category: category
        ), authority.mcpEndpointURL != nil {
            Button {
                credentialFieldAction = OperatorSecretRotation.CredentialFieldTarget(key: field, action: action)
            } label: {
                Text(action == .set ? "Set" : "Rotate")
                    .font(.caption2.bold())
            }
            .buttonStyle(.borderless)
            .tint(.orange)
            .accessibilityIdentifier(
                action == .set
                    ? "operatorSecretSet_\(field)"
                    : "operatorSecretRotate_\(field)"
            )
        }
    }

    // MARK: - Pending Requests (deferred-courtship owner queue)

    @ViewBuilder
    private var pendingAdoptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Pending Requests", systemImage: "person.crop.circle.badge.questionmark")
                    .font(.headline)
                if adoptionsVM.pendingCount > 0 {
                    Text("\(adoptionsVM.pendingCount)")
                        .font(.caption.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.orange.opacity(0.2)))
                }
                Spacer()
                if isLinked {
                    Button {
                        Task { await reloadAdoptions() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }

            switch adoptionsVM.state {
            case .idle:
                if !isLinked {
                    Text("Link this Authority’s identity to review operator requests.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading requests…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .loaded(let rows):
                if rows.isEmpty {
                    Text("No pending requests.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { req in
                        adoptionRow(req)
                        if req.id != rows.last?.id { Divider() }
                    }
                }
            case .error(let msg):
                VStack(alignment: .leading, spacing: 6) {
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if isLinked {
                        Button("Retry") { Task { await reloadAdoptions() } }
                            .font(.caption)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .task(id: authority.npub) {
            if isLinked, authority.mcpEndpointURL != nil {
                await reloadAdoptions()
            }
        }
    }

    @ViewBuilder
    private func adoptionRow(_ req: MCPService.OperatorRequest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: req.isUpdate ? "pencil.circle" : "person.crop.circle.badge.plus")
                    .accessibilityLabel(req.isUpdate ? "Update" : "Adoption")
                if !req.displayName.isEmpty {
                    Text(req.displayName)
                        .font(.caption)
                }
                Text(req.operatorNpub)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            if !req.serviceURL.isEmpty {
                Text(req.serviceURL)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !req.note.isEmpty {
                Text(req.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            let timing = adoptionTimingText(req)
            if !timing.isEmpty {
                Text(timing)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            switch adoptionsVM.decisionStatus[req.id] {
            case .none:
                adoptionActions(req)
            case .deciding:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Working…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .needsAuthorityProof(let npub):
                ProofConsentSection(
                    kind: "Authority",
                    npub: npub,
                    explanation: "Only this Authority’s owner may decide. The Authority needs proof that you hold its nsec.",
                    phase: nil,
                    onAcquire: { await adoptionsVM.acquireProofAndRetry(on: req, authority: authority, context: modelContext) },
                    onVerify: { await adoptionsVM.verifyProofAndRetry(on: req, authority: authority, context: modelContext) }
                )
            case .acquiringProof(let npub, let phase):
                ProofConsentSection(
                    kind: "Authority",
                    npub: npub,
                    explanation: "",
                    phase: phase,
                    onAcquire: { await adoptionsVM.acquireProofAndRetry(on: req, authority: authority, context: modelContext) },
                    onVerify: { await adoptionsVM.verifyProofAndRetry(on: req, authority: authority, context: modelContext) }
                )
            case .failed(let msg):
                VStack(alignment: .leading, spacing: 4) {
                    Label(msg, systemImage: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                    adoptionActions(req)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func adoptionActions(_ req: MCPService.OperatorRequest) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await adoptionsVM.decide(.approve, on: req, authority: authority, context: modelContext) }
            } label: {
                // Label strips the glyph under .borderedProminent — use HStack.
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.seal.fill")
                    Text("Approve")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)

            Button(role: .destructive) {
                rejectReason = ""
                rejectingRequest = req
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                    Text("Reject")
                }
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.small)
        }
    }

    private func reloadAdoptions() async {
        guard let endpoint = authority.mcpEndpointURL,
              let url = URL(string: endpoint) else { return }
        await adoptionsVM.load(endpointURL: url, authorityNpub: authority.npub)
    }

    /// "requested 2026-06-17 11:29 · expires 2026-06-24 11:29". Trimmed to
    /// minute precision and tolerant of both `T` and space separators —
    /// deliberately not relative-formatted to avoid misparsing the wheel's
    /// Postgres TIMESTAMPTZ strings into nonsense intervals.
    private func adoptionTimingText(_ req: MCPService.OperatorRequest) -> String {
        var parts: [String] = []
        if !req.requestedAt.isEmpty { parts.append("requested \(shortStamp(req.requestedAt))") }
        if !req.expiresAt.isEmpty { parts.append("expires \(shortStamp(req.expiresAt))") }
        return parts.joined(separator: " · ")
    }

    private func shortStamp(_ s: String) -> String {
        String(s.replacingOccurrences(of: "T", with: " ").prefix(16))
    }

    // MARK: - Persistence Status (Neon/Postgres steward view)

    @ViewBuilder
    private var persistenceStatusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(Self.persistenceStatusTitle, systemImage: "cylinder.split.1x2")
                    .font(.headline)
                if let health = persistenceHealth {
                    Circle()
                        .fill(healthColor(health.overallStatus))
                        .frame(width: 10, height: 10)
                        .accessibilityLabel("Overall status \(health.overallStatus)")
                }
                Spacer()
                if loadingPersistenceHealth {
                    ProgressView().controlSize(.small)
                } else if isLinked {
                    Button {
                        Task { await loadPersistenceHealth() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .accessibilityLabel("Refresh")
                }
            }

            if !isLinked {
                Text("Link this Authority’s identity to read database health.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let problem = persistenceHealthProblem {
                switch problem {
                case .unavailable(let msg):
                    // Capability gap, not a fault: calm and grey, no Retry —
                    // the same idiom as an unconfigured Neon control plane.
                    Label(NeonErrorCopy.display(msg), systemImage: "gauge.badge.minus")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .error(let msg):
                    VStack(alignment: .leading, spacing: 6) {
                        Label(NeonErrorCopy.display(msg), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Retry") { Task { await loadPersistenceHealth() } }
                            .font(.caption)
                    }
                }
            } else if let health = persistenceHealth {
                persistenceHealthBody(health)
            } else if !loadingPersistenceHealth {
                Text("No reading yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .task(id: authority.npub) {
            persistenceHealth = nil
            persistenceHealthProblem = nil
            if isLinked, authority.mcpEndpointURL != nil {
                await loadPersistenceHealth()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AuthorityReadInvalidation.notification)) { _ in
            Task {
                await loadAuthorityOnboardingStatus()
                if isLinked, authority.mcpEndpointURL != nil {
                    await loadPersistenceHealth()
                }
            }
        }
    }

    @ViewBuilder
    private func persistenceHealthBody(_ health: MCPService.NeonPersistenceHealth) -> some View {
        // Own store 402-locked — loud, this Authority can't certify.
        if health.ownStore.status == "quota_exceeded" {
            Label("This Authority’s own store is 402-locked.", systemImage: "lock.fill")
                .font(.caption.bold())
                .foregroundStyle(.red)
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(.red.opacity(0.12)))
        } else if health.ownStore.status != "ok" && health.ownStore.status != "unknown" {
            Label(
                health.ownStore.detail.isEmpty
                    ? "Own store: \(health.ownStore.status)"
                    : NeonErrorCopy.display(health.ownStore.detail),
                systemImage: "exclamationmark.circle"
            )
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        // Neon control-plane block.
        if health.neonApi.configured == false {
            VStack(alignment: .leading, spacing: 6) {
                Label(
                    "Use Secure Courier to provide the Authority's Neon Organization ID and API key. With both, the proactive watch tops a project up before it 402s; without them, only reactive detection is available.",
                    systemImage: "gauge.badge.minus"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

                // Turn the dead-end hint into an action: deliver BOTH Neon secrets
                // (organization id + org-scoped API key) through the SAME Secure
                // Courier path Operator Secrets uses, so the user lands in the
                // identical courier sheet with both fields listed.
                if let onRequestCourier,
                   let endpoint = authority.mcpEndpointURL,
                   let url = URL(string: endpoint) {
                    Button {
                        onRequestCourier(Self.neonKeysCourierParams(
                            authorityName: authority.displayName,
                            authorityNpub: authority.npub,
                            endpointURL: url,
                            credentialService: onboardingStatus?.credentialService ?? ""
                        ))
                    } label: {
                        Label("Deliver Keys", systemImage: "lock.shield")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let err = health.neonApi.error {
            Label(NeonErrorCopy.display(err), systemImage: "externaldrive.badge.exclamationmark")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if health.neonApi.projects.isEmpty {
            Text("No Neon projects reported.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(health.neonApi.projects) { project in
                neonProjectRow(project)
            }
            if let note = health.neonApi.usageNote, !note.isEmpty {
                Text(NeonErrorCopy.display(note))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
            }
        }

        // Operators that reported a 402.
        if !health.operatorAlerts.isEmpty {
            Divider().padding(.vertical, 2)
            Text("Operators reporting 402 (\(health.operatorAlertCount))")
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            ForEach(health.operatorAlerts) { alert in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shortNpub(alert.operatorNpub))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Text("402 · last seen \(relativeStamp(alert.lastSeenAt))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func neonProjectRow(_ project: MCPService.NeonProjectUsage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name.isEmpty ? project.projectId : project.name)
                    .font(.caption.bold())

                // Storage — the Free-readable quota signal that drives status.
                if let mb = project.storageMb {
                    Text(storageLine(mb: mb, pct: project.storagePct,
                                     allowanceMb: project.storageAllowanceMb))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Compute-hours — a real % when the plan exposes it, otherwise honest.
                if let pct = project.usedPct {
                    Text("\(pctText(pct))% of \(hoursText(project.allowanceHours))h compute · resets \(shortStamp(project.quotaResetAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("compute hours: unavailable · resets \(shortStamp(project.quotaResetAt))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                // Liveness heartbeat.
                if let active = project.lastActiveAt {
                    Text("active \(relativeStamp(active))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 6)
            Text(projectChipLabel(project.status))
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(healthColor(project.status).opacity(0.18)))
                .foregroundStyle(healthColor(project.status))
        }
        .padding(.vertical, 2)
    }

    /// "36 MB of 512 MB storage (7%)" — GB above 1000 MB. Pct/cap omitted when absent.
    private func storageLine(mb: Double, pct: Double?, allowanceMb: Double?) -> String {
        let used = mb >= 1000 ? String(format: "%.2f GB", mb / 1000) : String(format: "%.0f MB", mb)
        if let pct, let cap = allowanceMb {
            let capText = cap >= 1000 ? String(format: "%.1f GB", cap / 1000) : String(format: "%.0f MB", cap)
            return "\(used) of \(capText) storage (\(pctText(pct))%)"
        }
        return "\(used) storage"
    }

    // MARK: - Persistence Health helpers

    /// Green ok / amber warning / red critical|exhausted|quota_exceeded /
    /// grey unknown — the app's existing status-color idiom.
    private func healthColor(_ status: String) -> Color {
        switch status {
        case "ok": return .green
        case "warning": return .orange
        case "critical", "exhausted", "quota_exceeded", "error", "unreachable": return .red
        default: return .secondary
        }
    }

    private func projectChipLabel(_ status: String) -> String {
        switch status {
        case "exhausted": return "402 — quota exhausted"
        case "critical": return "critical"
        case "warning": return "warning"
        case "ok": return "ok"
        default: return status.isEmpty ? "unknown" : status
        }
    }

    private func pctText(_ pct: Double) -> String {
        String(format: "%.0f", pct)
    }

    private func hoursText(_ hours: Double) -> String {
        // Whole-number allowances read cleaner without a trailing ".0".
        hours == hours.rounded()
            ? String(format: "%.0f", hours)
            : String(format: "%.1f", hours)
    }

    private func shortNpub(_ npub: String) -> String {
        npub.count > 20 ? "\(npub.prefix(16))…\(npub.suffix(4))" : npub
    }

    /// Relative "last seen" for the ISO-8601 alert timestamps (e.g. "30 min
    /// ago"). Falls back to a trimmed stamp when the string doesn't parse.
    private func relativeStamp(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "unknown" }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let date = isoFrac.date(from: trimmed) ?? iso.date(from: trimmed)
        guard let date else { return shortStamp(s) }
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: date, relativeTo: Date())
    }

    private func loadPersistenceHealth() async {
        guard let endpoint = authority.mcpEndpointURL,
              let url = URL(string: endpoint) else { return }
        loadingPersistenceHealth = true
        persistenceHealthProblem = nil
        do {
            persistenceHealth = try await MCPService().callNetworkPersistenceHealth(
                endpointURL: url, authorityNpub: authority.npub
            )
        } catch {
            persistenceHealth = nil
            persistenceHealthProblem = Self.classifyPersistenceHealthLoad(error)
        }
        loadingPersistenceHealth = false
    }

    // MARK: - Connected Operators

    private var connectedOperatorsSection: some View {
        ConnectedOperatorsList(
            authorityNpub: authority.npub,
            authorityEndpointURL: authority.mcpEndpointURL,
            onOperatorSelected: onOperatorSelected,
            onFundOperator: { op in fundingOperator = op },
            onMoveOperator: { op in movingOperator = op },
            onAdopt: authority.mcpEndpointURL != nil && authorityVM != nil
                ? { authorityVM?.requestAdopt(authority) }
                : nil
        )
    }

    // Pricing is now a separate tab in the Authority View picker.
}

// MARK: - Connected Operators List

/// Shows operators whose authorityNpub matches this authority.
private struct ConnectedOperatorsList: View {
    let authorityNpub: String
    let authorityEndpointURL: String?
    var onOperatorSelected: ((Operator) -> Void)?
    var onFundOperator: ((Operator) -> Void)?
    var onMoveOperator: ((Operator) -> Void)?
    var onAdopt: (() -> Void)?
    @Query private var allOperators: [Operator]
    @Query private var allAuthorities: [Authority]
    @Environment(\.modelContext) private var modelContext
    @State private var deregisterError: String?
    @State private var deregisterProofRemedy: DeregisterProofRemedy?
    @State private var operatorBalances: [String: Int] = [:]  // npub → balance

    init(authorityNpub: String, authorityEndpointURL: String? = nil, onOperatorSelected: ((Operator) -> Void)? = nil, onFundOperator: ((Operator) -> Void)? = nil, onMoveOperator: ((Operator) -> Void)? = nil, onAdopt: (() -> Void)? = nil) {
        self.authorityNpub = authorityNpub
        self.authorityEndpointURL = authorityEndpointURL
        self.onOperatorSelected = onOperatorSelected
        self.onFundOperator = onFundOperator
        self.onMoveOperator = onMoveOperator
        self.onAdopt = onAdopt
        self._allOperators = Query(sort: \Operator.addedAt)
        self._allAuthorities = Query()
    }

    /// Operators registered DIRECTLY with this Authority. Their fee ledger
    /// lives at this Authority's MCP, so balances are fetchable from
    /// authorityEndpointURL.
    private var directOperators: [Operator] {
        allOperators.filter { $0.authorityNpub == authorityNpub }
    }

    /// Immediate child Authorities — those whose parentAuthorityNpub points
    /// at this one. Each child Authority is also an Operator at THIS
    /// Authority (where its fee ledger lives), so they get rendered as
    /// Operator-tiles in the same row.
    private var childAuthoritiesAsOperators: [Authority] {
        allAuthorities.filter { $0.parentAuthorityNpub == authorityNpub }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Connected Operators")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                if let onAdopt {
                    Button {
                        onAdopt()
                    } label: {
                        Label("Adopt Operator", systemImage: "plus")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)

            if directOperators.isEmpty && childAuthoritiesAsOperators.isEmpty {
                Text("No connected operators")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(directOperators) { op in
                            Button {
                                onOperatorSelected?(op)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "server.rack")
                                        .font(.title3)
                                        .foregroundStyle(.orange)
                                    Text(op.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let bal = operatorBalances[op.npub] {
                                        Text("\(bal) sats")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(bal < 50 ? .red : .green)
                                    }
                                }
                                .frame(width: 80)
                                .padding(.vertical, 6)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if let onFundOperator {
                                    Button {
                                        onFundOperator(op)
                                    } label: {
                                        Label("Fund Operator", systemImage: "bolt.fill")
                                    }
                                }
                                if let onMoveOperator {
                                    Button {
                                        onMoveOperator(op)
                                    } label: {
                                        Label("Move to Different Authority…", systemImage: "arrow.triangle.swap")
                                    }
                                }
                                Button(role: .destructive) {
                                    Task { await deregisterOperator(op) }
                                } label: {
                                    Label("Disconnect from Authority", systemImage: "minus.circle")
                                }
                            }
                        }
                        // Each child Authority IS an Operator vis-a-vis THIS
                        // Authority — its fee ledger lives here, so it shows
                        // up in the Connected Operators row alongside ordinary
                        // operators. Distinguishing icon (Authority columns)
                        // and a dashed border signal "this is a child
                        // Authority, not a plain Operator." No context menu:
                        // any mutation belongs to the Authority management
                        // surface, not the Operator-side disconnect/move.
                        ForEach(childAuthoritiesAsOperators) { childAuth in
                            VStack(spacing: 4) {
                                Image(systemName: "building.columns")
                                    .font(.title3)
                                    .foregroundStyle(.purple)
                                Text(childAuth.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let bal = operatorBalances[childAuth.npub] {
                                    Text("\(bal) sats")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(bal < 50 ? .red : .green)
                                }
                                Text("Authority")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(width: 80)
                            .padding(.vertical, 6)
                            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(.purple.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            )
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 8)
                .task(id: authorityNpub) { await loadOperatorBalances() }
            }
        }
        .alert("Disconnect Failed", isPresented: Binding(
            get: { deregisterError != nil },
            set: { if !$0 { deregisterError = nil } }
        )) {
            Button("OK") { deregisterError = nil }
        } message: {
            if let deregisterError { Text(deregisterError) }
        }
        .confirmationDialog(
            "Proof Required",
            isPresented: Binding(
                get: { deregisterProofRemedy != nil },
                set: { if !$0 { deregisterProofRemedy = nil } }
            ),
            titleVisibility: .visible,
            presenting: deregisterProofRemedy
        ) { remedy in
            Button("Detach Locally Anyway", role: .destructive) {
                Task { await detachOperatorLocallyOnly(remedy) }
            }
            Button("Cancel", role: .cancel) { }
        } message: { remedy in
            Text("The Authority needs proof that this comes from npub \(String(remedy.signerNpub.prefix(20)))… before removing this registry entry: keep its nsec in this device's Keychain, or prove it by DM.")
        }
    }

    private func loadOperatorBalances() async {
        guard let endpointString = authorityEndpointURL,
              let endpointURL = URL(string: endpointString) else { return }
        let mcpService = MCPService()

        // Direct operators and child Authorities-as-Operators both pay
        // their fees to THIS Authority, so both ledgers live at the same
        // endpoint. One loop covers both sets.
        let patronNpubs = directOperators.map(\.npub)
            + childAuthoritiesAsOperators.map(\.npub)

        for npub in patronNpubs {
            do {
                let result = try await mcpService.callCheckBalance(
                    endpointURL: endpointURL,
                    patronNpub: npub
                )
                operatorBalances[npub] = result.balanceApiSats
            } catch {
                // Silently skip — balance display is optional
            }
        }
    }

    private func deregisterOperator(_ op: Operator) async {
        guard let endpointString = authorityEndpointURL,
              let endpointURL = URL(string: endpointString) else {
            // No Authority endpoint — just clear local link
            op.authorityNpub = nil
            try? modelContext.save()
            return
        }

        let mcpService = MCPService()

        do {
            // The Authority disowns the operator: it acts for itself.
            _ = try await mcpService.callDeregisterOperator(
                endpointURL: endpointURL,
                operatorNpub: op.npub,
                actingNpub: authorityNpub
            )
        } catch let MCPError.structuredError(code, _, extras) {
            // Preserve the local link on a proof refusal so the user can
            // resolve it instead of auto-clearing into an inconsistent state.
            switch code {
            case "authority_consent_required", "proof_required", "proof_invalid", "proof_refresh_needed":
                deregisterProofRemedy = DeregisterProofRemedy(
                    signerNpub: extras["authority_npub"] ?? authorityNpub,
                    operatorNpub: op.npub
                )
                return
            default:
                deregisterError = "Registry removal failed: \(code). Local link cleared."
            }
        } catch {
            // Log but don't block — still clear the local link
            deregisterError = "Registry removal failed: \(error.localizedDescription). Local link cleared."
        }

        // Always clear local authority link
        op.authorityNpub = nil
        try? modelContext.save()
    }

    private func detachOperatorLocallyOnly(_ remedy: DeregisterProofRemedy) async {
        deregisterProofRemedy = nil
        guard let op = allOperators.first(where: { $0.npub == remedy.operatorNpub }) else { return }
        op.authorityNpub = nil
        try? modelContext.save()
    }
}

// MARK: - Adopt Operator Sheet

private struct AdoptOperatorSheet: View {
    let authority: Authority
    @Bindable var authorityVM: AuthorityCollectionViewModel
    @Bindable var pricingVM: PricingViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Operator.addedAt) private var allOperators: [Operator]
    @State private var selectedOperator: Operator?

    /// Operators not yet linked to any authority.
    private var unclaimedOperators: [Operator] {
        allOperators.filter { $0.authorityNpub == nil }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                adoptStatusBanner
                Form {
                    Section {
                        if unclaimedOperators.isEmpty {
                            Text("All operators are already claimed.")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Operator", selection: $selectedOperator) {
                                Text("Select an operator…").tag(nil as Operator?)
                                ForEach(unclaimedOperators) { op in
                                    Text(op.displayName).tag(op as Operator?)
                                }
                            }
                            .disabled(isAdoptionInFlight)
                        }
                    } header: {
                        Text("Choose an unclaimed operator to register with \(authority.displayName)")
                    } footer: {
                        AdoptionEndpointCaption(url: selectedOperator?.mcpEndpointURL)
                    }

                    // --- Proof acquisition flow ----------------------------------
                    // When the Authority's wheel needs its owner's npub proven,
                    // surface a remedy path instead of dead-ending.
                    // Shared with the Pending Requests queue via ProofConsentSection.
                    if case .needsAuthorityProof(let npub) = authorityVM.adoptionStatus {
                        Section {
                            ProofConsentSection(
                                kind: "Authority",
                                npub: npub,
                                explanation: "The Authority’s wheel needs cryptographic proof that you hold the Authority’s nsec before it will adopt this operator.",
                                phase: nil,
                                onAcquire: { await retryAcquire(npub: npub) },
                                onVerify: { await retryVerify(npub: npub) }
                            )
                        } header: {
                            Text("Proof needed to continue")
                        }
                    }

                    if case .acquiringProof(let npub, let phase) = authorityVM.adoptionStatus {
                        Section {
                            ProofConsentSection(
                                kind: "Authority",
                                npub: npub,
                                explanation: "",
                                phase: phase,
                                onAcquire: { await retryAcquire(npub: npub) },
                                onVerify: { await retryVerify(npub: npub) }
                            )
                        } header: {
                            Text("Acquiring proof")
                        }
                    }
                }
            }
            .navigationTitle("Adopt Operator")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    AdoptionConfirmToolbarButton(
                        title: adoptConfirmTitle,
                        inFlight: isAdoptionInFlight,
                        disabled: selectedOperator == nil
                    ) {
                        guard let op = selectedOperator else { return }
                        Task {
                            await authorityVM.adoptOperator(
                                authority: authority,
                                operatorToAdopt: op,
                                context: modelContext
                            )
                        }
                    }
                }
            }
        }
    }

    private var adoptConfirmTitle: String {
        if case .failed = authorityVM.adoptionStatus { return "Retry" }
        return "Adopt"
    }

    @ViewBuilder
    private var adoptStatusBanner: some View {
        switch authorityVM.adoptionStatus {
        case .idle, .needsAuthorityProof, .acquiringProof:
            EmptyView()
        case .asking:
            AdoptionSheetStatusBanner(
                tone: .running,
                headline: "Asking \(selectedOperator?.displayName ?? "the operator")…",
                steps: (ask: .running, approve: .pending)
            )
        case .approving:
            AdoptionSheetStatusBanner(
                tone: .running,
                headline: "Approving as \(authority.displayName)…",
                steps: (ask: .done, approve: .running)
            )
        case .success(let message):
            AdoptionSheetStatusBanner(
                tone: .success,
                headline: "Registration successful",
                detail: message,
                steps: (ask: .done, approve: .done)
            )
        case .failed(let error):
            AdoptionSheetStatusBanner(
                tone: .failure,
                headline: "Registration failed",
                detail: error,
                retryTitle: "Retry",
                onRetry: {
                    guard let op = selectedOperator else { return }
                    Task {
                        await authorityVM.adoptOperator(
                            authority: authority,
                            operatorToAdopt: op,
                            context: modelContext
                        )
                    }
                }
            )
        }
    }

    /// True when the adoption flow is mid-call (registering, sending the
    /// proof challenge, or verifying the reply). The Adopt button is
    /// disabled in any of these states.
    private var isAdoptionInFlight: Bool {
        switch authorityVM.adoptionStatus {
        case .asking, .approving, .acquiringProof:
            return true
        default:
            return false
        }
    }

    /// Retry closures injected into the shared `ProofConsentSection`. They
    /// capture the currently-selected operator and drive the adopt VM's
    /// reused npub-proof handshake.
    private func retryAcquire(npub: String) async {
        guard let op = selectedOperator else { return }
        await authorityVM.acquireProofAndRetryAdopt(
            for: npub,
            authority: authority,
            operatorToAdopt: op,
            context: modelContext
        )
    }

    private func retryVerify(npub: String) async {
        guard let op = selectedOperator else { return }
        await authorityVM.verifyProofAndRetryAdopt(
            for: npub,
            authority: authority,
            operatorToAdopt: op,
            context: modelContext
        )
    }
}


// MARK: - Edit Nostr Profile (kind-0)

/// Edit and publish the holder's Nostr kind-0 profile (name, about, avatar URL).
/// Studio signs with the identity's Keychain nsec and publishes to relays — the
/// profile is self-sovereign and shows up in every Nostr client.
///
/// Used by Authorities. (Patrons now manage their profile inside the unified
/// Patron Edit dialog, so this standalone sheet is Authority-only.)
struct EditNostrProfileSheet: View {
    @Environment(\.dismiss) private var dismiss

    let npub: String
    var initialDisplayName: String = ""

    @State private var name = ""
    @State private var about = ""
    @State private var picture = ""
    @State private var nip05 = ""
    @State private var website = ""
    @State private var lud16 = ""
    @State private var loading = true
    @State private var publishing = false
    @State private var status: String?
    @State private var statusIsError = false
    @State private var showAvatarPicker = false

    private let service = NostrProfileService()

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    Text(npub)
                        .font(.callout).monospaced().textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .help("Your Nostr public key. The profile is signed by this key and published to your relays.")
                }

                Section("Name") {
                    TextField("Display name", text: $name)
                }

                Section("Avatar") {
                    DisclosureGroup(isExpanded: $showAvatarPicker) {
                        AvatarPickerView(selectedURL: $picture)
                    } label: {
                        HStack {
                            Text("Avatar")
                            Spacer()
                            AvatarView(value: picture, size: 30)
                        }
                    }
                }

                Section("About") {
                    TextField("About", text: $about, axis: .vertical).lineLimit(3 ... 6)
                }

                Section("NIP-05") {
                    TextField("user@domain.org", text: $nip05)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout)
                        .help("Optional. A Nostr-verifiable name, e.g. curator@example.org.")
                }

                Section("Website") {
                    TextField("https://example.com", text: $website)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.callout)
                }

                Section("Lightning Address") {
                    TextField("you@wallet.com", text: $lud16)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .font(.callout)
                        .help("Optional. A Lightning (LNURL-pay) address for receiving sats.")
                }

                Section {
                    Button {
                        Task { await publish() }
                    } label: {
                        HStack {
                            if publishing { ProgressView().controlSize(.small) }
                            Text(publishing ? "Publishing…" : "Publish to Nostr")
                        }
                    }
                    .disabled(publishing || loading)
                } footer: {
                    if let status {
                        Text(status).foregroundStyle(statusIsError ? .red : .green)
                    }
                }
            }
            .navigationTitle("Nostr Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
            .overlay {
                if loading { ProgressView("Reading from relays…") }
            }
        }
    }

    private func load() async {
        loading = true
        if let m = await service.fetch(npub: npub) {
            name = m.display_name ?? m.name ?? initialDisplayName
            about = m.about ?? ""
            picture = m.picture ?? ""
            nip05 = m.nip05 ?? ""
            website = m.website ?? ""
            lud16 = m.lud16 ?? ""
        } else {
            name = initialDisplayName
        }
        loading = false
    }

    private func publish() async {
        publishing = true
        status = nil
        let meta = NostrProfileMetadata(
            name: name, display_name: name, about: about, picture: picture,
            nip05: nip05, website: website, lud16: lud16
        )
        do {
            let results = try await service.publish(npub: npub, metadata: meta)
            let ok = results.filter { $0.1 }.count
            statusIsError = ok == 0
            status = ok > 0
                ? "Published to \(ok)/\(results.count) relays."
                : "No relay accepted the event."
        } catch {
            statusIsError = true
            status = error.localizedDescription
        }
        publishing = false
    }
}

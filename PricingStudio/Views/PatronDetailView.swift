import SwiftUI
import SwiftData
import CoreImage
import UIKit
import WebKit
import PricingStudioCore

struct PatronDetailView: View {
    let patron: Patron
    @Bindable var accountVM: PatronAccountViewModel
    var onOpenMessages: ((_ operatorNpub: String) -> Void)?
    var onRequestCourier: ((CourierParams) -> Void)?
    @Query(sort: \Operator.addedAt) private var operators: [Operator]

    /// Drag-to-reorder edit state for the balances section.
    @State private var editMode: EditMode = .inactive
    /// Operator npubs whose cards are collapsed (loaded from + saved to prefs).
    @State private var collapsed: Set<String> = []
    /// The patron's saved operator ordering (loaded from + saved to prefs).
    @State private var order: [String] = []

    /// Balances in the patron's saved drag order; new operators fall to the end.
    private var orderedBalances: [PatronAccountViewModel.OperatorBalance] {
        PatronBalancePreferences.ordered(accountVM.operatorBalances, order: order, key: \.id)
    }

    private var allCollapsed: Bool {
        !accountVM.operatorBalances.isEmpty
            && accountVM.operatorBalances.allSatisfy { collapsed.contains($0.id) }
    }

    var body: some View {
        List {
            Section {
                if accountVM.operatorBalances.isEmpty {
                    ContentUnavailableView(
                        "No Operator Connections",
                        systemImage: "server.rack",
                        description: Text("Add operators with MCP endpoints to view balances.")
                    )
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(orderedBalances) { balance in
                        OperatorBalanceCard(
                            balance: balance,
                            patron: patron,
                            operator: operators.first(where: { $0.npub == balance.id }),
                            accountVM: accountVM,
                            isCollapsed: collapsed.contains(balance.id),
                            isReordering: editMode == .active,
                            onToggleCollapse: { toggleCollapse(balance.id) },
                            onOpenMessages: onOpenMessages,
                            onRequestCourier: onRequestCourier,
                            onRefreshNeeded: {
                                Task {
                                    await accountVM.forceRefresh(for: patron, sources: operators.map(\.asInvoiceSource))
                                }
                            }
                        )
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                    }
                    .onMove(perform: moveBalances)
                }
            } header: {
                balancesHeader
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, $editMode)
        .task(id: patron.npub) {
            collapsed = PatronBalancePreferences.collapsedSet(patronNpub: patron.npub)
            order = PatronBalancePreferences.order(patronNpub: patron.npub)
            accountVM.selectActor(patron.npub)
            await accountVM.loadBalances(for: patron, sources: operators.map(\.asInvoiceSource))
        }
        .refreshable {
            // Detach so SwiftUI body re-renders during the in-flight
            // refresh can't cancel the underlying mcpService calls.
            // Extract value-typed parameters first to avoid capturing
            // the Patron @Model into the detached closure.
            let patronNpub = patron.npub
            let sourceList = operators.map(\.asInvoiceSource)
            await Task.detached(priority: .userInitiated) {
                await accountVM.forceRefresh(forNpub: patronNpub, sources: sourceList)
            }.value
        }
    }

    // MARK: - Balances section header (reorder + collapse-all)

    @ViewBuilder
    private var balancesHeader: some View {
        HStack {
            Text("Credit Balances").font(.headline)
            Spacer()
            if !accountVM.operatorBalances.isEmpty {
                Button {
                    withAnimation { toggleCollapseAll() }
                } label: {
                    Image(systemName: allCollapsed ? "chevron.down.circle" : "chevron.up.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(allCollapsed ? "Expand all" : "Collapse all")

                Button {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                } label: {
                    Label(editMode.isEditing ? "Done" : "Reorder",
                          systemImage: editMode.isEditing ? "checkmark" : "arrow.up.arrow.down")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderless)
            }
        }
        .textCase(nil)
        .padding(.top, 4)
    }

    private func toggleCollapse(_ npub: String) {
        if collapsed.contains(npub) { collapsed.remove(npub) } else { collapsed.insert(npub) }
        PatronBalancePreferences.setCollapsedSet(collapsed, patronNpub: patron.npub)
    }

    private func toggleCollapseAll() {
        let ids = accountVM.operatorBalances.map(\.id)
        if allCollapsed { collapsed.subtract(ids) } else { collapsed.formUnion(ids) }
        PatronBalancePreferences.setCollapsedSet(collapsed, patronNpub: patron.npub)
    }

    private func moveBalances(from source: IndexSet, to destination: Int) {
        var npubs = orderedBalances.map(\.id)
        npubs.move(fromOffsets: source, toOffset: destination)
        order = npubs
        PatronBalancePreferences.setOrder(npubs, patronNpub: patron.npub)
    }

}

// MARK: - Operator Balance Card

private struct OperatorBalanceCard: View {
    let balance: PatronAccountViewModel.OperatorBalance
    let patron: Patron
    let `operator`: Operator?
    let accountVM: PatronAccountViewModel
    var isCollapsed: Bool = false
    /// The whole balances section is in drag-reorder mode — render every card
    /// as its compact summary so the list is easy to rearrange.
    var isReordering: Bool = false
    var onToggleCollapse: (() -> Void)?
    var onOpenMessages: ((_ operatorNpub: String) -> Void)?
    var onRequestCourier: ((CourierParams) -> Void)?
    var onRefreshNeeded: (() -> Void)?
    @State private var isExpanded = false
    @State private var showingTopOff = false
    @State private var showingInfographic = false
    @State private var isReconciling = false
    @State private var reconcileResult: PatronAccountViewModel.ReconcileResult?
    @State private var patronOnboarding: MCPService.PatronOnboardingStatus?
    @State private var loadingOnboarding = false

    /// Collapsed cards, and every card while reordering, show only the summary.
    private var showCompact: Bool { isCollapsed || isReordering }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            collapseHeader

            if !showCompact {
                // Same self-similar card every actor uses: this patron's one
                // balance, at this operator.
                ParentAccountCard(
                    parentDisplayName: balance.operatorName,
                    balance: cardBalance,
                    feeExplanation: "spent on your tool calls at \(balance.operatorName)",
                    isReconciling: isReconciling,
                    reconcileResult: reconcileResult,
                    onTopUp: { showingTopOff = true },
                    onReconcile: {
                        if case .loaded(let result) = balance.balanceState {
                            Task { await reconcilePending(result) }
                        }
                    },
                    onRefresh: { onRefreshNeeded?() },
                    onStatement: {
                        showingInfographic = true
                        if let op = self.operator {
                            Task { await accountVM.fetchInfographic(for: patron, operator: op) }
                        }
                    }
                )

                // Credentials sit ABOVE the ledger disclosure and outside it.
                // They are configuration — whether this patron can call the
                // service at all — not a detail of how the balance was spent,
                // and burying them behind a disclosure made a missing key look
                // like nothing was missing.
                credentialSection

                if case .loaded(let result) = balance.balanceState {
                    DisclosureGroup(isExpanded: $isExpanded) {
                        detailBody(result)
                    } label: {
                        Text("Ledger detail")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(showCompact ? 10 : 0)
        .background(showCompact ? Color(.secondarySystemGroupedBackground) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showingTopOff) {
            PurchaseCreditsSheet(
                cashierName: balance.operatorName,
                cashierNpub: balance.id,
                endpoint: balance.endpoint,
                purchaserNpub: patron.npub,
                beneficiaryDisplayName: patron.displayName,
                onSettled: { onRefreshNeeded?() },
                onNotifyCashier: onOpenMessages.map { callback in
                    { callback(balance.id) }
                }
            )
        }
        .sheet(isPresented: $showingInfographic) {
            InfographicSheet(
                patronName: patron.displayName,
                operatorName: balance.operatorName,
                operatorNpub: balance.id,
                accountVM: accountVM,
                serviceEndpoint: balance.endpoint,
                patronNpub: patron.npub
            )
        }
        .task {
            // Auto-check patron credential status when card appears
            if patronOnboarding == nil {
                await loadPatronOnboardingStatus()
            }
        }
    }

    // MARK: - Collapse header + summary

    /// The always-present title row: chevron (collapse toggle), operator name,
    /// and a compact balance so a collapsed card still shows what matters.
    private var collapseHeader: some View {
        Button {
            onToggleCollapse?()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: showCompact ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text(balance.operatorName)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Spacer()
                compactBalanceBadge
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // In reorder mode the row is a drag target; List supplies the handle.
        .disabled(isReordering)
    }

    @ViewBuilder
    private var compactBalanceBadge: some View {
        switch balance.balanceState {
        case .loading:
            ProgressView().controlSize(.mini)
        case .loaded(let r):
            let unfunded = r.balanceApiSats == 0 && r.totalDeposited == 0
            HStack(spacing: 6) {
                Text(unfunded ? "—" : "\(r.balanceApiSats) sats")
                    .font(.subheadline.monospacedDigit().bold())
                    .foregroundStyle(unfunded ? Color.secondary : (r.balanceApiSats < 50 ? .red : .green))
                if r.pendingInvoiceCount > 0 {
                    Text("\(r.pendingInvoiceCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.2), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    /// Maps the patron-side balance state onto the shared card's load state.
    private var cardBalance: BalanceLoadState {
        switch balance.balanceState {
        case .loading: return .loading
        case .loaded(let r): return .loaded(r)
        case .error(let m): return .error(m)
        }
    }

    @ViewBuilder
    private func detailBody(_ result: PatronAccountViewModel.BalanceResult) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("Deposited").font(.caption).foregroundStyle(.secondary)
                Text("\(result.totalDeposited) sats").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            GridRow {
                Text("Consumed").font(.caption).foregroundStyle(.secondary)
                Text("\(result.totalConsumed) sats").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            GridRow {
                Text("Expired").font(.caption).foregroundStyle(.secondary)
                Text("\(result.totalExpired) sats").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            GridRow {
                Text("Active Tranches").font(.caption).foregroundStyle(.secondary)
                Text("\(result.activeTranches)").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if result.expiringWithin24h > 0 {
                GridRow {
                    Text("Expiring <24h").font(.caption).foregroundStyle(.orange)
                    Text("\(result.expiringWithin24h) sats").font(.caption.monospacedDigit()).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            if let next = result.nextExpiration {
                GridRow {
                    Text("Next Expiry").font(.caption).foregroundStyle(.secondary)
                    Text(next.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption.monospacedDigit())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }

        // Tranches are their own group, set apart by a caption and inset rather
        // than a rule. A full-width Divider inside an iPad-wide card draws a
        // heavy line across the whole pane and reads as a page break, not as a
        // grouping — spacing and a label do the same job quietly.
        if !result.tranches.isEmpty {
            Text("Tranches")
                .font(.caption2.bold())
                .foregroundStyle(.tertiary)
                .padding(.top, 10)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(result.tranches) { tranche in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(tranche.remainingSats) sats")
                            .font(.caption.monospacedDigit().bold())
                        Text("of \(tranche.amountSats)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        trancheExpirationLabel(tranche.expiresAt)
                    }
                }
            }
        }
    }

    // MARK: - Patron Credential Section

    @ViewBuilder
    private var credentialSection: some View {
        let service = patronOnboarding?.credentialService ?? ""
        let credType = patronOnboarding?.credentialType ?? ""

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if credType == "none_or_dynamic" {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.teal)
                } else {
                    Image(systemName: patronOnboarding?.ready == true ? "checkmark.shield.fill" : "shield.slash")
                        .foregroundStyle(patronOnboarding?.ready == true ? .green : .secondary)
                }
                Text("Patron Secrets")
                    .font(.caption.bold())
                Spacer()

                if loadingOnboarding {
                    ProgressView().controlSize(.mini)
                }
            }

            if credType == "none_or_dynamic" {
                Label("No patron credentials needed", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2)
                    .foregroundStyle(.teal)
            } else if let status = patronOnboarding {
                let configuredSecrets = status.configured
                let missingSecrets = status.missing

                ForEach(configuredSecrets, id: \.field) { field in
                    HStack(spacing: 4) {
                        Image(systemName: field.lifecycle == "dynamic" ? "arrow.triangle.2.circlepath.circle.fill" : "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text(fieldLabel(field.field))
                            .font(.caption2)
                        if field.lifecycle == "dynamic" {
                            Text("auto-renewed")
                                .font(.system(size: 9))
                                .foregroundStyle(.teal)
                        }
                    }
                }

                ForEach(missingSecrets, id: \.field) { field in
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text(fieldLabel(field.field))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

            HStack(spacing: 8) {
                if patronOnboarding == nil && !loadingOnboarding {
                    Button {
                        Task { await loadPatronOnboardingStatus() }
                    } label: {
                        Label("Check", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                let hasMissing = !(patronOnboarding?.missing.isEmpty ?? true)
                if hasMissing && credType != "none_or_dynamic",
                   let endpointString = self.operator?.mcpEndpointURL,
                   let endpointURL = URL(string: endpointString) {
                    Button {
                        onRequestCourier?(CourierParams(
                            operatorName: balance.operatorName,
                            operatorNpub: balance.id,
                            endpointURL: endpointURL,
                            credentialService: patronOnboarding?.credentialService ?? "",
                            missingSecrets: (patronOnboarding?.missing ?? []).map { fieldLabel($0.field) },
                            greeting: patronOnboarding?.credentialGreeting ?? "",
                            // Here the two really are different parties: the operator
                            // receives the secrets, the patron delivers them and holds
                            // the mailbox the courier writes to.
                            senderNpub: patron.npub,
                            senderName: patron.displayName
                        ))
                    } label: {
                        Label("Deliver", systemImage: "lock.shield")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.orange)
                }

                Button(role: .destructive) {
                    Task { await forgetPatronCredentials(service: service) }
                } label: {
                    Label("Forget", systemImage: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        // Its own surface, matching the balance and ledger cards, now that it
        // stands beside them instead of trailing a rule at the foot of a
        // disclosure.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func fieldLabel(_ field: String) -> String {
        field.replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    private func loadPatronOnboardingStatus() async {
        guard let endpointString = self.operator?.mcpEndpointURL,
              let endpointURL = URL(string: endpointString) else { return }
        loadingOnboarding = true
        do {
            patronOnboarding = try await MCPService().callGetPatronOnboardingStatus(
                endpointURL: endpointURL,
                patronNpub: patron.npub
            )
        } catch {
            // Silently handle — the section just won't show details
        }
        loadingOnboarding = false
    }

    private func forgetPatronCredentials(service: String) async {
        guard let endpointString = self.operator?.mcpEndpointURL,
              let endpointURL = URL(string: endpointString) else { return }
        do {
            try await MCPService().callForgetCredentials(
                endpointURL: endpointURL,
                service: service,
                npub: patron.npub
            )
        } catch {
            // Log but don't block — local cleanup proceeds
        }
        // Refresh onboarding status to show missing credentials + Deliver button
        await loadPatronOnboardingStatus()
    }

    private func reconcilePending(_ result: PatronAccountViewModel.BalanceResult) async {
        isReconciling = true
        reconcileResult = nil
        do {
            reconcileResult = try await accountVM.reconcilePendingInvoices(
                patronNpub: patron.npub,
                operatorEndpoint: balance.endpoint,
                pendingInvoiceIds: result.pendingInvoiceIds
            )
        } catch {
            reconcileResult = PatronAccountViewModel.ReconcileResult(
                settled: 0, expired: 0, stillPending: result.pendingInvoiceIds.count, creditsGained: 0
            )
        }
        isReconciling = false
    }

    @ViewBuilder
    private func trancheExpirationLabel(_ expiresAt: Date?) -> some View {
        if let exp = expiresAt {
            let isUrgent = exp.timeIntervalSinceNow < 24 * 3600
            Text("Expires \(exp.formatted(.dateTime.month(.abbreviated).day().year()))")
                .font(.caption2)
                .foregroundStyle(isUrgent ? (exp.timeIntervalSinceNow < 0 ? .red : .orange) : .secondary)
                .fontWeight(isUrgent ? .semibold : .regular)
        } else {
            Text("No expiration")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}


// MARK: - Infographic Sheet

private struct InfographicSheet: View {
    let patronName: String
    let operatorName: String
    let operatorNpub: String
    let accountVM: PatronAccountViewModel
    var serviceEndpoint: String = ""
    var patronNpub: String = ""
    @Environment(\.dismiss) private var dismiss
    @State private var showingShareSheet = false
    @State private var statement: MCPService.AccountStatementResult?
    @State private var statementError: String?
    @State private var loadingStatement = false

    /// The current SVG string (if loaded).
    private var svgString: String? {
        if case .loaded(.svg(let s)) = accountVM.infographicStates[operatorNpub] { return s }
        return nil
    }

    /// The current PNG data (if loaded).
    private var pngData: Data? {
        if case .loaded(.png(let d)) = accountVM.infographicStates[operatorNpub] { return d }
        return nil
    }

    var body: some View {
        NavigationStack {
            Group {
                switch accountVM.infographicStates[operatorNpub] ?? .idle {
                case .idle, .loading:
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Generating statement infographic...")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .loaded(let content):
                    switch content {
                    case .svg(let svgString):
                        SVGWebView(svgContent: svgString)
                            .ignoresSafeArea(edges: .bottom)
                    case .png(let data):
                        if let uiImage = UIImage(data: data) {
                            ScrollView {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFit()
                                    .padding()
                            }
                        } else {
                            ContentUnavailableView(
                                "Invalid Image",
                                systemImage: "photo.badge.exclamationmark",
                                description: Text("Could not decode the infographic image.")
                            )
                        }
                    }

                case .error(let message):
                    // Infographic unavailable — fall back to the free JSON
                    // statement rendered as a paper-printout receipt.
                    if let statement = statement {
                        VStack(spacing: 0) {
                            fallbackBanner(message)
                            AccountStatementPaperView(
                                patronName: patronName,
                                patronNpub: patronNpub,
                                operatorName: operatorName,
                                statement: statement
                            )
                        }
                    } else if loadingStatement {
                        VStack(spacing: 16) {
                            ProgressView().controlSize(.large)
                            Text("Loading free statement\u{2026}").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let err = statementError {
                        ContentUnavailableView(
                            "Statement Unavailable",
                            systemImage: "chart.bar.xaxis.ascending.badge.clock",
                            description: Text("\(message)\n\nFree statement also failed:\n\(err)")
                        )
                    } else {
                        ContentUnavailableView(
                            "Statement Unavailable",
                            systemImage: "chart.bar.xaxis.ascending.badge.clock",
                            description: Text(message)
                        )
                    }
                }
            }
            .navigationTitle("\(patronName) with \(operatorName) Statement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if svgString != nil || pngData != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingShareSheet = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .sheet(isPresented: $showingShareSheet) {
                if let svg = svgString {
                    let filename = "\(operatorName)-statement.svg"
                    let svgData = Data(svg.utf8)
                    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
                    let _ = try? svgData.write(to: tempURL)
                    ShareSheet(items: [tempURL])
                } else if let data = pngData {
                    if let image = UIImage(data: data) {
                        ShareSheet(items: [image])
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            // If infographic already errored, fetch free statement immediately
            if case .error = accountVM.infographicStates[operatorNpub] {
                await fetchFreeStatement()
            }
        }
        .onChange(of: accountVM.infographicStates[operatorNpub]?.isError) { _, isErr in
            if isErr == true {
                Task { await fetchFreeStatement() }
            }
        }
    }

    private func fetchFreeStatement() async {
        guard !serviceEndpoint.isEmpty, !patronNpub.isEmpty else { return }
        guard let url = URL(string: serviceEndpoint) else { return }
        loadingStatement = true
        statementError = nil
        do {
            statement = try await MCPService().callAccountStatement(
                endpointURL: url,
                patronNpub: patronNpub
            )
        } catch {
            statementError = error.localizedDescription
        }
        loadingStatement = false
    }

    /// Yellow banner above the paper-printout explaining why we fell back.
    @ViewBuilder
    private func fallbackBanner(_ infographicError: String) -> some View {
        let reason: String = {
            if infographicError.contains("proof is required") || infographicError.contains("invalid proof") {
                return "Infographic needs an npub proof — request_npub_proof + receive_npub_proof, then retry. Free statement below."
            }
            if infographicError.contains("Insufficient") {
                return "Infographic requires credits — showing the free statement below."
            }
            if infographicError.contains("TBD") {
                return "Infographic not yet priced — showing the free statement below."
            }
            return "Infographic unavailable — showing the free statement below."
        }()
        Label(reason, systemImage: "doc.text")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.yellow.opacity(0.12))
    }
}

/// UIActivityViewController wrapper for share sheet.
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - SVG Web View

private struct SVGWebView: UIViewRepresentable {
    let svgContent: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = true
        webView.backgroundColor = UIColor(red: 0.051, green: 0.067, blue: 0.09, alpha: 1) // #0d1117
        webView.scrollView.backgroundColor = webView.backgroundColor
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0">
        <meta name="color-scheme" content="dark">
        <style>
            html, body {
                margin: 0; padding: 16px;
                display: flex; justify-content: center; align-items: flex-start;
                background: #0d1117;
                color-scheme: dark;
                -webkit-user-select: none;
            }
            svg { max-width: 100%; height: auto; }
        </style>
        </head>
        <body>\(svgContent)</body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }
}

// MARK: - Account Statement View (reusable for any patron-at-service)

/// Shows balance, tranches with expiration, Top Off, Statement infographic,
/// and Reconcile. Works for Patron→Operator, Operator→Authority, or
/// Authority→Upstream.
struct AccountStatementView: View {
    let patronNpub: String
    let serviceName: String
    let serviceNpub: String
    let serviceEndpoint: String
    @Bindable var accountVM: PatronAccountViewModel
    var onRequestCourier: ((CourierParams) -> Void)?
    /// The entity's own MCP endpoint (for credential management). Distinct from
    /// serviceEndpoint which is where credits are held (e.g., the Authority).
    var ownEndpoint: String?
    /// What to call the entity that owns `ownEndpoint`. The credential flow is
    /// entirely between that entity and itself; the Authority holding its credits
    /// takes no part, and naming the Authority there reads as a courier dance with
    /// a service that is not involved.
    var ownName: String = ""

    @State private var balanceState: PatronAccountViewModel.BalanceState = .loading
    @State private var showingTopOff = false
    @State private var showingInfographic = false
    @State private var isReconciling = false
    @State private var reconcileResult: PatronAccountViewModel.ReconcileResult?
    @State private var showingForgetConfirm = false
    @State private var forgetState: ForgetState = .idle
    @State private var onboardingStatus: MCPService.OnboardingStatus?
    @State private var loadingOnboarding = false
    /// Ticked configured-secret keys for bulk Rotate. Default empty so an
    /// accidental send does nothing (issue #153).
    @State private var rotateSelection: Set<String> = []
    @State private var showingRotatePicker = false
    /// Per-row Set/Rotate target — opens `RotateCredentialSheet` for one field.
    @State private var credentialFieldAction: OperatorSecretRotation.CredentialFieldTarget?

    private enum ForgetState { case idle, forgetting, done(String), error(String) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                balanceCard
                if onRequestCourier != nil, ownEndpoint != nil {
                    credentialSection
                }
            }
            .padding()
        }
        .task(id: "\(patronNpub):\(serviceNpub)") {
            balanceState = .loading
            onboardingStatus = nil
            forgetState = .idle
            await loadBalance()
        }
        .refreshable {
            // Pull-to-refresh: SwiftUI cancels the .refreshable closure on
            // every body re-render. Detach the network call so an
            // in-flight balance fetch isn't killed when the spinner
            // re-renders, and don't drop the displayed balance to
            // .loading — keep the prior value visible while the new one
            // is in flight. (Same fix as commit e447d82 for the outer
            // PatronDetailView refreshable.)
            let endpoint = serviceEndpoint
            let npub = patronNpub
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<PatronAccountViewModel.BalanceResult, Error> in
                guard let url = URL(string: endpoint) else {
                    return .failure(MCPError.connectionFailed("Invalid endpoint URL"))
                }
                do {
                    let r = try await MCPService().callCheckBalance(endpointURL: url, patronNpub: npub)
                    return .success(r)
                } catch {
                    return .failure(error)
                }
            }.value
            switch outcome {
            case .success(let r): balanceState = .loaded(r)
            case .failure(let e): balanceState = .error(e.localizedDescription)
            }
        }
        .sheet(isPresented: $showingTopOff) {
            PurchaseCreditsSheet(
                cashierName: serviceName,
                cashierNpub: serviceNpub,
                endpoint: serviceEndpoint,
                purchaserNpub: patronNpub,
                onSettled: { Task { await loadBalance() } }
            )
        }
        .sheet(isPresented: $showingInfographic) {
            InfographicSheet(
                patronName: String(patronNpub.prefix(16)) + "\u{2026}",
                operatorName: serviceName,
                operatorNpub: serviceNpub,
                accountVM: accountVM,
                serviceEndpoint: serviceEndpoint,
                patronNpub: patronNpub
            )
        }
    }

    @ViewBuilder
    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Account at \(serviceName)")
                        .font(.subheadline.bold())
                    Text(serviceEndpoint)
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                balanceBadge
            }
            .padding(12)

            switch balanceState {
            case .loading:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading account\u{2026}").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            case .loaded(let result):
                expandedDetail(result).padding(.horizontal, 12).padding(.bottom, 12)
            case .error(let msg):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Balance unavailable", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold()).foregroundStyle(.red)
                    Text(msg).font(.caption2).foregroundStyle(.secondary)
                    Button("Retry") { Task { await loadBalance() } }
                        .font(.caption).buttonStyle(.bordered).controlSize(.mini)
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var balanceBadge: some View {
        switch balanceState {
        case .loading:
            ProgressView().controlSize(.small)
        case .loaded(let result):
            HStack(spacing: 6) {
                Text("\(result.balanceApiSats) sats")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(result.balanceApiSats > 0 ? .green : .red)
                if result.pendingInvoiceCount > 0 {
                    Text("\(result.pendingInvoiceCount) pending")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.orange.opacity(0.2), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func expandedDetail(_ result: PatronAccountViewModel.BalanceResult) -> some View {
        Divider().padding(.bottom, 8)

        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("Deposited").font(.caption).foregroundStyle(.secondary)
                Text("\(result.totalDeposited) sats").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            GridRow {
                Text("Consumed").font(.caption).foregroundStyle(.secondary)
                Text("\(result.totalConsumed) sats").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if result.totalExpired > 0 {
                GridRow {
                    Text("Expired").font(.caption).foregroundStyle(.red)
                    Text("\(result.totalExpired) sats").font(.caption.monospacedDigit()).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            GridRow {
                Text("Active Tranches").font(.caption).foregroundStyle(.secondary)
                Text("\(result.activeTranches)").font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if result.expiringWithin24h > 0 {
                GridRow {
                    Text("Expiring <24h").font(.caption).foregroundStyle(.orange)
                    Text("\(result.expiringWithin24h) sats").font(.caption.monospacedDigit()).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if let next = result.nextExpiration {
                GridRow {
                    Text("Next Expiry").font(.caption).foregroundStyle(.secondary)
                    Text(next.formatted(date: .abbreviated, time: .shortened)).font(.caption.monospacedDigit())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }

        if !result.tranches.isEmpty {
            Divider().padding(.vertical, 4)
            ForEach(result.tranches) { tranche in
                HStack(alignment: .firstTextBaseline) {
                    Text("\(tranche.remainingSats) sats")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundColor(tranche.remainingSats > 0 ? .primary : .red)
                    Text("of \(tranche.amountSats)")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    if let exp = tranche.expiresAt {
                        let remaining = exp.timeIntervalSinceNow
                        if remaining <= 0 {
                            Text("Expired").font(.caption2).foregroundStyle(.red)
                        } else if remaining < 86400 {
                            Text("\(Int(remaining / 3600))h left").font(.caption2).foregroundStyle(.orange)
                        } else {
                            Text("\(Int(remaining / 86400))d left").font(.caption2).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No expiration").font(.caption2).foregroundStyle(.green)
                    }
                }
            }
        }

        Divider().padding(.vertical, 4)

        HStack(spacing: 12) {
            Button { showingTopOff = true } label: {
                Label("Top Up", systemImage: "plus.circle.fill").font(.caption.bold())
            }
            .buttonStyle(.borderedProminent)
            .tint(result.balanceApiSats < 100 || result.expiringWithin24h > 0 ? .orange : Color.accentColor)
            .controlSize(.small)

            Button {
                showingInfographic = true
                Task {
                    await accountVM.fetchInfographic(
                        patronNpub: patronNpub,
                        serviceNpub: serviceNpub,
                        endpoint: serviceEndpoint
                    )
                }
            } label: {
                Label("Statement", systemImage: "chart.bar.doc.horizontal").font(.caption.bold())
            }
            .buttonStyle(.bordered).controlSize(.small)

            if !result.pendingInvoiceIds.isEmpty {
                Button {
                    Task { await reconcilePending(result) }
                } label: {
                    if isReconciling {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("Reconcile", systemImage: "arrow.triangle.2.circlepath").font(.caption.bold())
                    }
                }
                .buttonStyle(.bordered).controlSize(.small).disabled(isReconciling)
            }
        }

        if let rr = reconcileResult {
            HStack(spacing: 8) {
                if rr.settled > 0 {
                    Label("\(rr.settled) settled (+\(rr.creditsGained) sats)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                if rr.expired > 0 {
                    Label("\(rr.expired) expired", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                }
                if rr.stillPending > 0 {
                    Label("\(rr.stillPending) still pending", systemImage: "clock").foregroundStyle(.orange)
                }
            }
            .font(.caption2).padding(.top, 4)
        }
    }

    private func loadBalance() async {
        balanceState = .loading
        guard let url = URL(string: serviceEndpoint) else {
            balanceState = .error("Invalid endpoint URL")
            return
        }
        do {
            let result = try await MCPService().callCheckBalance(endpointURL: url, patronNpub: patronNpub)
            balanceState = .loaded(result)
        } catch {
            balanceState = .error(error.localizedDescription)
        }
    }

    private func reconcilePending(_ result: PatronAccountViewModel.BalanceResult) async {
        isReconciling = true
        reconcileResult = try? await accountVM.reconcilePendingInvoices(
            patronNpub: patronNpub,
            operatorEndpoint: serviceEndpoint,
            pendingInvoiceIds: result.pendingInvoiceIds
        )
        await loadBalance()
        isReconciling = false
    }

    // MARK: - Credential Management

    @ViewBuilder
    private var credentialSection: some View {
        Divider()
            .padding(.vertical, 4)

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
                let plan = AuthorityDetailView.secretPlan(for: status, selectedKeys: rotateSelection)

                ForEach(status.configured, id: \.field) { field in
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text(fieldLabel(field.field))
                            .font(.caption2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        // Per-row Rotate on a healthy operator (issue #153).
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
                        Task { await loadOnboardingStatus() }
                    } label: {
                        Label("Check", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // Deliver when missing; Rotate when healthy. Forget is no longer
                // the only door on a fully-configured operator (issue #153).
                if let status = onboardingStatus,
                   onRequestCourier != nil,
                   ownEndpoint != nil {
                    let plan = AuthorityDetailView.secretPlan(for: status, selectedKeys: rotateSelection)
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
        .task {
            if onboardingStatus == nil { await loadOnboardingStatus() }
        }
        .confirmationDialog("Forget Credentials", isPresented: $showingForgetConfirm, titleVisibility: .visible) {
            Button("Forget credentials for \(serviceName)", role: .destructive) {
                Task { await forgetCredentials() }
            }
        } message: {
            Text("This removes the vaulted credentials. Re-deliver via Secure Courier to use this service again.")
        }
        .sheet(isPresented: Binding(
            get: { credentialFieldAction != nil },
            set: { if !$0 { credentialFieldAction = nil } }
        )) {
            if let target = credentialFieldAction,
               let ep = ownEndpoint,
               let url = URL(string: ep) {
                RotateCredentialSheet(
                    fieldKey: target.key,
                    action: target.action,
                    operatorName: ownName.isEmpty ? serviceName : ownName,
                    operatorNpub: patronNpub,
                    endpointURL: url,
                    credentialService: onboardingStatus?.credentialService ?? "operator",
                    onRequestCourier: onRequestCourier,
                    onFinished: {
                        credentialFieldAction = nil
                        Task { await loadOnboardingStatus() }
                    }
                )
            }
        }
    }

    private func beginCourier(for status: MCPService.OnboardingStatus, selectedKeys: Set<String>) {
        guard let ep = ownEndpoint, let url = URL(string: ep) else { return }
        let plan = AuthorityDetailView.secretPlan(for: status, selectedKeys: selectedKeys)
        guard plan.canBegin else { return }
        // The secrets go to whoever owns `ownEndpoint` — this entity itself.
        // `serviceName`/`serviceNpub` name the Authority that holds its CREDITS,
        // which has no part in a credential exchange.
        let name = ownName.isEmpty ? serviceName : ownName
        onRequestCourier?(CourierParams(
            operatorName: name,
            operatorNpub: patronNpub,
            endpointURL: url,
            credentialService: status.credentialService ?? "operator",
            missingSecrets: OperatorSecretRotation.courierSecretLabels(for: plan),
            greeting: status.credentialGreeting ?? "",
            senderNpub: patronNpub,
            senderName: ownName,
            mode: plan.mode
        ))
        showingRotatePicker = false
        rotateSelection = []
    }

    private func loadOnboardingStatus() async {
        guard let ep = ownEndpoint, let url = URL(string: ep) else { return }
        loadingOnboarding = true
        do {
            onboardingStatus = try await MCPService().callGetOnboardingStatus(endpointURL: url)
        } catch {
            // Non-fatal — credential section just won't show field details
        }
        loadingOnboarding = false
    }

    private func forgetCredentials() async {
        forgetState = .forgetting
        let svc = onboardingStatus?.credentialService ?? "operator"
        guard let ep = ownEndpoint, let url = URL(string: ep) else {
            forgetState = .error("Invalid endpoint")
            return
        }
        do {
            _ = try await MCPService().callForgetCredentials(endpointURL: url, service: svc, npub: patronNpub)
            forgetState = .done("Credentials forgotten. Re-deliver via Secure Courier.")
            await loadOnboardingStatus()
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
        ), ownEndpoint != nil {
            Button {
                credentialFieldAction = OperatorSecretRotation.CredentialFieldTarget(
                    key: field,
                    action: action
                )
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
}

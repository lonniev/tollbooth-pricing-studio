import SwiftUI
import SwiftData
import PricingStudioCore

/// Patron pane: active holder and peer grants across the operator fleet,
/// with multi-select revocation.
struct ActiveGrantsView: View {
    let patron: Patron
    @Bindable var grantsVM: ActiveGrantsViewModel
    @Query(sort: \Operator.addedAt) private var fleet: [Operator]
    @Environment(\.modelContext) private var modelContext
    @State private var pendingConfirm: RevokeConfirm?

    private var sources: [InvoiceSource] { fleet.map(\.asInvoiceSource) }

    private var hasNsec: Bool {
        KeychainService.loadNsec(forNpub: patron.npub) != nil
    }

    var body: some View {
        List {
            if !hasNsec {
                Label(ActiveGrantsErrorCopy.keyRequired, systemImage: "lock.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .listRowInsets(compactInsets)
            }

            if let feedback = grantsVM.feedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .listRowInsets(compactInsets)
                    .accessibilityIdentifier("activeGrantsFeedback")
            }

            if fleet.isEmpty {
                ContentUnavailableView(
                    "No Operator Connections",
                    systemImage: "server.rack",
                    description: Text("Add operators with MCP endpoints to view grants.")
                )
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                ForEach(grantsVM.operators) { op in
                    operatorSection(op)
                }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .bottom) {
            actionBar
        }
        .task(id: "\(patron.npub)|\(sources.map(\.npub).joined(separator: ","))") {
            await grantsVM.load(patronNpub: patron.npub, sources: sources)
        }
        .refreshable {
            let npub = patron.npub
            let sourceList = sources
            await Task.detached(priority: .userInitiated) {
                await grantsVM.refresh(patronNpub: npub, sources: sourceList)
            }.value
        }
        .confirmationDialog(
            pendingConfirm?.title ?? "Revoke grants",
            isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(pendingConfirm?.actionTitle ?? "Revoke", role: .destructive) {
                let confirm = pendingConfirm
                pendingConfirm = nil
                Task { await runConfirm(confirm) }
            }
            Button("Cancel", role: .cancel) { pendingConfirm = nil }
        } message: {
            Text(pendingConfirm?.message ?? "")
        }
        .accessibilityIdentifier("activeGrantsView")
    }

    private var compactInsets: EdgeInsets {
        EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
    }

    @ViewBuilder
    private var actionBar: some View {
        if grantsVM.hasAnyActiveGrants || grantsVM.selectedCount > 0 {
            ViewThatFits(in: .horizontal) {
                actionBarRow
                VStack(alignment: .trailing, spacing: 6) {
                    Text(ActiveGrantsPresentation.selectedCountLabel(grantsVM.selectedCount))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    HStack(spacing: 8) {
                        revokeSelectedButton
                        revokeFleetButton
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var actionBarRow: some View {
        HStack(spacing: 8) {
            Text(ActiveGrantsPresentation.selectedCountLabel(grantsVM.selectedCount))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            revokeSelectedButton
            revokeFleetButton
        }
    }

    private var revokeSelectedButton: some View {
        Button("Revoke selected") {
            pendingConfirm = .selected(count: grantsVM.selectedCount)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(grantsVM.selectedCount == 0 || grantsVM.isRevoking)
        .accessibilityIdentifier("activeGrantsRevokeSelected")
    }

    private var revokeFleetButton: some View {
        Button("Revoke all") {
            pendingConfirm = .fleet
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!grantsVM.hasAnyActiveGrants || grantsVM.isRevoking)
        .accessibilityIdentifier("activeGrantsRevokeFleet")
    }

    @ViewBuilder
    private func operatorSection(_ op: ActiveGrantsOperator) -> some View {
        let state = grantsVM.states[op.id] ?? .loading
        Section {
            switch state {
            case .loading:
                HStack {
                    ProgressView().controlSize(.mini)
                    Text("Loading grants…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .listRowInsets(compactInsets)
            case .unsupported:
                VStack(alignment: .leading, spacing: 2) {
                    Text(ActiveGrantsErrorCopy.unsupportedLabel)
                        .font(.caption.bold())
                    Text(ActiveGrantsErrorCopy.upgradeHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .listRowInsets(compactInsets)
                .accessibilityIdentifier("activeGrantsUnsupported_\(op.id)")
            case .error(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .listRowInsets(compactInsets)
            case .loaded(let grants):
                if grants.holderGrants.isEmpty && grants.peerGrants.isEmpty {
                    Text("No active grants")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .listRowInsets(compactInsets)
                } else {
                    if !grants.holderGrants.isEmpty {
                        Text("Proxy / Holder Grants")
                            .font(.caption2.bold())
                            .foregroundStyle(.tertiary)
                            .listRowInsets(compactInsets)
                        ForEach(grants.holderGrants) { grant in
                            holderRow(grant, operatorNpub: op.id)
                        }
                    }
                    if !grants.peerGrants.isEmpty {
                        Text("Peer Grants")
                            .font(.caption2.bold())
                            .foregroundStyle(.tertiary)
                            .listRowInsets(compactInsets)
                        ForEach(grants.peerGrants) { grant in
                            peerRow(grant, operatorNpub: op.id)
                        }
                    }
                }
            }
        } header: {
            operatorHeader(op, state: state)
        }
    }

    private func operatorHeader(_ op: ActiveGrantsOperator, state: ActiveGrantsOperatorState) -> some View {
        HStack(spacing: 8) {
            Text(op.name)
                .font(.subheadline.bold())
                .lineLimit(1)
            Spacer(minLength: 8)
            headerCount(state)
            if state.hasActiveGrants {
                Button("Revoke all") {
                    pendingConfirm = .operatorAll(name: op.name, npub: op.npub)
                }
                .font(.caption.bold())
                .buttonStyle(.borderless)
                .disabled(grantsVM.isRevoking)
                .accessibilityIdentifier("activeGrantsRevokeOperator_\(op.id)")
            }
        }
        .textCase(nil)
    }

    @ViewBuilder
    private func headerCount(_ state: ActiveGrantsOperatorState) -> some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.mini)
        case .loaded(let grants):
            Text(ActiveGrantsPresentation.grantCountLabel(
                holders: grants.holderGrants.count,
                peers: grants.peerGrants.count
            ))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
        case .unsupported:
            Text(ActiveGrantsErrorCopy.unsupportedLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func holderRow(_ grant: HolderGrant, operatorNpub: String) -> some View {
        let key = GrantSelectionKey.holder(operatorNpub: operatorNpub, holderId: grant.holderId)
        return Button {
            grantsVM.toggle(key)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: grantsVM.isSelected(key) ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(grantsVM.isSelected(key) ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(ActiveGrantsPresentation.holderTitle(grant))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if grant.isCurrentHolder {
                            Text("This session")
                                .font(.caption2.bold())
                                .foregroundStyle(.teal)
                        }
                    }
                    if let origin = grant.origin, !origin.isEmpty {
                        Text(origin)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let ua = ActiveGrantsPresentation.shortUserAgent(grant.userAgent) {
                        Text(ua)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    timeLine(granted: grant.grantedAt, expires: grant.expiresAt)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(compactInsets)
        .accessibilityIdentifier("activeGrantsHolder_\(grant.holderId)")
    }

    private func peerRow(_ grant: PeerGrant, operatorNpub: String) -> some View {
        let key = GrantSelectionKey.peer(operatorNpub: operatorNpub, peerNpub: grant.peerNpub)
        let friendly = NpubNameResolver.displayName(for: grant.peerNpub, in: modelContext)
        return Button {
            grantsVM.toggle(key)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: grantsVM.isSelected(key) ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(grantsVM.isSelected(key) ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ActiveGrantsPresentation.peerTitle(npub: grant.peerNpub, friendlyName: friendly))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(ActiveGrantsPresentation.shortNpub(grant.peerNpub))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    timeLine(granted: nil, expires: grant.expiresAt)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(compactInsets)
        .accessibilityIdentifier("activeGrantsPeer_\(grant.peerNpub)")
    }

    @ViewBuilder
    private func timeLine(granted: Int?, expires: Int?) -> some View {
        let grantedCaption = ActiveGrantsPresentation.epochCaption(granted, prefix: "Granted")
        let expiresCaption = ActiveGrantsPresentation.epochCaption(expires, prefix: "Expires")
        if grantedCaption != nil || expiresCaption != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if let grantedCaption { Text(grantedCaption) }
                    if let expiresCaption { Text(expiresCaption) }
                }
                VStack(alignment: .leading, spacing: 0) {
                    if let grantedCaption { Text(grantedCaption) }
                    if let expiresCaption { Text(expiresCaption) }
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func runConfirm(_ confirm: RevokeConfirm?) async {
        guard let confirm else { return }
        switch confirm {
        case .selected:
            await grantsVM.revokeSelected(patronNpub: patron.npub, sources: sources)
        case .operatorAll(_, let npub):
            await grantsVM.revokeAll(operatorNpub: npub, patronNpub: patron.npub, sources: sources)
        case .fleet:
            await grantsVM.revokeAllFleet(patronNpub: patron.npub, sources: sources)
        }
    }
}

private enum RevokeConfirm {
    case selected(count: Int)
    case operatorAll(name: String, npub: String)
    case fleet

    var title: String {
        switch self {
        case .selected: return "Revoke selected grants?"
        case .operatorAll: return "Revoke all grants?"
        case .fleet: return "Revoke all fleet grants?"
        }
    }

    var actionTitle: String {
        switch self {
        case .selected(let count): return count == 1 ? "Revoke 1 grant" : "Revoke \(count) grants"
        case .operatorAll, .fleet: return "Revoke all"
        }
    }

    var message: String {
        switch self {
        case .selected(let count):
            return "This revokes \(count) selected grant\(count == 1 ? "" : "s") at the affected operators."
        case .operatorAll(let name, _):
            return "This revokes every holder and peer grant at \(name)."
        case .fleet:
            return "This revokes every holder and peer grant at operators that currently list active grants."
        }
    }
}

#Preview("Active Grants — phone") {
    ActiveGrantsPreviewHost(width: 390)
}

#Preview("Active Grants — tablet") {
    ActiveGrantsPreviewHost(width: 820)
}

#Preview("Active Grants — wide") {
    ActiveGrantsPreviewHost(width: 1100)
}

/// Preview host uses Core fixtures in every build configuration.
private struct ActiveGrantsPreviewHost: View {
    let width: CGFloat

    var body: some View {
        let grants = ActiveGrantsFixtures.sampleList
        List {
            Section {
                Text("Proxy / Holder Grants")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
                ForEach(grants.holderGrants) { grant in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ActiveGrantsPresentation.holderTitle(grant))
                            .font(.subheadline)
                        if let origin = grant.origin {
                            Text(origin).font(.caption2).foregroundStyle(.secondary)
                        }
                        if let ua = ActiveGrantsPresentation.shortUserAgent(grant.userAgent) {
                            Text(ua).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                Text("Peer Grants")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
                ForEach(grants.peerGrants) { grant in
                    Text(ActiveGrantsPresentation.peerTitle(npub: grant.peerNpub, friendlyName: nil))
                        .font(.subheadline)
                }
            } header: {
                HStack {
                    Text("ChipIn").font(.subheadline.bold())
                    Spacer()
                    Text(ActiveGrantsPresentation.grantCountLabel(
                        holders: grants.holderGrants.count,
                        peers: grants.peerGrants.count
                    ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .textCase(nil)
            }

            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ActiveGrantsErrorCopy.unsupportedLabel).font(.caption.bold())
                    Text(ActiveGrantsErrorCopy.upgradeHint).font(.caption2).foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Older Operator").font(.subheadline.bold())
                    Spacer()
                    Text(ActiveGrantsErrorCopy.unsupportedLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .textCase(nil)
            }
        }
        .listStyle(.plain)
        .frame(width: width)
    }
}

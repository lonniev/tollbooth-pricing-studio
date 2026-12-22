import SwiftUI
import PricingStudioCore

/// Full-pane list of this patron's NWC entries, shown on the Nostr NWCs tab.
struct PatronNWCPane: View {
    let patronNpub: String

    var body: some View {
        List {
            PatronNWCSection(patronNpub: patronNpub)
        }
        .listStyle(.plain)
        .id(PatronDetailReload.viewIdentity(patronNpub: patronNpub))
    }
}

/// Patron detail section: this patron's NWC entries.
struct PatronNWCSection: View {
    let patronNpub: String
    @State private var entries: [NWCEntry] = []
    @State private var loadedForNpub: String?
    @State private var loadFailed = false
    @State private var pendingUpload = false
    @State private var showingAdd = false
    @State private var selected: NWCEntry?

    private var visibleEntries: [NWCEntry] {
        PatronDetailReload.canShowNWCEntries(loadedFor: loadedForNpub, viewing: patronNpub)
            ? entries
            : []
    }

    var body: some View {
        Section {
            if loadFailed {
                Label("Couldn't read NWC connections", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .accessibilityLabel("Couldn't read NWC connections")
                Button("Retry") { Task { await refreshOnOpen() } }
                    .frame(minHeight: 44)
            } else if loadedForNpub != patronNpub {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else if visibleEntries.isEmpty {
                Text("No NWC connections")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No NWC connections")
            } else {
                ForEach(visibleEntries) { entry in
                    Button {
                        selected = entry
                    } label: {
                        NWCEntryRow(entry: entry)
                    }
                    .accessibilityLabel(rowAccessibility(entry))
                }
            }

            if pendingUpload, loadedForNpub == patronNpub {
                Label("Not sent to Agentic Pay", systemImage: "exclamationmark.icloud")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Not sent to Agentic Pay")
                Button("Retry") { Task { await refreshOnOpen() } }
                    .frame(minHeight: 44)
            }

            Button {
                showingAdd = true
            } label: {
                Label("Add NWC connection", systemImage: "plus")
            }
            .frame(minHeight: 44)
        } header: {
            Text("Nostr Wallet Connect (NWC)")
        }
        .task(id: patronNpub) {
            loadedForNpub = nil
            entries = []
            selected = nil
            showingAdd = false
            loadFailed = false
            pendingUpload = false
            reloadLocal()
            await refreshOnOpen()
        }
        .sheet(isPresented: $showingAdd) {
            AddNWCConnectionSheet(patronNpub: patronNpub) {
                Task { await syncAfterLocalChange() }
            }
        }
        .sheet(item: $selected, onDismiss: { reloadLocal() }) { entry in
            NavigationStack {
                NWCEntryDetailView(patronNpub: patronNpub, entryId: entry.id) {
                    Task { await syncAfterLocalChange() }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { selected = nil }
                    }
                }
            }
        }
    }

    private func reloadLocal() {
        let npub = patronNpub
        do {
            entries = try NWCAppClient.catalog().entries(forPatron: npub)
            loadedForNpub = npub
            loadFailed = false
            pendingUpload = NWCAppClient.pendingUpload(patronNpub: npub)
        } catch {
            loadedForNpub = npub
            loadFailed = true
        }
    }

    @MainActor
    private func refreshOnOpen() async {
        let npub = patronNpub
        let outcome = await NWCAppClient.directory().refreshOnOpen(patronNpub: npub)
        apply(outcome, for: npub)
    }

    @MainActor
    private func syncAfterLocalChange() async {
        let npub = patronNpub
        reloadLocal()
        let outcome = await NWCAppClient.directory().syncAfterLocalChange(patronNpub: npub)
        apply(outcome, for: npub)
    }

    private func apply(_ outcome: NWCDirectorySyncOutcome, for npub: String) {
        guard npub == patronNpub else { return }
        entries = outcome.entries
        loadedForNpub = npub
        pendingUpload = outcome.pendingUpload
        loadFailed = false
    }

    private func rowAccessibility(_ entry: NWCEntry) -> String {
        let wallet = entry.walletName ?? "wallet name not reported"
        let test = entry.lastTestSucceeded ? "last test succeeded" : "last test failed"
        return "\(entry.name), \(wallet), \(test)"
    }
}

private struct NWCEntryRow: View {
    let entry: NWCEntry

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "wallet.pass")
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(entry.walletName ?? "Wallet name not reported")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: entry.lastTestSucceeded ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(entry.lastTestSucceeded ? Color.green : Color.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

#Preview("Empty NWC list") {
    List {
        PatronNWCSection(patronNpub: "npub1preview")
    }
}

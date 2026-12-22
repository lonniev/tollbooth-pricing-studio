import SwiftUI
import PricingStudioCore

/// Patron detail section: this patron's NWC entries.
struct PatronNWCSection: View {
    let patronNpub: String
    @State private var entries: [NWCEntry] = []
    @State private var loadFailed = false
    @State private var showingAdd = false
    @State private var selected: NWCEntry?

    var body: some View {
        Section {
            if loadFailed {
                Label("Couldn't read NWC connections", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .accessibilityLabel("Couldn't read NWC connections")
                Button("Retry") { reload() }
                    .frame(minHeight: 44)
            } else if entries.isEmpty {
                Text("No NWC connections")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No NWC connections")
            } else {
                ForEach(entries) { entry in
                    Button {
                        selected = entry
                    } label: {
                        NWCEntryRow(entry: entry)
                    }
                    .accessibilityLabel(rowAccessibility(entry))
                }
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
        .onAppear(perform: reload)
        .sheet(isPresented: $showingAdd) {
            AddNWCConnectionSheet(patronNpub: patronNpub) {
                reload()
            }
        }
        .sheet(item: $selected) { entry in
            NavigationStack {
                NWCEntryDetailView(patronNpub: patronNpub, entryId: entry.id) {
                    reload()
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { selected = nil }
                    }
                }
            }
        }
    }

    private func reload() {
        do {
            entries = try NWCAppClient.catalog().entries(forPatron: patronNpub)
            loadFailed = false
        } catch {
            loadFailed = true
        }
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

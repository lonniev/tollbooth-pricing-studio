import SwiftUI
import PricingStudioCore

struct NWCEntryDetailView: View {
    let patronNpub: String
    let entryId: String
    var onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var entry: NWCEntry?
    @State private var loadFailed = false
    @State private var isTesting = false
    @State private var failure: String?
    @State private var showingRename = false
    @State private var renameText = ""
    @State private var showingReplace = false
    @State private var showingRemove = false

    var body: some View {
        List {
            if let entry {
                Section {
                    LabeledContent("Name", value: entry.name)
                    LabeledContent("Wallet", value: entry.walletName ?? "Not reported")
                    LabeledContent("Last test", value: lastTestLabel(entry))
                    if entry.payInvoiceAllowed == false {
                        Label("This connection cannot pay invoices.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                }

                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        if isTesting {
                            ProgressView()
                        } else {
                            Label("Test connection", systemImage: "bolt.horizontal")
                        }
                    }
                    .disabled(isTesting)

                    Button {
                        renameText = entry.name
                        showingRename = true
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }

                    Button {
                        showingReplace = true
                    } label: {
                        Label("Replace connection string", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button(role: .destructive) {
                        showingRemove = true
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            } else if loadFailed {
                Label("Couldn't read NWC connections", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                Button("Retry") { reload() }
            } else {
                ContentUnavailableView("Connection removed", systemImage: "wallet.pass")
            }
        }
        .navigationTitle(entry?.name ?? "NWC connection")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .alert("Rename", isPresented: $showingRename) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { rename() }
        }
        .sheet(isPresented: $showingReplace) {
            if let entry {
                AddNWCConnectionSheet(patronNpub: patronNpub, replacing: entry) {
                    reload()
                    onChanged()
                }
            }
        }
        .confirmationDialog(
            "Remove this NWC connection?",
            isPresented: $showingRemove,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only this entry is removed.")
        }
    }

    private func lastTestLabel(_ entry: NWCEntry) -> String {
        if entry.lastTestedAt == nil { return "Not tested" }
        return entry.lastTestSucceeded ? "Succeeded" : "Failed"
    }

    private func reload() {
        do {
            entry = try NWCAppClient.catalog().entries(forPatron: patronNpub).first { $0.id == entryId }
            loadFailed = false
        } catch {
            loadFailed = true
        }
    }

    @MainActor
    private func test() async {
        failure = nil
        isTesting = true
        defer { isTesting = false }
        do {
            entry = try await NWCAppClient.catalog().test(patronNpub: patronNpub, entryId: entryId)
            onChanged()
        } catch {
            reload()
            failure = (error as? NWCFailure)?.errorDescription ?? error.localizedDescription
            onChanged()
        }
    }

    private func rename() {
        do {
            entry = try NWCAppClient.catalog().rename(patronNpub: patronNpub, entryId: entryId, name: renameText)
            onChanged()
        } catch {
            failure = (error as? NWCFailure)?.errorDescription ?? error.localizedDescription
        }
    }

    private func remove() {
        try? NWCAppClient.catalog().remove(patronNpub: patronNpub, entryId: entryId)
        onChanged()
        dismiss()
    }
}

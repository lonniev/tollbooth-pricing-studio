import DPYCAuthKit
import SwiftUI
import UIKit

struct AddPatronSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    var viewModel: PatronCollectionViewModel

    @State private var displayName = ""
    @State private var nip05 = ""
    @State private var nsec = ""
    @State private var showNsec = false
    @State private var derivedNpub: String?
    @State private var keyError: String?
    @State private var generatedKeys = false
    @State private var copiedNsec = false
    /// Set once Add saved the patron, so a retry only re-runs the NIP-05 sync.
    @State private var added = false
    @State private var nip05Save = Nip05SaveState()

    private var isValid: Bool {
        !displayName.isEmpty && derivedNpub != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                SaveProblemSection(problem: nip05Save.problem)
                Section {
                    Button {
                        generateNewKeys()
                    } label: {
                        Label("Generate Nostr Keys", systemImage: "key.fill")
                    }
                    .accessibilityIdentifier("generateKeysButton")
                    .disabled(generatedKeys)
                } footer: {
                    if generatedKeys {
                        Label("Keys generated — nsec and npub filled in below", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("Create a brand-new Nostr identity for this patron.")
                    }
                }

                Section {
                    TextField("Display Name", text: $displayName)
                } header: {
                    Text("Display Name")
                } footer: {
                    Text("A friendly name for this patron.")
                }

                Section {
                    TextField("user@domain.org", text: $nip05)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .font(.callout)
                } header: {
                    Text("NIP-05 Identity")
                } footer: {
                    Text("Optional. Nostr-verifiable name (e.g. prime-curator@tollbooth-dpyc.org).")
                }

                Section {
                    HStack {
                        if showNsec {
                            TextField("nsec1...", text: $nsec)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .monospaced()
                                .font(.callout)
                        } else {
                            // .password lets iOS Password AutoFill offer a key the patron
                            // saved to iCloud Passwords from the ChartRemotely site
                            // (webcredentials associated domain); the npub is then derived.
                            SecureField("nsec1...", text: $nsec)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .monospaced()
                                .font(.callout)
                        }
                        Button {
                            showNsec.toggle()
                        } label: {
                            Image(systemName: showNsec ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        if generatedKeys && !nsec.isEmpty {
                            Button {
                                UIPasteboard.general.string = nsec
                                copiedNsec = true
                            } label: {
                                Image(systemName: copiedNsec ? "checkmark" : "doc.on.doc")
                                    .foregroundStyle(copiedNsec ? .green : .secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("copyNsecButton")
                        }
                    }
                    if let error = keyError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Secret Key (nsec)")
                } footer: {
                    if copiedNsec {
                        Label("Copied to clipboard — save this nsec in your vault now", systemImage: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                    } else if generatedKeys {
                        Label("Copy and save the nsec before dismissing", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else {
                        Text("Required. The npub will be derived automatically. Stored securely in the device Keychain.")
                    }
                }

                if let npub = derivedNpub {
                    Section {
                        Text(npub)
                            .font(.callout)
                            .monospaced()
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Derived npub")
                    }
                }
            }
            .navigationTitle("Add Patron")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if nip05Save.saving {
                        ProgressView()
                    } else {
                        Button(added ? "Retry" : "Add") { add() }
                            .disabled(!isValid)
                    }
                }
            }
            .onChange(of: nsec) { _, newValue in
                if !generatedKeys {
                    deriveNpub(from: newValue)
                }
            }
        }
    }

    /// Save the patron, then register its NIP-05 and publish the kind-0 that
    /// claims it, signed by the patron's own nsec.
    private func add() {
        guard let npub = derivedNpub else { return }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNip05 = nip05.trimmingCharacters(in: .whitespacesAndNewlines)
        if !added {
            viewModel.addPatron(
                npub: npub,
                displayName: trimmedName,
                nsec: nsec.trimmingCharacters(in: .whitespacesAndNewlines),
                context: modelContext
            )
            // A duplicate npub is refused (the collection shows why); nothing was added.
            guard !viewModel.showingDuplicateAlert, viewModel.selectedPatron?.npub == npub else {
                dismiss()
                return
            }
            added = true
        }
        viewModel.selectedPatron?.nip05 = trimmedNip05.isEmpty ? nil : trimmedNip05
        try? modelContext.save()
        guard !trimmedNip05.isEmpty else {
            dismiss()
            return
        }
        nip05Save.run(
            npub: npub, previousNip05: nil, nip05: trimmedNip05,
            displayName: trimmedName, context: modelContext
        ) {
            dismiss()
        }
    }

    private func generateNewKeys() {
        do {
            let keys = try NostrKeyService.generateKeyPair()
            nsec = keys.nsec
            derivedNpub = keys.npub
            keyError = nil
            generatedKeys = true
        } catch {
            keyError = "Key generation failed: \(error.localizedDescription)"
        }
    }

    private func deriveNpub(from nsec: String) {
        let trimmed = nsec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            derivedNpub = nil
            keyError = nil
            return
        }
        do {
            derivedNpub = try NostrKeyService.npubFromNsec(trimmed)
            keyError = nil
        } catch {
            derivedNpub = nil
            keyError = error.localizedDescription
        }
    }
}

import SwiftUI
import UIKit
import PricingStudioCore

struct AddNWCConnectionSheet: View {
    let patronNpub: String
    var replacing: NWCEntry? = nil
    var onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .choose
    @State private var name = ""
    @State private var connectionURI = ""
    #if !targetEnvironment(macCatalyst)
    @State private var showScanner = false
    #endif
    @State private var isChecking = false
    @State private var failure: String?
    @State private var payInvoiceWarning = false

    private enum Step {
        case choose, needWallet, needString, enter
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .choose: choiceList
                case .needWallet: needWalletList
                case .needString: needStringList
                case .enter: enterForm
                }
            }
            .navigationTitle(replacing == nil ? "Add NWC connection" : "Replace connection string")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if step != .choose && replacing == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back") { goBack() }
                    }
                }
            }
            #if !targetEnvironment(macCatalyst)
            .sheet(isPresented: $showScanner) {
                NWCQRScannerSheet { code in
                    connectionURI = code
                }
            }
            #endif
        }
        .onAppear {
            if let replacing {
                name = replacing.name
                step = .enter
            }
        }
    }

    private var choiceList: some View {
        List {
            Section {
                choiceRow("I have a connection string", systemImage: "link") {
                    step = .enter
                }
                choiceRow("I have a Lightning wallet, but I don't have a connection string", systemImage: "wallet.pass") {
                    step = .needString
                }
                choiceRow("I need a Lightning wallet for my agent", systemImage: "plus.rectangle.on.folder") {
                    step = .needWallet
                }
            }
        }
    }

    private var needWalletList: some View {
        List {
            Section {
                Text("Use a Lightning wallet kept only for the agent.")
                Text("Fund it only with sats you are willing to let the agent spend.")
                Text("Phoenix cannot create an NWC connection.")
                    .foregroundStyle(.secondary)
            }
            Section("Wallets that can create NWC connections") {
                walletLink("Zeus", subtitle: "iPhone and Android", url: "https://zeusln.com")
                walletLink("Alby Hub", subtitle: "Desktop, Umbrel, Start9, cloud", url: "https://albyhub.com")
                walletLink("LNbits", subtitle: "Self-hosted", url: "https://lnbits.com")
                walletLink("Coinos", subtitle: "Web", url: "https://coinos.io")
                walletLink("Primal Wallet", subtitle: "iPhone, Android, web", url: "https://primal.net")
            }
            Section {
                Button("I have a connection string") { step = .enter }
            }
        }
    }

    private var needStringList: some View {
        List {
            Section {
                labeledStep(1, "Open the wallet's NWC or connections settings.")
                labeledStep(2, "Create a new app connection.")
                labeledStep(3, "Allow it to pay invoices.")
                labeledStep(4, "Set a spending budget and expiration if offered.")
            } footer: {
                Text("The wallet then shows a connection string beginning with nostr+walletconnect://, often also as a QR code.")
            }
            Section {
                Button("I have a connection string") { step = .enter }
            }
        }
    }

    private var enterForm: some View {
        Form {
            if replacing == nil {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.sentences)
                        .accessibilityLabel("Connection name")
                } footer: {
                    Text("Example: Agent wallet for BeesKnees")
                }
            }

            Section {
                SecureField("Connection string", text: $connectionURI)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Connection string")
                Button {
                    pasteConnectionString()
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .accessibilityLabel("Paste connection string")
                #if !targetEnvironment(macCatalyst)
                Button {
                    showScanner = true
                } label: {
                    Label("Scan QR code", systemImage: "qrcode.viewfinder")
                }
                #endif
            } footer: {
                Text("Starts with nostr+walletconnect://")
            }

            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityLabel(failure)
                }
            }

            if payInvoiceWarning {
                Section {
                    Label("This connection cannot pay invoices.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    if isChecking {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(replacing == nil ? "Check and save" : "Check and replace")
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(isChecking || connectionURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (replacing == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
    }

    private func choiceRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.primary)
                .frame(minHeight: 44, alignment: .leading)
        }
    }

    private func walletLink(_ title: String, subtitle: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        }
        .accessibilityLabel("\(title), \(subtitle)")
    }

    private func labeledStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.body.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .trailing)
            Text(text)
        }
        .frame(minHeight: 36, alignment: .leading)
    }

    private func pasteConnectionString() {
        guard let pasted = UIPasteboard.general.string, !pasted.isEmpty else { return }
        connectionURI = pasted
    }

    private func goBack() {
        failure = nil
        switch step {
        case .enter: step = .choose
        case .needWallet, .needString: step = .choose
        case .choose: break
        }
    }

    @MainActor
    private func save() async {
        failure = nil
        payInvoiceWarning = false
        isChecking = true
        defer { isChecking = false }

        let catalog = NWCAppClient.catalog()
        do {
            let entry: NWCEntry
            if let replacing {
                entry = try await catalog.replaceConnection(
                    patronNpub: patronNpub,
                    entryId: replacing.id,
                    connectionURI: connectionURI
                )
            } else {
                entry = try await catalog.add(
                    patronNpub: patronNpub,
                    name: name,
                    connectionURI: connectionURI
                )
            }
            connectionURI = ""
            if entry.payInvoiceAllowed == false {
                payInvoiceWarning = true
                onSaved()
                return
            }
            onSaved()
            dismiss()
        } catch {
            failure = (error as? NWCFailure)?.errorDescription ?? error.localizedDescription
        }
    }
}

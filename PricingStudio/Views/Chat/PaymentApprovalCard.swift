import DPYCAuthKit
import PricingStudioCore
import SwiftUI

/// Compact Approve / Deny card for an Agentic Pay `payment_approval` DM.
struct PaymentApprovalCard: View {
    let request: PaymentApproval.Request
    let dm: DecryptedDM
    let patronNpub: String
    let privateKeyHex: String?
    let publicKeyHex: String

    @State private var wallets: [NWCEntry] = []
    @State private var selectedWalletId: String?
    @State private var status: String?
    @State private var busy = false

    private var expired: Bool { request.isExpired() }
    private var settled: Bool {
        PaymentApprovalCoordinator.shared.ledgerStatus(requestId: request.requestId) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(request.dryRun ? "Ping" : "\(request.amountSats) sats")
                    .font(.headline)
                if request.dryRun {
                    Text("Dry run")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.15))
                        .clipShape(Capsule())
                }
                Spacer()
                Text(expired ? "Expired" : "Open")
                    .font(.caption)
                    .foregroundStyle(expired ? .red : .secondary)
            }

            if !request.originMcp.isEmpty {
                labeled("Origin", request.originMcp)
            }
            if !request.description.isEmpty {
                labeled("Note", request.description)
            } else if !request.agentNote.isEmpty {
                labeled("Note", request.agentNote)
            }

            if request.dryRun {
                EmptyView()
            } else if wallets.isEmpty {
                Text("Add an NWC wallet in Patron details.")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if wallets.count > 1 {
                Picker("Wallet", selection: $selectedWalletId) {
                    ForEach(wallets) { entry in
                        Text(entry.name).tag(Optional(entry.id))
                    }
                }
                .pickerStyle(.menu)
            } else if let only = wallets.first {
                labeled("Wallet", only.name)
            }

            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button("Deny") {
                    Task { await deny() }
                }
                .buttonStyle(.bordered)
                .disabled(busy || settled || privateKeyHex == nil)

                Button("Approve") {
                    Task { await approve() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || settled || expired || privateKeyHex == nil || (!request.dryRun && wallets.isEmpty))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            wallets = PaymentApprovalCoordinator.shared.wallets(patronNpub: patronNpub)
            selectedWalletId = PaymentApprovalCoordinator.shared.preferredWallet(patronNpub: patronNpub)?.id
            if let existing = PaymentApprovalCoordinator.shared.ledgerStatus(requestId: request.requestId) {
                status = existing == .settled ? "Already handled" : "Paying…"
            }
        }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .lineLimit(2)
        }
    }

    private func approve() async {
        guard let privateKeyHex else { return }
        busy = true
        status = await PaymentApprovalCoordinator.shared.approve(
            request: request,
            patronNpub: patronNpub,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: dm.senderPubkeyHex,
            rumorId: dm.messageId,
            walletId: selectedWalletId
        )
        busy = false
    }

    private func deny() async {
        guard let privateKeyHex else { return }
        busy = true
        status = await PaymentApprovalCoordinator.shared.deny(
            request: request,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: dm.senderPubkeyHex,
            rumorId: dm.messageId
        )
        busy = false
    }
}

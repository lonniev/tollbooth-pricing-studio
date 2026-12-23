import Foundation

/// Whether this device can run `pay_invoice` for a patron.
public enum PaymentApprovalWalletResolution: Equatable, Sendable {
    case ready(entryId: String, connection: NWCConnectionURI)
    case missing
    case unparseable
}

/// Picks the NWC connection a payment approval will use.
public enum PaymentApprovalWallet: Sendable {
    public static let missingError = "no NWC wallet"
    public static let unparseableError = "unparseable NWC connection"

    /// Same preference as the chat Approve card: a wallet that allows
    /// `pay_invoice`, otherwise the first saved entry.
    public static func preferredEntry(in entries: [NWCEntry]) -> NWCEntry? {
        entries.first(where: { $0.payInvoiceAllowed != false }) ?? entries.first
    }

    public static func resolve(
        store: any NWCStore,
        patronNpub: String,
        walletId: String?
    ) -> PaymentApprovalWalletResolution {
        let entries = (try? store.list(patronNpub: patronNpub)) ?? []
        guard !entries.isEmpty else { return .missing }

        let chosenId = walletId ?? preferredEntry(in: entries)?.id
        guard let chosenId,
              let record = try? store.record(patronNpub: patronNpub, entryId: chosenId) else {
            return .missing
        }
        guard let connection = try? NWCConnectionURIParser.parse(record.connectionURI) else {
            return .unparseable
        }
        return .ready(entryId: chosenId, connection: connection)
    }

    public static func error(for resolution: PaymentApprovalWalletResolution) -> String? {
        switch resolution {
        case .ready: return nil
        case .missing: return missingError
        case .unparseable: return unparseableError
        }
    }
}

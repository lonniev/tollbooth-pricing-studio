import Foundation

/// One saved NWC connection for a patron. The connection string is not part
/// of this value — it stays in the Keychain record and is never shown again.
public struct NWCEntry: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var patronNpub: String
    public var name: String
    public var walletName: String?
    public var lastTestSucceeded: Bool
    public var lastTestedAt: Date?
    public var payInvoiceAllowed: Bool?
    public var methods: [String]

    public init(
        id: String = UUID().uuidString,
        patronNpub: String,
        name: String,
        walletName: String? = nil,
        lastTestSucceeded: Bool = false,
        lastTestedAt: Date? = nil,
        payInvoiceAllowed: Bool? = nil,
        methods: [String] = []
    ) {
        self.id = id
        self.patronNpub = patronNpub
        self.name = name
        self.walletName = walletName
        self.lastTestSucceeded = lastTestSucceeded
        self.lastTestedAt = lastTestedAt
        self.payInvoiceAllowed = payInvoiceAllowed
        self.methods = methods
    }
}

/// Keychain payload: public metadata plus the connection string.
struct NWCStoredRecord: Equatable, Sendable, Codable {
    var entry: NWCEntry
    var connectionURI: String
}

/// What `get_info` reports about a wallet connection.
public struct NWCWalletInfo: Equatable, Sendable {
    public var alias: String?
    public var network: String?
    public var methods: [String]

    public init(alias: String?, network: String?, methods: [String]) {
        self.alias = alias
        self.network = network
        self.methods = methods
    }

    /// `nil` when the wallet did not report methods.
    public var payInvoiceAllowed: Bool? {
        guard !methods.isEmpty else { return nil }
        return methods.contains("pay_invoice")
    }
}

public enum NWCFailure: Error, Equatable, LocalizedError, Sendable {
    case invalidConnectionString
    case relayUnreachable
    case walletRefused
    case timeout
    case emptyName
    case missingInvoice
    case preimageMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidConnectionString: return "Invalid connection string"
        case .relayUnreachable: return "Relay unreachable"
        case .walletRefused: return "Wallet refused"
        case .timeout: return "Timeout"
        case .emptyName: return "Name required"
        case .missingInvoice: return "Invoice required"
        case .preimageMismatch: return "Payment proof did not match"
        }
    }
}

/// Successful NIP-47 `pay_invoice` result. The preimage is a payment proof
/// and must not be logged.
public struct NWCPayInvoiceResult: Equatable, Sendable {
    public var preimage: String

    public init(preimage: String) {
        self.preimage = preimage
    }
}

import Foundation

/// A parsed Nostr Wallet Connect connection string (NIP-47).
///
/// The secret is a spending credential. `description` never includes it,
/// and parse errors never quote the original string.
public struct NWCConnectionURI: Equatable, Sendable, CustomStringConvertible {
    public let walletPubkey: String
    public let relays: [String]
    public let secret: String
    public let lud16: String?

    public var description: String {
        "NWCConnectionURI(wallet: \(walletPubkey.prefix(8))…, relays: \(relays.count))"
    }

    public init(walletPubkey: String, relays: [String], secret: String, lud16: String? = nil) {
        self.walletPubkey = walletPubkey
        self.relays = relays
        self.secret = secret
        self.lud16 = lud16
    }
}

public enum NWCConnectionURIError: Error, Equatable, LocalizedError, Sendable {
    case empty
    case tooLong
    case invalidScheme
    case missingWalletPubkey
    case missingSecret
    case missingRelay
    case tooManyRelays
    case invalidRelay

    public var errorDescription: String? {
        switch self {
        case .empty, .tooLong, .invalidScheme, .missingWalletPubkey, .missingSecret:
            return "Invalid connection string"
        case .missingRelay:
            return "Invalid connection string"
        case .tooManyRelays, .invalidRelay:
            return "Invalid connection string"
        }
    }
}

public enum NWCConnectionURIParser {
    public static let maxURILength = 2048
    public static let maxRelays = 5
    private static let schemes: Set<String> = ["nostr+walletconnect", "nostrwalletconnect"]

    /// Read a `nostr+walletconnect://` connection string.
    /// Error messages never quote the string, which carries the secret.
    public static func parse(_ uri: String) throws -> NWCConnectionURI {
        let text = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NWCConnectionURIError.empty }
        guard text.count <= maxURILength else { throw NWCConnectionURIError.tooLong }

        guard let schemeEnd = text.firstIndex(of: ":") else {
            throw NWCConnectionURIError.invalidScheme
        }
        let scheme = text[..<schemeEnd].lowercased()
        guard schemes.contains(scheme) else { throw NWCConnectionURIError.invalidScheme }

        var rest = String(text[text.index(after: schemeEnd)...])
        if rest.hasPrefix("//") {
            rest.removeFirst(2)
        }

        let body: String
        let query: String
        if let q = rest.firstIndex(of: "?") {
            body = String(rest[..<q])
            query = String(rest[rest.index(after: q)...])
        } else {
            body = rest
            query = ""
        }

        let walletPubkey = body.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard isHex64(walletPubkey) else { throw NWCConnectionURIError.missingWalletPubkey }

        let params = queryItems(query)
        let secrets = params["secret"] ?? []
        guard secrets.count == 1, isHex64(secrets[0].lowercased()) else {
            throw NWCConnectionURIError.missingSecret
        }

        var relays: [String] = []
        var seen = Set<String>()
        for raw in params["relay"] ?? [] {
            let relay = try checkedRelay(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            if seen.insert(relay).inserted {
                relays.append(relay)
            }
        }
        guard !relays.isEmpty else { throw NWCConnectionURIError.missingRelay }
        guard relays.count <= maxRelays else { throw NWCConnectionURIError.tooManyRelays }

        let lud16 = params["lud16"]?.first
        return NWCConnectionURI(
            walletPubkey: walletPubkey,
            relays: relays,
            secret: secrets[0].lowercased(),
            lud16: lud16
        )
    }

    public static func isValid(_ uri: String) -> Bool {
        (try? parse(uri)) != nil
    }

    private static func isHex64(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }

    private static func checkedRelay(_ url: String) throws -> String {
        guard let parts = URLComponents(string: url),
              parts.scheme?.lowercased() == "wss",
              let host = parts.host, !host.isEmpty else {
            throw NWCConnectionURIError.invalidRelay
        }
        return url
    }

    /// Parse a query string, keeping repeated keys (NIP-47 allows several `relay=`).
    private static func queryItems(_ query: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        guard !query.isEmpty else { return result }
        for pair in query.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let value: String
            if parts.count == 2 {
                value = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            } else {
                value = ""
            }
            if value.isEmpty { continue }
            result[key, default: []].append(value)
        }
        return result
    }
}

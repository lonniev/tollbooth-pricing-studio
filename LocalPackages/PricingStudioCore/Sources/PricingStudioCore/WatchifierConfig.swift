import Foundation

/// APNs environment a Watch token was minted under.
public enum WatchifierEnvironment: String, Sendable, Codable, CaseIterable {
    case production
    case sandbox

    /// Default tollbooth-watchifier origin for this environment. A patron who
    /// self-hosts overrides it with `WatchifierPreferences.bridgeURLString`.
    public var defaultBridgeURLString: String {
        switch self {
        case .production: WatchifierPreferences.productionBridgeURLString
        case .sandbox: WatchifierPreferences.sandboxBridgeURLString
        }
    }
}

/// UserDefaults-backed Watchifier settings shared by the iPhone settings
/// sheet and the independent watchOS app.
///
/// The APNs device token, when present, is stored so a later unregister can
/// name the same device. Callers that show status use `redactedDeviceToken`
/// and never display or log the full token. This type never sees an nsec.
public struct WatchifierPreferences: Equatable, Sendable {

    public static let bridgeURLKey = "watchifier.bridgeURLString"
    public static let approvalsOnWatchKey = "watchifier.approvalsOnWatchEnabled"
    public static let registeredTokenKey = "watchifier.registeredWatchTokenHex"
    public static let lastRegisteredAtKey = "watchifier.lastRegisteredAt"
    public static let lastErrorKey = "watchifier.lastError"
    /// Token + identity + timestamp for registrations that should not be repeated.
    public static let registrationLedgerKey = "watchifier.registrationLedger"

    public static let productionBridgeURLString = "https://watchifier.tollbooth-dpyc.com"
    public static let sandboxBridgeURLString = "https://watchifier-sandbox.tollbooth-dpyc.com"

    public var bridgeURLString: String
    public var approvalsOnWatchEnabled: Bool
    public var registeredWatchTokenHex: String?
    public var lastRegisteredAt: Date?
    public var lastError: String?

    public init(
        bridgeURLString: String = WatchifierPreferences.productionBridgeURLString,
        approvalsOnWatchEnabled: Bool = false,
        registeredWatchTokenHex: String? = nil,
        lastRegisteredAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.bridgeURLString = bridgeURLString
        self.approvalsOnWatchEnabled = approvalsOnWatchEnabled
        self.registeredWatchTokenHex = registeredWatchTokenHex
        self.lastRegisteredAt = lastRegisteredAt
        self.lastError = lastError
    }

    /// The stored bridge URL when it is http or https, otherwise production.
    public var resolvedBridgeURL: URL {
        if let url = Self.validBridgeURL(bridgeURLString) { return url }
        return URL(string: Self.productionBridgeURLString)!
    }

    /// A short token hint safe to put in Settings. The full token is not returned.
    public var registeredTokenPreview: String? {
        registeredWatchTokenHex.map(Self.redactedDeviceToken)
    }

    public static func load(from defaults: UserDefaults = .standard) -> WatchifierPreferences {
        let storedURL = defaults.string(forKey: bridgeURLKey)
        let bridge = (storedURL?.isEmpty == false) ? storedURL! : productionBridgeURLString
        let token = defaults.string(forKey: registeredTokenKey)
        return WatchifierPreferences(
            bridgeURLString: bridge,
            approvalsOnWatchEnabled: defaults.bool(forKey: approvalsOnWatchKey),
            registeredWatchTokenHex: (token?.isEmpty == false) ? token : nil,
            lastRegisteredAt: defaults.object(forKey: lastRegisteredAtKey) as? Date,
            lastError: defaults.string(forKey: lastErrorKey)
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(bridgeURLString, forKey: Self.bridgeURLKey)
        defaults.set(approvalsOnWatchEnabled, forKey: Self.approvalsOnWatchKey)
        if let registeredWatchTokenHex, !registeredWatchTokenHex.isEmpty {
            defaults.set(registeredWatchTokenHex, forKey: Self.registeredTokenKey)
        } else {
            defaults.removeObject(forKey: Self.registeredTokenKey)
        }
        if let lastRegisteredAt {
            defaults.set(lastRegisteredAt, forKey: Self.lastRegisteredAtKey)
        } else {
            defaults.removeObject(forKey: Self.lastRegisteredAtKey)
        }
        if let lastError, !lastError.isEmpty {
            defaults.set(lastError, forKey: Self.lastErrorKey)
        } else {
            defaults.removeObject(forKey: Self.lastErrorKey)
        }
    }

    public static func approvalsOnWatchEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: approvalsOnWatchKey)
    }

    public static func setApprovalsOnWatchEnabled(
        _ enabled: Bool,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(enabled, forKey: approvalsOnWatchKey)
    }

    /// Persist `raw` when it is an http or https URL with a host.
    /// Returns a message when it is not, and leaves the stored URL alone.
    @discardableResult
    public static func setBridgeURLString(
        _ raw: String,
        in defaults: UserDefaults = .standard
    ) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validBridgeURL(trimmed) != nil else {
            return "Watchifier URL must be an http or https address."
        }
        defaults.set(trimmed, forKey: bridgeURLKey)
        return nil
    }

    public static func setRegisteredWatchToken(
        _ tokenHex: String?,
        at date: Date?,
        in defaults: UserDefaults = .standard
    ) {
        if let tokenHex, !tokenHex.isEmpty {
            defaults.set(tokenHex, forKey: registeredTokenKey)
        } else {
            defaults.removeObject(forKey: registeredTokenKey)
        }
        if let date {
            defaults.set(date, forKey: lastRegisteredAtKey)
        } else {
            defaults.removeObject(forKey: lastRegisteredAtKey)
        }
    }

    public static func setLastError(_ message: String?, in defaults: UserDefaults = .standard) {
        if let message, !message.isEmpty {
            defaults.set(message, forKey: lastErrorKey)
        } else {
            defaults.removeObject(forKey: lastErrorKey)
        }
    }

    /// Replace a full device token with a hint. Tokens shorter than 16 hex
    /// characters collapse to a fixed word so a short token is not shown whole.
    public static func redactedDeviceToken(_ token: String) -> String {
        let hex = token.filter { !$0.isWhitespace }
        guard hex.count >= 16 else { return "registered" }
        return "\(hex.prefix(4))…\(hex.suffix(4))"
    }

    /// Remove `token` from `message` when the server echoed it.
    public static func scrubbing(_ message: String, deviceToken: String?) -> String {
        guard let deviceToken else { return message }
        let trimmed = deviceToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, message.contains(trimmed) else { return message }
        return message.replacingOccurrences(of: trimmed, with: redactedDeviceToken(trimmed))
    }

    public static func validBridgeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

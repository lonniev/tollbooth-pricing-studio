import Foundation

/// Device class Watchifier stores for an iPhone or iPad APNs token.
public enum WatchifierPhonePlatform: String, Sendable, Codable, CaseIterable {
    case ios
    case ipados
}

/// CamelCase `POST /register` body for Pricing Studio on iPhone and iPad.
///
/// Watch clients keep the older snake_case body and omit `platform`.
/// Watchifier accepts both key styles; phone wakes require `platform`.
public struct WatchifierPhoneRegisterBody: Equatable, Sendable, Codable {
    public var deviceToken: String
    public var platform: String
    public var environment: String
    public var bundleId: String
    public var relays: [String]

    public init(
        deviceToken: String,
        platform: String,
        environment: String,
        bundleId: String,
        relays: [String]
    ) {
        self.deviceToken = deviceToken
        self.platform = platform
        self.environment = environment
        self.bundleId = bundleId
        self.relays = relays
    }
}

/// Builds the iPhone / iPad Watchifier registration payload.
public enum WatchifierPhoneRegistration: Sendable {
    public static let defaultBundleId = "com.tollbooth.dpyc.PricingStudio"
    /// Federation primary used when the configured set is empty or does
    /// not already include it. Matches ``RelayRegistry/defaultRelay``.
    public static let defaultRelay = RelayRegistry.defaultRelay

    /// DEBUG / development APNs tokens register as `sandbox`. Release is
    /// `production`. Watchifier also accepts `development` and stores sandbox.
    public static func environment(
        from apns: CourierBridgeWake.APNsEnvironment
    ) -> WatchifierEnvironment {
        switch apns {
        case .development: return .sandbox
        case .production: return .production
        }
    }

    public static func relays(from configured: [URL]) -> [String] {
        var urls = configured.map(\.absoluteString).filter { $0.hasPrefix("wss://") }
        if !urls.contains(defaultRelay) {
            urls.append(defaultRelay)
        }
        return urls
    }

    public static func makeBody(
        deviceToken: String,
        platform: WatchifierPhonePlatform,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) -> WatchifierPhoneRegisterBody {
        WatchifierPhoneRegisterBody(
            deviceToken: deviceToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            platform: platform.rawValue,
            environment: environment.rawValue,
            bundleId: bundleId.isEmpty ? defaultBundleId : bundleId,
            relays: Self.relays(from: relays)
        )
    }
}

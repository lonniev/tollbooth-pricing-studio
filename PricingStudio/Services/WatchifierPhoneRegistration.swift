import CryptoKit
import DPYCAuthKit
import Foundation
import PricingStudioCore
import UIKit

/// Registers this iPhone or iPad APNs token with Watchifier so a Watch
/// consent publish can silent-wake Studio to drain relays and pay.
///
/// NIP-98 is signed as each keyed patron. Failures are logged and never
/// block launch or the Courier Bridge token store.
@MainActor
enum WatchifierPhoneRegistrar {
    static let knownPatronNpubsKey = "dm.knownPatronNpubs"

    static func snapshotPatronNpubs(_ npubs: [String]) {
        UserDefaults.standard.set(npubs, forKey: knownPatronNpubsKey)
    }

    static func registerIfReady() async {
        guard let registration = CourierBridgeTokenStore.load() else { return }
        let patrons = keyedPatronNpubs()
        guard !patrons.isEmpty else { return }

        let platform: WatchifierPhonePlatform =
            UIDevice.current.userInterfaceIdiom == .pad ? .ipados : .ios
        let environment = WatchifierPhoneRegistration.environment(from: registration.environment)
        let prefs = WatchifierPreferences.load()
        let relays = RelaySettings.shared.relayURLs

        for npub in patrons {
            guard let nsec = KeychainService.loadNsec(forNpub: npub),
                  let privateKeyHex = try? NostrKeyService.privateKeyHexFromNsec(nsec),
                  let publicKeyHex = try? NostrKeyService.publicKeyHexFromNpub(npub) else {
                continue
            }
            let client = WatchifierClient(
                baseURL: prefs.resolvedBridgeURL,
                transport: URLSessionWatchifierTransport()
            ) { request in
                try authorizationHeader(
                    for: request,
                    privateKeyHex: privateKeyHex,
                    publicKeyHex: publicKeyHex
                )
            }
            do {
                try await client.registerPhone(
                    deviceToken: registration.deviceTokenHex,
                    platform: platform,
                    environment: environment,
                    bundleId: registration.bundleId,
                    relays: relays
                )
                TrafficLogger.shared.log(
                    .outbound,
                    label: "Watchifier",
                    detail: "registered \(platform.rawValue) APNs token for \(npub.prefix(12))…",
                    npub: npub
                )
            } catch {
                TrafficLogger.shared.log(
                    .error,
                    label: "Watchifier",
                    detail: "phone register failed: \(error.localizedDescription)",
                    npub: npub
                )
            }
        }
    }

    private static func keyedPatronNpubs() -> [String] {
        let stored = (UserDefaults.standard.array(forKey: knownPatronNpubsKey) as? [String]) ?? []
        return stored.filter { KeychainService.loadNsec(forNpub: $0) != nil }
    }

    nonisolated private static func authorizationHeader(
        for request: URLRequest,
        privateKeyHex: String,
        publicKeyHex: String
    ) throws -> String {
        let body = request.httpBody ?? Data()
        let payload = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let tags = [
            ["u", request.url?.absoluteString ?? ""],
            ["method", (request.httpMethod ?? "GET").uppercased()],
            ["payload", payload],
            ["nonce", UUID().uuidString],
        ]
        let event = try NostrEvent.signed(
            kind: .httpAuth,
            content: "",
            tags: tags,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(event)
        return "Nostr " + data.base64EncodedString()
    }
}

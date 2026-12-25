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
                try NIP98Authorization.header(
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
}

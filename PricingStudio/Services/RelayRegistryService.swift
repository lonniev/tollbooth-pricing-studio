import Foundation
import PricingStudioCore

/// Fetches the DPYC federation's supported Nostr relay set from the community
/// registry (`dpyc-community/relays.json`) — the single source of truth. There
/// is no hardcoded relay list in the app; the cached set lives in
/// ``RelaySettings`` with a 1-hour TTL.
enum RelayRegistryService {

    private static let relaysURL = RelayRegistry.registryURL

    /// Fetch the supported relay URLs, ordered primary-first. Throws on
    /// network/parse failure so the caller can keep serving its cached set.
    static func fetchRelays() async throws -> [String] {
        let urlString = relaysURL.absoluteString
        await MainActor.run {
            TrafficLogger.shared.logHTTP(label: "Relays Fetch", method: "GET", url: urlString)
        }

        let (data, response) = try await URLSession.shared.data(from: relaysURL)
        let http = response as? HTTPURLResponse
        let statusCode = http?.statusCode ?? 0
        let responseHeaders = (http?.allHeaderFields as? [String: String]) ?? [:]
        let bodyPreview = String(data: data.prefix(2000), encoding: .utf8) ?? "<\(data.count) bytes>"

        guard statusCode == 200 else {
            await MainActor.run {
                TrafficLogger.shared.logHTTP(
                    label: "Relays Fetch Failed",
                    method: "GET",
                    url: urlString,
                    statusCode: statusCode,
                    responseHeaders: responseHeaders,
                    responseBody: bodyPreview,
                    error: "HTTP \(statusCode)"
                )
            }
            throw RelayRegistryError.fetchFailed
        }

        // Primary first, then array order; keep relay URLs and de-duplicate.
        let ordered = try RelayRegistry.orderedRelays(from: data)

        await MainActor.run {
            TrafficLogger.shared.logHTTP(
                label: "Relays → \(ordered.count) relays",
                method: "GET",
                url: urlString,
                statusCode: 200,
                responseHeaders: responseHeaders,
                responseBody: bodyPreview
            )
        }

        guard !ordered.isEmpty else { throw RelayRegistryError.empty }
        return ordered
    }
}

enum RelayRegistryError: LocalizedError {
    case fetchFailed
    case empty

    var errorDescription: String? {
        switch self {
        case .fetchFailed:
            return "Failed to fetch the DPYC relay registry"
        case .empty:
            return "The DPYC relay registry contained no relays"
        }
    }
}

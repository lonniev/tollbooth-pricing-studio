import Foundation

/// A raw kind-1059 gift wrap as tollbooth-watchifier returns it.
/// The client does not decrypt. The device that holds the Patron key does.
public struct WatchifierWrappedEvent: Equatable, Sendable, Codable {
    public let id: String
    public let pubkey: String
    public let created_at: Int
    public let kind: Int
    public let tags: [[String]]
    public let content: String
    public let sig: String

    public init(
        id: String,
        pubkey: String,
        created_at: Int,
        kind: Int,
        tags: [[String]],
        content: String,
        sig: String
    ) {
        self.id = id
        self.pubkey = pubkey
        self.created_at = created_at
        self.kind = kind
        self.tags = tags
        self.content = content
        self.sig = sig
    }
}

/// What `POST /publish` answers after the bridge submits a signed event.
public struct WatchifierPublishReceipt: Equatable, Sendable, Decodable {
    public let ok: Bool
    public let eventId: String?
    public let relay: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case eventId = "event_id"
        case relay
    }

    public init(ok: Bool, eventId: String?, relay: String?) {
        self.ok = ok
        self.eventId = eventId
        self.relay = relay
    }
}

public enum WatchifierClientError: Error, Equatable, Sendable, LocalizedError {
    case invalidDeviceToken
    case invalidSignedEvent
    case missingResolveEventId
    case signerFailed(String)
    /// The caller's task was cancelled. Watchifier may still have answered
    /// 200. This is not an outage and must not be shown on the face.
    case cancelled
    case transport(String)
    case http(status: Int, code: String?, message: String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDeviceToken:
            return "The APNs device token was rejected."
        case .invalidSignedEvent:
            return "The signed event was not a JSON object."
        case .missingResolveEventId:
            return "Watchifier needs the pending event id to clear the request."
        case .signerFailed(let message):
            return message
        case .cancelled:
            return "The request was cancelled."
        case .transport(let message):
            return message
        case .http(let status, _, let message):
            return "Watchifier HTTP \(status): \(message)"
        case .decoding(let message):
            return message
        }
    }
}

/// One HTTP round trip. Tests inject a fake; the app uses `URLSession`.
public protocol WatchifierHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionWatchifierTransport: WatchifierHTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WatchifierClientError.transport("The Watchifier response was not HTTP.")
        }
        return (data, http)
    }
}

/// Produces the NIP-98 `Authorization` header value for one request.
///
/// The value is `Nostr <base64>` of a kind-27235 event signed by the Patron's
/// key. PricingStudioCore stays free of key material: the watch and the iPhone
/// build that header with DPYCAuthKit and pass it in. A returned string that
/// is only the base64 payload is prefixed with `Nostr `.
public protocol WatchifierNIP98Signing: Sendable {
    func authorizationHeader(for request: URLRequest) async throws -> String
}

public struct WatchifierNIP98Signer: WatchifierNIP98Signing {
    private let sign: @Sendable (URLRequest) async throws -> String

    public init(_ sign: @escaping @Sendable (URLRequest) async throws -> String) {
        self.sign = sign
    }

    public func authorizationHeader(for request: URLRequest) async throws -> String {
        try await sign(request)
    }
}

/// HTTPS client for tollbooth-watchifier.
///
/// `POST /register`, `DELETE /register`, `GET /pending`, `POST /publish`.
/// Every call attaches a NIP-98 header. This type never logs a private key,
/// an `Authorization` header, or a full APNs device token. Error text that
/// echoes a token is scrubbed before it leaves the client.
public struct WatchifierClient: Sendable {
    public let baseURL: URL
    public let transport: any WatchifierHTTPTransport
    public let signer: any WatchifierNIP98Signing

    public init(
        baseURL: URL,
        transport: any WatchifierHTTPTransport,
        signer: any WatchifierNIP98Signing
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.signer = signer
    }

    public init(
        baseURL: URL,
        transport: any WatchifierHTTPTransport,
        signer: @escaping @Sendable (URLRequest) async throws -> String
    ) {
        self.init(
            baseURL: baseURL,
            transport: transport,
            signer: WatchifierNIP98Signer(signer)
        )
    }

    /// `POST /register` — hand the patron's bridge this Watch's APNs token.
    public func register(
        deviceToken: String,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {
        let token = try Self.validateDeviceToken(deviceToken)
        let body = RegisterBody(
            deviceToken: token,
            environment: environment.rawValue,
            bundleId: bundleId,
            relays: relays.map(\.absoluteString)
        )
        let request = try makeRequest(method: "POST", path: "register", json: try encode(body))
        _ = try await perform(request, scrubbing: token)
    }

    /// `POST /register` — hand Watchifier this iPhone or iPad APNs token.
    ///
    /// Watch registrations omit `platform` and stay on the snake_case Watch
    /// body. Phone registrations send the camelCase contract Watchifier uses
    /// to wake Pricing Studio after a Watch consent publish.
    public func registerPhone(
        deviceToken: String,
        platform: WatchifierPhonePlatform,
        environment: WatchifierEnvironment,
        bundleId: String,
        relays: [URL]
    ) async throws {
        let token = try Self.validateDeviceToken(deviceToken)
        let body = WatchifierPhoneRegistration.makeBody(
            deviceToken: token,
            platform: platform,
            environment: environment,
            bundleId: bundleId,
            relays: relays
        )
        let request = try makeRequest(method: "POST", path: "register", json: try encode(body))
        _ = try await perform(request, scrubbing: token)
    }

    /// `DELETE /register` — drop a previously registered Watch token.
    public func unregister(deviceToken: String) async throws {
        let token = try Self.validateDeviceToken(deviceToken)
        let body = UnregisterBody(deviceToken: token)
        let request = try makeRequest(method: "DELETE", path: "register", json: try encode(body))
        _ = try await perform(request, scrubbing: token)
    }

    /// `GET /pending` — raw kind-1059 events. The device decrypts them.
    public func fetchPending() async throws -> [WatchifierWrappedEvent] {
        let request = try makeRequest(method: "GET", path: "pending", json: nil)
        let (data, _) = try await perform(request, scrubbing: nil)
        if data.isEmpty { return [] }
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(PendingEnvelope.self, from: data) {
            return envelope.events
        }
        if let events = try? decoder.decode([WatchifierWrappedEvent].self, from: data) {
            return events
        }
        throw WatchifierClientError.decoding("Watchifier pending list could not be read.")
    }

    /// `POST /publish` — submit an already-signed event to one relay.
    ///
    /// `resolveEventId` is the pending wrap's event id, the key
    /// tollbooth-watchifier deletes from `pending:`. The hub reads
    /// `resolve_event_id` or `resolveEventId` as that string. A boolean does
    /// not match the key, so the wrap stays pending and the Watch offers it again.
    public func publish(
        signedEventJSON: Data,
        relayURL: URL,
        resolveEventId: String
    ) async throws -> WatchifierPublishReceipt {
        guard let event = try? JSONSerialization.jsonObject(with: signedEventJSON) as? [String: Any] else {
            throw WatchifierClientError.invalidSignedEvent
        }
        let resolveId = resolveEventId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolveId.isEmpty else {
            throw WatchifierClientError.missingResolveEventId
        }
        let payload: [String: Any] = [
            "event": event,
            "relay": relayURL.absoluteString,
            "resolve_event_id": resolveId,
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw WatchifierClientError.invalidSignedEvent
        }
        let request = try makeRequest(method: "POST", path: "publish", json: body)
        let (data, _) = try await perform(request, scrubbing: nil)
        if data.isEmpty {
            return WatchifierPublishReceipt(ok: true, eventId: nil, relay: relayURL.absoluteString)
        }
        guard let receipt = try? JSONDecoder().decode(WatchifierPublishReceipt.self, from: data) else {
            throw WatchifierClientError.decoding("Watchifier publish receipt could not be read.")
        }
        return receipt
    }

    // MARK: - Wire

    private struct RegisterBody: Encodable {
        let deviceToken: String
        let environment: String
        let bundleId: String
        let relays: [String]

        enum CodingKeys: String, CodingKey {
            case deviceToken = "device_token"
            case environment
            case bundleId = "bundle_id"
            case relays
        }
    }

    private struct UnregisterBody: Encodable {
        let deviceToken: String

        enum CodingKeys: String, CodingKey {
            case deviceToken = "device_token"
        }
    }

    private struct PendingEnvelope: Decodable {
        let events: [WatchifierWrappedEvent]
    }

    private struct ErrorBody: Decodable {
        let error: String?
        let message: String?
        let code: String?
    }

    private func endpoint(_ path: String) -> URL {
        baseURL.appendingPathComponent(path)
    }

    private func encode<Body: Encodable>(_ body: Body) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(body)
    }

    private func makeRequest(method: String, path: String, json: Data?) throws -> URLRequest {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            request.httpBody = json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func perform(
        _ request: URLRequest,
        scrubbing token: String?
    ) async throws -> (Data, HTTPURLResponse) {
        var signed = request
        let header: String
        do {
            header = try await signer.authorizationHeader(for: signed)
        } catch let error as WatchifierClientError {
            throw error
        } catch is CancellationError {
            throw WatchifierClientError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw WatchifierClientError.cancelled
        } catch {
            throw WatchifierClientError.signerFailed(
                WatchifierPreferences.scrubbing(error.localizedDescription, deviceToken: token)
            )
        }
        let value = header.hasPrefix("Nostr ") ? header : "Nostr \(header)"
        signed.setValue(value, forHTTPHeaderField: "Authorization")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: signed)
        } catch let error as WatchifierClientError {
            throw error
        } catch is CancellationError {
            throw WatchifierClientError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw WatchifierClientError.cancelled
        } catch {
            throw WatchifierClientError.transport(
                WatchifierPreferences.scrubbing(error.localizedDescription, deviceToken: token)
            )
        }
        guard (200..<300).contains(response.statusCode) else {
            throw httpError(status: response.statusCode, data: data, token: token)
        }
        return (data, response)
    }

    private func httpError(status: Int, data: Data, token: String?) -> WatchifierClientError {
        let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let raw = parsed?.message ?? parsed?.error ?? "request failed"
        let message = WatchifierPreferences.scrubbing(raw, deviceToken: token)
        return .http(status: status, code: parsed?.code, message: message)
    }

    private static func validateDeviceToken(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = trimmed.allSatisfy { $0.isHexDigit }
        guard !trimmed.isEmpty, trimmed.count.isMultiple(of: 2), hex else {
            throw WatchifierClientError.invalidDeviceToken
        }
        return trimmed
    }
}

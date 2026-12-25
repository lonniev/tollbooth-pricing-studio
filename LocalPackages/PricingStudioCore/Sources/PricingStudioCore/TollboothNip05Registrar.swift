import CryptoKit
import DPYCAuthKit
import Foundation

// MARK: - @tollbooth-dpyc.org names

/// The `@tollbooth-dpyc.org` NIP-05 namespace.
///
/// `https://tollbooth-dpyc.org/.well-known/nostr.json` is served live by
/// tollbooth-relay from its allowlist, so a name exists there only once the
/// relay's NIP-86 `setnip05` method records it. Publishing a kind-0 that
/// claims the name is not enough: clients fetch `nostr.json` to verify it.
/// Names on any other domain are someone else's to serve and are never sent
/// to the relay.
public enum TollboothNip05 {
    public static let domain = "tollbooth-dpyc.org"
    /// tollbooth-relay's NIP-86 management endpoint.
    public static let managementURL = URL(string: "https://relay.tollbooth-dpyc.org/")!
    /// Where NIP-05 clients verify a name; tollbooth-relay serves it from the same allowlist.
    public static let wellKnownURL = URL(string: "https://tollbooth-dpyc.org/.well-known/nostr.json")!

    /// The lowercased local-part when `nip05` is a `@tollbooth-dpyc.org`
    /// address, else nil. A bare name with no domain is not ours.
    public static func localPart(of nip05: String?) -> String? {
        guard let value = nip05?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let at = value.lastIndex(of: "@"),
              value[value.index(after: at)...] == domain
        else { return nil }
        let local = String(value[..<at])
        return local.isEmpty ? nil : local
    }

    /// What Save must ask the relay to do for one pubkey.
    public enum Change: Equatable, Sendable {
        /// Neither name is ours: no relay call.
        case none
        /// Hold `local@tollbooth-dpyc.org` for the pubkey. Asked on every
        /// Save, so a name that never reached `nostr.json` is repaired; one
        /// already served for the pubkey costs a read and no signature.
        case register(local: String)
        /// The pubkey held `local@tollbooth-dpyc.org` and no longer claims a
        /// name there.
        case clear(local: String)
    }

    public static func change(from previous: String?, to new: String?) -> Change {
        if let local = localPart(of: new) { return .register(local: local) }
        if let local = localPart(of: previous) { return .clear(local: local) }
        return .none
    }
}

// MARK: - NIP-98

/// NIP-98 HTTP Auth: `Nostr <base64>` of a kind-27235 event whose tags bind
/// the request's URL, method and body hash.
public enum NIP98Authorization {
    /// Lowercase hex SHA-256 of `body`, the `payload` tag value.
    public static func payloadHash(_ body: Data) -> String {
        SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    /// The tags of a NIP-98 event for `request`.
    public static func tags(for request: URLRequest, nonce: String = UUID().uuidString) -> [[String]] {
        [
            ["u", request.url?.absoluteString ?? ""],
            ["method", (request.httpMethod ?? "GET").uppercased()],
            ["payload", payloadHash(request.httpBody ?? Data())],
            ["nonce", nonce],
        ]
    }

    /// The `Authorization` header value for `request`, signed by the key pair.
    public static func header(
        for request: URLRequest,
        privateKeyHex: String,
        publicKeyHex: String,
        createdAt: Int? = nil
    ) throws -> String {
        let event = try NostrEvent.signed(
            kind: .httpAuth,
            content: "",
            tags: tags(for: request),
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            createdAt: createdAt
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return "Nostr " + (try encoder.encode(event)).base64EncodedString()
    }
}

// MARK: - NIP-86 client

/// One HTTP round trip. Tests inject a fake; the app uses `URLSession`.
public protocol Nip86HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionNip86Transport: Nip86HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw Nip86Error.transport("The relay's response was not HTTP.")
        }
        return (data, http)
    }
}

/// A key that may sign NIP-86 requests. The relay accepts only pubkeys it
/// already trusts to manage it (its `source = 'nip05'` allowlist rows); the
/// key's own NIP-05 name plays no part.
public struct Nip86Signer: Sendable {
    public let pubkeyHex: String
    private let authorize: @Sendable (URLRequest) async throws -> String

    public init(pubkeyHex: String, authorize: @escaping @Sendable (URLRequest) async throws -> String) {
        self.pubkeyHex = pubkeyHex
        self.authorize = authorize
    }

    /// Sign with a key pair held in memory.
    public init(privateKeyHex: String, publicKeyHex: String) {
        self.init(pubkeyHex: publicKeyHex) { request in
            try NIP98Authorization.header(for: request, privateKeyHex: privateKeyHex, publicKeyHex: publicKeyHex)
        }
    }

    func authorizationHeader(for request: URLRequest) async throws -> String {
        try await authorize(request)
    }

    /// The npubs to try as signers for `target`, in order: `target` itself
    /// (an identity the relay already trusts signs for itself), then each
    /// voucher once. A brand-new identity is not trusted yet, so a voucher
    /// such as an Authority or Operator key vouches for it.
    public static func candidateNpubs(for target: String, vouchers: [String]) -> [String] {
        var seen = Set<String>()
        return ([target] + vouchers).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

public enum Nip86Error: Error, Equatable, Sendable, LocalizedError {
    /// No signing key is held on this device.
    case noSigner
    /// The relay refused every held key as a manager.
    case noTrustedSigner(tried: Int)
    /// Another pubkey already holds the name.
    case nameTaken(String)
    /// The relay answered with an error, such as an invalid name.
    case rejected(String)
    /// The relay rejected the NIP-98 header (often a device clock out of step).
    case unauthorized(String)
    case http(status: Int, message: String)
    case transport(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .noSigner:
            return "No key on this device can register @\(TollboothNip05.domain) names. Add the nsec of an Authority or Operator the relay already trusts, then Save again."
        case .noTrustedSigner(let tried):
            let keys = tried == 1 ? "the 1 key" : "any of the \(tried) keys"
            return "relay.tollbooth-dpyc.org does not trust \(keys) on this device to register @\(TollboothNip05.domain) names. Add the nsec of an Authority or Operator it already trusts, then Save again."
        case .nameTaken(let nip05):
            return "\(nip05) is already held by another npub. Choose a different name, then Save again."
        case .rejected(let message):
            return "relay.tollbooth-dpyc.org refused the name: \(message)"
        case .unauthorized(let message):
            return "relay.tollbooth-dpyc.org rejected the signed request (\(message)). Check the device clock, then Save again."
        case .http(let status, let message):
            return "relay.tollbooth-dpyc.org HTTP \(status): \(message)"
        case .transport(let message):
            return "relay.tollbooth-dpyc.org could not be reached: \(message)"
        case .decoding(let message):
            return "relay.tollbooth-dpyc.org sent an unreadable reply: \(message)"
        }
    }
}

/// Registers and clears `@tollbooth-dpyc.org` names on tollbooth-relay with
/// NIP-86 `setnip05`, vouching with `allowpubkey` for a pubkey the relay
/// has not seen yet. Every request is NIP-98 signed; this type never logs a
/// key or an `Authorization` header.
public struct TollboothNip05Registrar: Sendable {
    public static let contentType = "application/nostr+json+rpc"

    public enum Outcome: Equatable, Sendable {
        case unchanged
        case registered(nip05: String)
        case cleared
    }

    public let endpoint: URL
    public let wellKnownURL: URL
    public let transport: any Nip86HTTPTransport

    public init(
        endpoint: URL = TollboothNip05.managementURL,
        wellKnownURL: URL = TollboothNip05.wellKnownURL,
        transport: any Nip86HTTPTransport = URLSessionNip86Transport()
    ) {
        self.endpoint = endpoint
        self.wellKnownURL = wellKnownURL
        self.transport = transport
    }

    /// Apply `change` to `pubkeyHex`, trying `signers` in order until the
    /// relay accepts one as a manager. When `nostr.json` already reads as
    /// `change` asks, nothing is signed.
    public func apply(
        _ change: TollboothNip05.Change,
        pubkeyHex: String,
        signers: [Nip86Signer]
    ) async throws -> Outcome {
        let target = pubkeyHex.lowercased()
        switch change {
        case .none:
            return .unchanged
        case .register(let local):
            if await served(local) == .pubkey(target) {
                return .registered(nip05: "\(local)@\(TollboothNip05.domain)")
            }
        case .clear(let local):
            if case .pubkey(let holder) = await served(local), holder != target { return .cleared }
        }
        guard !signers.isEmpty else { throw Nip86Error.noSigner }
        for signer in signers {
            do {
                if case .register(let local) = change {
                    return try await register(local: local, pubkeyHex: target, signer: signer)
                }
                return try await clear(pubkeyHex: target, signer: signer)
            } catch is Forbidden {
                continue
            }
        }
        throw Nip86Error.noTrustedSigner(tried: signers.count)
    }

    /// What `nostr.json` serves for a name.
    enum Served: Equatable {
        /// Not read; the signed call decides.
        case unreadable
        /// The pubkey the name maps to, nil when it maps none.
        case pubkey(String?)
    }

    func served(_ local: String) async -> Served {
        guard var components = URLComponents(url: wellKnownURL, resolvingAgainstBaseURL: false) else { return .unreadable }
        components.queryItems = [URLQueryItem(name: "name", value: local)]
        guard let url = components.url else { return .unreadable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let reply = try? await transport.data(for: request), reply.1.statusCode == 200,
              let document = (try? JSONSerialization.jsonObject(with: reply.0)) as? [String: Any],
              let names = document["names"] as? [String: String]
        else { return .unreadable }
        return .pubkey(names[local]?.lowercased())
    }

    private func register(local: String, pubkeyHex: String, signer: Nip86Signer) async throws -> Outcome {
        let address = "\(local)@\(TollboothNip05.domain)"
        var reply = try await call("setnip05", [pubkeyHex, local], signer: signer)
        if reply.status == 404 {
            // Not on the allowlist yet: vouch, then name it.
            try check(try await call("allowpubkey", [pubkeyHex], signer: signer), nameTaken: address)
            reply = try await call("setnip05", [pubkeyHex, local], signer: signer)
        }
        let result = try check(reply, nameTaken: address)
        let held = (result as? [String: Any])?["nip05"] as? String
        return .registered(nip05: held ?? address)
    }

    private func clear(pubkeyHex: String, signer: Nip86Signer) async throws -> Outcome {
        let reply = try await call("setnip05", [pubkeyHex, ""], signer: signer)
        // Off the allowlist means it holds no name: already clear.
        if reply.status == 404 { return .cleared }
        _ = try check(reply, nameTaken: "")
        return .cleared
    }

    // MARK: Wire

    private struct Forbidden: Error {}

    struct Reply {
        let status: Int
        let body: [String: Any]
    }

    private struct RPCRequest: Encodable {
        let method: String
        let params: [String]
    }

    func makeRequest(_ method: String, _ params: [String]) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(Self.contentType, forHTTPHeaderField: "Accept")
        request.setValue(Self.contentType, forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        request.httpBody = try encoder.encode(RPCRequest(method: method, params: params))
        return request
    }

    private func call(_ method: String, _ params: [String], signer: Nip86Signer) async throws -> Reply {
        var request = try makeRequest(method, params)
        request.setValue(try await signer.authorizationHeader(for: request), forHTTPHeaderField: "Authorization")
        let reply: (Data, HTTPURLResponse)
        do {
            reply = try await transport.data(for: request)
        } catch let error as Nip86Error {
            throw error
        } catch {
            throw Nip86Error.transport(error.localizedDescription)
        }
        let (data, response) = reply
        let object = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
        guard let body = object as? [String: Any] else {
            if response.statusCode == 200 {
                throw Nip86Error.decoding("expected a JSON-RPC object")
            }
            throw Nip86Error.http(status: response.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode))
        }
        return Reply(status: response.statusCode, body: body)
    }

    /// The reply's `result`, or the error it stands for.
    @discardableResult
    private func check(_ reply: Reply, nameTaken address: String) throws -> Any {
        let message = reply.body["error"] as? String
        switch reply.status {
        case 200:
            if let message { throw Nip86Error.rejected(message) }
            guard let result = reply.body["result"] else {
                throw Nip86Error.decoding("the reply carried no result")
            }
            return result
        case 401:
            throw Nip86Error.unauthorized(message ?? "unauthorized")
        case 403:
            throw Forbidden()
        case 409:
            throw Nip86Error.nameTaken(address)
        default:
            throw Nip86Error.http(status: reply.status, message: message ?? HTTPURLResponse.localizedString(forStatusCode: reply.status))
        }
    }
}

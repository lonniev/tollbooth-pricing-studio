import DPYCAuthKit
import Foundation

/// NIP-47 client that asks a wallet for `get_info` and `pay_invoice`.
public struct NWCClient: Sendable {
    public static let infoKind = 13194
    public static let requestKind = 23194
    public static let responseKind = 23195

    public var setupTimeout: TimeInterval
    public var requestTimeout: TimeInterval
    private let makeTransport: @Sendable () -> any NWCRelayTransport

    public init(
        setupTimeout: TimeInterval = 8,
        requestTimeout: TimeInterval = 15,
        makeTransport: @escaping @Sendable () -> any NWCRelayTransport
    ) {
        self.setupTimeout = setupTimeout
        self.requestTimeout = requestTimeout
        self.makeTransport = makeTransport
    }

    /// Parse is the caller's job; this talks to the wallet.
    public func getInfo(_ connection: NWCConnectionURI) async throws -> NWCWalletInfo {
        var sawRelay = false
        var lastFailure: NWCFailure = .relayUnreachable

        for relay in connection.relays {
            guard let url = URL(string: relay) else { continue }
            let transport = makeTransport()
            do {
                try await transport.connect(to: url, timeout: setupTimeout)
                sawRelay = true
            } catch {
                lastFailure = .relayUnreachable
                await transport.disconnect()
                continue
            }

            do {
                let info = try await askGetInfo(on: transport, connection: connection)
                await transport.disconnect()
                return info
            } catch let failure as NWCFailure {
                await transport.disconnect()
                switch failure {
                case .walletRefused, .timeout, .preimageMismatch, .missingInvoice:
                    throw failure
                case .relayUnreachable, .invalidConnectionString, .emptyName:
                    lastFailure = failure
                    continue
                }
            } catch {
                await transport.disconnect()
                lastFailure = .timeout
                throw NWCFailure.timeout
            }
        }

        if !sawRelay { throw NWCFailure.relayUnreachable }
        throw lastFailure == .relayUnreachable ? NWCFailure.timeout : lastFailure
    }

    /// Pay a BOLT11 invoice. The returned preimage must hash to `paymentHash`
    /// when that hash is non-empty.
    public func payInvoice(
        bolt11: String,
        paymentHash: String,
        connection: NWCConnectionURI
    ) async throws -> NWCPayInvoiceResult {
        let invoice = bolt11.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !invoice.isEmpty else { throw NWCFailure.missingInvoice }

        var sawRelay = false
        var lastFailure: NWCFailure = .relayUnreachable

        for relay in connection.relays {
            guard let url = URL(string: relay) else { continue }
            let transport = makeTransport()
            do {
                try await transport.connect(to: url, timeout: setupTimeout)
                sawRelay = true
            } catch {
                lastFailure = .relayUnreachable
                await transport.disconnect()
                continue
            }

            do {
                let paid = try await askPayInvoice(
                    invoice: invoice,
                    paymentHash: paymentHash,
                    on: transport,
                    connection: connection
                )
                await transport.disconnect()
                return paid
            } catch let failure as NWCFailure {
                await transport.disconnect()
                switch failure {
                case .walletRefused, .timeout, .preimageMismatch, .missingInvoice:
                    throw failure
                case .relayUnreachable, .invalidConnectionString, .emptyName:
                    lastFailure = failure
                    continue
                }
            } catch {
                await transport.disconnect()
                throw NWCFailure.timeout
            }
        }

        if !sawRelay { throw NWCFailure.relayUnreachable }
        throw lastFailure == .relayUnreachable ? NWCFailure.timeout : lastFailure
    }

    private func askGetInfo(on transport: any NWCRelayTransport, connection: NWCConnectionURI) async throws -> NWCWalletInfo {
        let infoEvent = try await readInfoEvent(on: transport, walletPubkey: connection.walletPubkey)
        let advertised = infoEvent.content.split(whereSeparator: \.isWhitespace).map(String.init)
        if !advertised.isEmpty && !advertised.contains("get_info") {
            throw NWCFailure.walletRefused
        }
        let scheme = try encryptionScheme(from: infoEvent)

        let clientPubkey = try NostrKeyService.publicKeyHexFromPrivateKeyHex(connection.secret)
        let now = Int(Date().timeIntervalSince1970)
        let payload = #"{"method":"get_info","params":{}}"#
        let sealed = try seal(payload, scheme: scheme, connection: connection)
        let request = try NostrEvent.signed(
            kindNumber: Self.requestKind,
            content: sealed,
            tags: [
                ["p", connection.walletPubkey],
                ["encryption", scheme],
                ["expiration", String(now + Int(requestTimeout))],
            ],
            privateKeyHex: connection.secret,
            publicKeyHex: clientPubkey
        )

        let subId = "nwc-\(UUID().uuidString.prefix(12).lowercased())"
        let filter: [String: Any] = [
            "kinds": [Self.responseKind],
            "authors": [connection.walletPubkey],
            "#e": [request.id],
        ]
        try await transport.send(try encode(["REQ", subId, filter]))
        try await waitForEOSE(on: transport, subId: subId)

        try await transport.send(try request.toRelayMessage())

        let deadline = Date().addingTimeInterval(requestTimeout)
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            guard let text = try await receive(on: transport, timeout: remaining) else {
                throw NWCFailure.timeout
            }
            guard let message = parseRelayMessage(text) else { continue }
            if message.type == "OK", message.eventId == request.id, message.ok == false {
                throw NWCFailure.relayUnreachable
            }
            guard message.type == "EVENT", message.subId == subId, let event = message.event else { continue }
            guard event.kind == Self.responseKind,
                  event.pubkey == connection.walletPubkey,
                  verifyEventSignature(event),
                  event.tags.contains(where: { $0.count > 1 && $0[0] == "e" && $0[1] == request.id })
            else { continue }

            return try decodeGetInfo(event.content, scheme: scheme, connection: connection)
        }
        throw NWCFailure.timeout
    }

    private func askPayInvoice(
        invoice: String,
        paymentHash: String,
        on transport: any NWCRelayTransport,
        connection: NWCConnectionURI
    ) async throws -> NWCPayInvoiceResult {
        let infoEvent = try await readInfoEvent(on: transport, walletPubkey: connection.walletPubkey)
        let advertised = infoEvent.content.split(whereSeparator: \.isWhitespace).map(String.init)
        if !advertised.isEmpty && !advertised.contains("pay_invoice") {
            throw NWCFailure.walletRefused
        }
        let scheme = try encryptionScheme(from: infoEvent)

        let clientPubkey = try NostrKeyService.publicKeyHexFromPrivateKeyHex(connection.secret)
        let now = Int(Date().timeIntervalSince1970)
        let payloadObject: [String: Any] = [
            "method": "pay_invoice",
            "params": ["invoice": invoice],
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payloadObject)
        guard let payload = String(data: payloadData, encoding: .utf8) else {
            throw NWCFailure.walletRefused
        }
        let sealed = try seal(payload, scheme: scheme, connection: connection)
        let request = try NostrEvent.signed(
            kindNumber: Self.requestKind,
            content: sealed,
            tags: [
                ["p", connection.walletPubkey],
                ["encryption", scheme],
                ["expiration", String(now + Int(max(requestTimeout, 30)))],
            ],
            privateKeyHex: connection.secret,
            publicKeyHex: clientPubkey
        )

        let subId = "nwc-\(UUID().uuidString.prefix(12).lowercased())"
        let filter: [String: Any] = [
            "kinds": [Self.responseKind],
            "authors": [connection.walletPubkey],
            "#e": [request.id],
        ]
        try await transport.send(try encode(["REQ", subId, filter]))
        try await waitForEOSE(on: transport, subId: subId)
        try await transport.send(try request.toRelayMessage())

        let deadline = Date().addingTimeInterval(max(requestTimeout, 30))
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            guard let text = try await receive(on: transport, timeout: remaining) else {
                throw NWCFailure.timeout
            }
            guard let message = parseRelayMessage(text) else { continue }
            if message.type == "OK", message.eventId == request.id, message.ok == false {
                throw NWCFailure.relayUnreachable
            }
            guard message.type == "EVENT", message.subId == subId, let event = message.event else { continue }
            guard event.kind == Self.responseKind,
                  event.pubkey == connection.walletPubkey,
                  verifyEventSignature(event),
                  event.tags.contains(where: { $0.count > 1 && $0[0] == "e" && $0[1] == request.id })
            else { continue }

            return try decodePayInvoice(
                event.content,
                scheme: scheme,
                connection: connection,
                paymentHash: paymentHash
            )
        }
        throw NWCFailure.timeout
    }

    private func decodePayInvoice(
        _ content: String,
        scheme: String,
        connection: NWCConnectionURI,
        paymentHash: String
    ) throws -> NWCPayInvoiceResult {
        let plaintext: String
        do {
            plaintext = try open(content, scheme: scheme, connection: connection)
        } catch {
            throw NWCFailure.walletRefused
        }
        guard let data = plaintext.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NWCFailure.walletRefused
        }
        if object["error"] != nil {
            throw NWCFailure.walletRefused
        }
        guard object["result_type"] as? String == "pay_invoice",
              let result = object["result"] as? [String: Any],
              let preimage = result["preimage"] as? String,
              !preimage.isEmpty else {
            throw NWCFailure.walletRefused
        }
        let hash = paymentHash.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hash.isEmpty, !PaymentApproval.preimageMatches(preimage: preimage, paymentHash: hash) {
            throw NWCFailure.preimageMismatch
        }
        return NWCPayInvoiceResult(preimage: preimage.lowercased())
    }

    private func readInfoEvent(on transport: any NWCRelayTransport, walletPubkey: String) async throws -> NostrEvent {
        let subId = "nwc-info-\(UUID().uuidString.prefix(12).lowercased())"
        let filter: [String: Any] = [
            "kinds": [Self.infoKind],
            "authors": [walletPubkey],
            "limit": 1,
        ]
        try await transport.send(try encode(["REQ", subId, filter]))

        var newest: NostrEvent?
        let deadline = Date().addingTimeInterval(setupTimeout)
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            guard let text = try await receive(on: transport, timeout: remaining) else {
                throw NWCFailure.relayUnreachable
            }
            guard let message = parseRelayMessage(text) else { continue }
            if message.type == "CLOSED", message.subId == subId {
                throw NWCFailure.relayUnreachable
            }
            if message.type == "EOSE", message.subId == subId {
                break
            }
            guard message.type == "EVENT", message.subId == subId, let event = message.event else { continue }
            guard event.kind == Self.infoKind,
                  event.pubkey == walletPubkey,
                  verifyEventSignature(event) else { continue }
            if newest == nil || event.created_at > newest!.created_at {
                newest = event
            }
        }
        try? await transport.send(try encode(["CLOSE", subId]))
        guard let newest else { throw NWCFailure.timeout }
        return newest
    }

    private func encryptionScheme(from info: NostrEvent) throws -> String {
        let tags = info.tags.compactMap { tag -> String? in
            guard tag.count > 1, tag[0] == "encryption" else { return nil }
            return tag[1]
        }
        if tags.isEmpty { return "nip04" }
        let offered = Set(tags.flatMap { $0.split(separator: " ").map(String.init) })
        if offered.contains("nip44_v2") { return "nip44_v2" }
        if offered.contains("nip04") { return "nip04" }
        throw NWCFailure.walletRefused
    }

    private func seal(_ plaintext: String, scheme: String, connection: NWCConnectionURI) throws -> String {
        if scheme == "nip44_v2" {
            return try NIP44Service.encrypt(
                plaintext,
                privateKeyHex: connection.secret,
                publicKeyHex: connection.walletPubkey
            )
        }
        return try NIP04Service.encrypt(
            plaintext,
            privateKeyHex: connection.secret,
            publicKeyHex: connection.walletPubkey
        )
    }

    private func open(_ ciphertext: String, scheme: String, connection: NWCConnectionURI) throws -> String {
        if scheme == "nip44_v2" {
            return try NIP44Service.decrypt(
                ciphertext,
                privateKeyHex: connection.secret,
                publicKeyHex: connection.walletPubkey
            )
        }
        return try NIP04Service.decrypt(
            ciphertext,
            privateKeyHex: connection.secret,
            publicKeyHex: connection.walletPubkey
        )
    }

    private func decodeGetInfo(_ content: String, scheme: String, connection: NWCConnectionURI) throws -> NWCWalletInfo {
        let plaintext: String
        do {
            plaintext = try open(content, scheme: scheme, connection: connection)
        } catch {
            throw NWCFailure.walletRefused
        }
        guard let data = plaintext.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NWCFailure.walletRefused
        }
        if object["error"] != nil {
            throw NWCFailure.walletRefused
        }
        guard object["result_type"] as? String == "get_info",
              let result = object["result"] as? [String: Any] else {
            throw NWCFailure.walletRefused
        }
        let alias = (result["alias"] as? String).map { String($0.prefix(80)) }
        let network = (result["network"] as? String).map { String($0.prefix(20)) }
        let methods = (result["methods"] as? [Any])?.compactMap { $0 as? String } ?? []
        return NWCWalletInfo(alias: alias, network: network, methods: methods)
    }

    private func waitForEOSE(on transport: any NWCRelayTransport, subId: String) async throws {
        let deadline = Date().addingTimeInterval(setupTimeout)
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            guard let text = try await receive(on: transport, timeout: remaining) else {
                throw NWCFailure.relayUnreachable
            }
            guard let message = parseRelayMessage(text) else { continue }
            if message.type == "CLOSED", message.subId == subId {
                throw NWCFailure.relayUnreachable
            }
            if message.type == "EOSE", message.subId == subId {
                return
            }
        }
        throw NWCFailure.timeout
    }

    private func receive(on transport: any NWCRelayTransport, timeout: TimeInterval) async throws -> String? {
        do {
            return try await transport.receive(timeout: timeout)
        } catch NWCTransportError.timeout {
            throw NWCFailure.timeout
        } catch {
            throw NWCFailure.relayUnreachable
        }
    }

    private func encode(_ value: [Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NWCFailure.relayUnreachable
        }
        return text
    }
}

// MARK: - Relay message parsing

private struct RelayMessage {
    var type: String
    var subId: String?
    var eventId: String?
    var ok: Bool?
    var event: NostrEvent?
}

private func parseRelayMessage(_ text: String) -> RelayMessage? {
    guard let data = text.data(using: .utf8),
          let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
          let type = array.first as? String else { return nil }

    var message = RelayMessage(type: type)
    if array.count > 1 {
        if type == "OK" {
            message.eventId = array[1] as? String
            if array.count > 2 { message.ok = array[2] as? Bool }
        } else {
            message.subId = array[1] as? String
        }
    }
    if type == "EVENT", array.count >= 3, let object = array[2] as? [String: Any] {
        message.event = decodeEvent(object)
    }
    return message
}

private func decodeEvent(_ object: [String: Any]) -> NostrEvent? {
    guard let id = object["id"] as? String,
          let pubkey = object["pubkey"] as? String,
          let created = object["created_at"] as? Int ?? (object["created_at"] as? NSNumber)?.intValue,
          let kind = object["kind"] as? Int ?? (object["kind"] as? NSNumber)?.intValue,
          let content = object["content"] as? String,
          let sig = object["sig"] as? String else { return nil }
    let tags = (object["tags"] as? [[Any]])?.map { $0.compactMap { $0 as? String } } ?? []
    return NostrEvent(id: id, pubkey: pubkey, created_at: created, kind: kind, tags: tags, content: content, sig: sig)
}

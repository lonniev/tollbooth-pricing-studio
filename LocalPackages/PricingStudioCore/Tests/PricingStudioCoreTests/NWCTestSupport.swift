import DPYCAuthKit
import Foundation
@testable import PricingStudioCore

enum NWCFixtures {
    static let walletSecret = String(repeating: "11", count: 32)
    static let clientSecret = String(repeating: "22", count: 32)
    static let relay = "wss://relay.example.com"

    static func walletPubkey() throws -> String {
        try NostrKeyService.publicKeyHexFromPrivateKeyHex(walletSecret)
    }

    static func clientPubkey() throws -> String {
        try NostrKeyService.publicKeyHexFromPrivateKeyHex(clientSecret)
    }

    static func uri(
        walletPubkey: String? = nil,
        secret: String = clientSecret,
        relays: [String] = [relay],
        scheme: String = "nostr+walletconnect"
    ) throws -> String {
        let pubkey = try walletPubkey ?? Self.walletPubkey()
        let relayQuery = relays.map {
            "relay=\($0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0)"
        }.joined(separator: "&")
        return "\(scheme)://\(pubkey)?\(relayQuery)&secret=\(secret)"
    }
}

/// In-process relay that speaks enough NIP-01 for NWC get_info tests.
actor MockNWCRelay: NWCRelayTransport {
    enum Mode {
        case answering(encryption: String, alias: String?, methods: [String], refuse: Bool)
        case paying(encryption: String, preimage: String, refuse: Bool)
        case unreachable
        case silent
        case closedSubscription
    }

    var mode: Mode
    private var inbox: [String] = []
    private var connected = false
    private var responseSubId: String?

    init(mode: Mode) {
        self.mode = mode
    }

    func connect(to relay: URL, timeout: TimeInterval) async throws {
        if case .unreachable = mode { throw NWCTransportError.connectFailed }
        inbox.removeAll()
        responseSubId = nil
        connected = true
    }

    func send(_ text: String) async throws {
        guard connected else { throw NWCTransportError.disconnected }
        guard let data = text.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [Any],
              let type = array.first as? String else { return }

        if type == "REQ", array.count >= 3, let subId = array[1] as? String,
           let filter = array[2] as? [String: Any] {
            try handleReq(subId: subId, filter: filter)
        } else if type == "EVENT", array.count >= 2, let object = array[1] as? [String: Any] {
            try handleRequestEvent(object)
        }
    }

    func receive(timeout: TimeInterval) async throws -> String? {
        if case .silent = mode {
            try await Task.sleep(nanoseconds: UInt64(min(timeout, 0.05) * 1_000_000_000))
            throw NWCTransportError.timeout
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !inbox.isEmpty {
                return inbox.removeFirst()
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw NWCTransportError.timeout
    }

    func disconnect() async {
        connected = false
    }

    private func handleReq(subId: String, filter: [String: Any]) throws {
        let kinds = intKinds(filter["kinds"])
        if kinds.contains(NWCClient.infoKind) {
            switch mode {
            case .answering(let encryption, _, let methods, _):
                let event = try signedWalletEvent(
                    kind: NWCClient.infoKind,
                    content: methods.joined(separator: " "),
                    tags: encryption.isEmpty ? [] : [["encryption", encryption]]
                )
                enqueue(["EVENT", subId, eventDict(event)])
                enqueue(["EOSE", subId])
            case .paying(let encryption, _, _):
                let event = try signedWalletEvent(
                    kind: NWCClient.infoKind,
                    content: "get_info pay_invoice",
                    tags: encryption.isEmpty ? [] : [["encryption", encryption]]
                )
                enqueue(["EVENT", subId, eventDict(event)])
                enqueue(["EOSE", subId])
            case .closedSubscription:
                enqueue(["CLOSED", subId, "blocked"])
            default:
                enqueue(["EOSE", subId])
            }
        } else if kinds.contains(NWCClient.responseKind) {
            responseSubId = subId
            enqueue(["EOSE", subId])
        }
    }

    private func handleRequestEvent(_ object: [String: Any]) throws {
        guard let requestId = object["id"] as? String,
              let content = object["content"] as? String else { return }

        switch mode {
        case .paying(let encryption, let preimage, let refuse):
            try replyPayInvoice(
                requestId: requestId,
                content: content,
                encryption: encryption,
                preimage: preimage,
                refuse: refuse
            )
        case .answering(let encryption, let alias, let methods, let refuse):
            try replyGetInfo(
                requestId: requestId,
                content: content,
                encryption: encryption,
                alias: alias,
                methods: methods,
                refuse: refuse
            )
        default:
            return
        }
    }

    private func decryptRequest(_ content: String, encryption: String) throws -> String {
        let scheme = encryption.contains("nip44_v2") ? "nip44_v2" : "nip04"
        let clientPubkey = try NWCFixtures.clientPubkey()
        if scheme == "nip44_v2" {
            return try NIP44Service.decrypt(
                content,
                privateKeyHex: NWCFixtures.walletSecret,
                publicKeyHex: clientPubkey
            )
        }
        return try NIP04Service.decrypt(
            content,
            privateKeyHex: NWCFixtures.walletSecret,
            publicKeyHex: clientPubkey
        )
    }

    private func sealResponse(_ plaintext: String, encryption: String) throws -> String {
        let scheme = encryption.contains("nip44_v2") ? "nip44_v2" : "nip04"
        let clientPubkey = try NWCFixtures.clientPubkey()
        if scheme == "nip44_v2" {
            return try NIP44Service.encrypt(
                plaintext,
                privateKeyHex: NWCFixtures.walletSecret,
                publicKeyHex: clientPubkey
            )
        }
        return try NIP04Service.encrypt(
            plaintext,
            privateKeyHex: NWCFixtures.walletSecret,
            publicKeyHex: clientPubkey
        )
    }

    private func replyGetInfo(
        requestId: String,
        content: String,
        encryption: String,
        alias: String?,
        methods: [String],
        refuse: Bool
    ) throws {
        _ = try decryptRequest(content, encryption: encryption)
        var result: [String: Any] = ["methods": methods]
        if let alias { result["alias"] = alias }
        let body: [String: Any]
        if refuse {
            body = ["result_type": "get_info", "error": ["code": "UNAUTHORIZED", "message": "no"]]
        } else {
            body = ["result_type": "get_info", "result": result]
        }
        try enqueueWalletResponse(requestId: requestId, body: body, encryption: encryption)
    }

    private func replyPayInvoice(
        requestId: String,
        content: String,
        encryption: String,
        preimage: String,
        refuse: Bool
    ) throws {
        _ = try decryptRequest(content, encryption: encryption)
        let body: [String: Any]
        if refuse {
            body = ["result_type": "pay_invoice", "error": ["code": "PAYMENT_FAILED", "message": "no"]]
        } else {
            body = ["result_type": "pay_invoice", "result": ["preimage": preimage]]
        }
        try enqueueWalletResponse(requestId: requestId, body: body, encryption: encryption)
    }

    private func enqueueWalletResponse(requestId: String, body: [String: Any], encryption: String) throws {
        let plaintext = String(data: try JSONSerialization.data(withJSONObject: body), encoding: .utf8)!
        let sealed = try sealResponse(plaintext, encryption: encryption)
        let clientPubkey = try NWCFixtures.clientPubkey()
        let response = try signedWalletEvent(
            kind: NWCClient.responseKind,
            content: sealed,
            tags: [["e", requestId], ["p", clientPubkey]]
        )
        enqueue(["EVENT", responseSubId ?? "nwc", eventDict(response)])
        enqueue(["OK", requestId, true, ""])
    }

    private func enqueue(_ value: [Any]) {
        let data = try! JSONSerialization.data(withJSONObject: value)
        let text = String(data: data, encoding: .utf8)!
        inbox.append(text)
    }

    private func signedWalletEvent(kind: Int, content: String, tags: [[String]]) throws -> NostrEvent {
        try NostrEvent.signed(
            kindNumber: kind,
            content: content,
            tags: tags,
            privateKeyHex: NWCFixtures.walletSecret,
            publicKeyHex: try NWCFixtures.walletPubkey()
        )
    }

    private func eventDict(_ event: NostrEvent) -> [String: Any] {
        [
            "id": event.id,
            "pubkey": event.pubkey,
            "created_at": event.created_at,
            "kind": event.kind,
            "tags": event.tags,
            "content": event.content,
            "sig": event.sig,
        ]
    }

    private func intKinds(_ value: Any?) -> [Int] {
        if let ints = value as? [Int] { return ints }
        if let nums = value as? [NSNumber] { return nums.map(\.intValue) }
        return []
    }
}

func makeClient(_ relay: MockNWCRelay) -> NWCClient {
    NWCClient(setupTimeout: 1, requestTimeout: 1, makeTransport: { relay })
}

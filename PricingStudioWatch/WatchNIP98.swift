import CryptoKit
import DPYCAuthKit
import Foundation

/// NIP-98 (`kind` 27235) `Authorization: Nostr <base64>` for one Watchifier
/// request, signed by the Patron key. The header is not logged.
enum WatchNIP98 {

    static func authorizationHeader(
        for request: URLRequest,
        identity: WatchKeyStore.Identity
    ) throws -> String {
        let body = request.httpBody ?? Data()
        let payload = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let tags = [
            ["u", request.url?.absoluteString ?? ""],
            ["method", (request.httpMethod ?? "GET").uppercased()],
            ["payload", payload],
            ["nonce", UUID().uuidString],
        ]
        let privateKeyHex = try NostrKeyService.privateKeyHexFromNsec(identity.nsec)
        let event = try NostrEvent.signed(
            kind: .httpAuth,
            content: "",
            tags: tags,
            privateKeyHex: privateKeyHex,
            publicKeyHex: identity.publicKeyHex
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(event)
        return "Nostr " + data.base64EncodedString()
    }
}

/// NIP-59 gift wrap of an Allow Access reply, signed on the Watch.
enum WatchReplySigner {

    static func giftWrap(
        replyContent: String,
        replyTags: [[String]],
        replyToHex: String,
        identity: WatchKeyStore.Identity
    ) throws -> NostrEvent {
        let privateKeyHex = try NostrKeyService.privateKeyHexFromNsec(identity.nsec)
        let rumor = try NostrEvent.rumor(
            kind: .privateDM,
            content: replyContent,
            tags: [["p", replyToHex]] + replyTags,
            publicKeyHex: identity.publicKeyHex
        )
        return try GiftWrap.wrap(
            rumor: rumor,
            senderPrivKeyHex: privateKeyHex,
            senderPubKeyHex: identity.publicKeyHex,
            recipientPubKeyHex: replyToHex
        )
    }

    static func json(_ event: NostrEvent) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(event)
    }
}

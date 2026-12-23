import CryptoKit
import Foundation

/// Agentic Pay `payment_approval` wire contract.
///
/// Request and response travel as NIP-17 gift wraps. The Watch signs consent
/// only; iPhone and iPad execute `pay_invoice`. Secure Courier `form` parsing
/// stays in `CourierPayload`.
public enum PaymentApproval {
    public static let requestKind = "payment_approval"
    public static let responseKind = "payment_approval_response"
    public static let consentKind = "payment_approval_consent"
    public static let version = 1

    public enum Decision: String, Sendable, Codable, Equatable {
        case approved
        case denied
        case expired
        case failed
    }

    /// Inbound Agentic Pay request, from rumor JSON and/or rumor tags.
    public struct Request: Equatable, Sendable {
        public var requestId: String
        public var dryRun: Bool
        public var bolt11: String
        public var paymentHash: String
        public var amountSats: Int
        public var description: String
        public var payeePubkey: String
        public var expiresAt: Int
        public var originMcp: String
        public var agentNote: String
        public var createdAt: Int

        public init(
            requestId: String,
            dryRun: Bool,
            bolt11: String,
            paymentHash: String,
            amountSats: Int,
            description: String,
            payeePubkey: String,
            expiresAt: Int,
            originMcp: String,
            agentNote: String,
            createdAt: Int
        ) {
            self.requestId = requestId
            self.dryRun = dryRun
            self.bolt11 = bolt11
            self.paymentHash = paymentHash
            self.amountSats = amountSats
            self.description = description
            self.payeePubkey = payeePubkey
            self.expiresAt = expiresAt
            self.originMcp = originMcp
            self.agentNote = agentNote
            self.createdAt = createdAt
        }

        public func isExpired(now: Date = Date()) -> Bool {
            expiresAt > 0 && expiresAt <= Int(now.timeIntervalSince1970)
        }
    }

    /// Patron-signed Watch consent. Travels as a gift-wrapped self-DM.
    public struct Consent: Equatable, Sendable {
        public var requestId: String
        public var bolt11: String
        public var paymentHash: String
        public var amountSats: Int
        public var expiresAt: Int
        public var originMcp: String
        public var operatorPubkeyHex: String

        public init(
            requestId: String,
            bolt11: String,
            paymentHash: String,
            amountSats: Int,
            expiresAt: Int,
            originMcp: String,
            operatorPubkeyHex: String
        ) {
            self.requestId = requestId
            self.bolt11 = bolt11
            self.paymentHash = paymentHash
            self.amountSats = amountSats
            self.expiresAt = expiresAt
            self.originMcp = originMcp
            self.operatorPubkeyHex = operatorPubkeyHex
        }

        public func isExpired(now: Date = Date()) -> Bool {
            expiresAt > 0 && expiresAt <= Int(now.timeIntervalSince1970)
        }
    }

    /// What the Watch decided after unwrapping a pending gift wrap.
    public enum WatchClassification: Equatable, Sendable {
        case payment(Request)
        case grantProxy
        case invalid
    }

    // MARK: - Parse

    /// Read a payment request from rumor content and tags.
    ///
    /// Content may be pure JSON or a greeting followed by a JSON object.
    /// Tags `kind` / `request_id` fill gaps; they do not replace a JSON body
    /// whose `kind` is something else.
    public static func parseRequest(content: String, tags: [[String]] = []) -> Request? {
        let tagKind = tagValue("kind", in: tags)
        let tagRequestId = tagValue("request_id", in: tags)
        guard let object = extractJSONObject(from: content) else {
            return nil
        }
        let kind = string(object["kind"]) ?? tagKind
        guard kind == requestKind else { return nil }
        guard int(object["version"]) == version else { return nil }

        let requestId = (string(object["request_id"]) ?? tagRequestId ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestId.isEmpty else { return nil }
        if let tagRequestId, !tagRequestId.isEmpty, tagRequestId != requestId {
            return nil
        }

        let dryRun = bool(object["dry_run"]) ?? false
        let bolt11 = string(object["bolt11"]) ?? ""
        let paymentHash = (string(object["payment_hash"]) ?? "").lowercased()
        let amountSats = int(object["amount_sats"]) ?? 0
        let expiresAt = int(object["expires_at"]) ?? 0
        guard expiresAt > 0 else { return nil }

        if dryRun {
            guard amountSats == 0 else { return nil }
        } else {
            guard !bolt11.isEmpty, isHex64(paymentHash), amountSats > 0 else { return nil }
        }

        return Request(
            requestId: requestId,
            dryRun: dryRun,
            bolt11: bolt11,
            paymentHash: paymentHash,
            amountSats: amountSats,
            description: string(object["description"]) ?? "",
            payeePubkey: string(object["payee_pubkey"]) ?? "",
            expiresAt: expiresAt,
            originMcp: string(object["origin_mcp"]) ?? "",
            agentNote: string(object["agent_note"]) ?? "",
            createdAt: int(object["created_at"]) ?? 0
        )
    }

    /// Classify an unwrapped Watch rumor. Payment is checked first so a
    /// payment wrap never falls through as a failed Grant Proxy decrypt.
    public static func classifyWatch(
        content: String,
        tags: [[String]],
        requestId: String
    ) -> WatchClassification {
        if parseRequest(content: content, tags: tags) != nil
            || tagValue("kind", in: tags) == requestKind {
            if let request = parseRequest(content: content, tags: tags) {
                return .payment(request)
            }
            return .invalid
        }
        if ProofApprovalService.classify(tags: tags, requestId: requestId) != nil {
            return .grantProxy
        }
        return .invalid
    }

    /// Consent JSON from a self-DM. Does not check the seal; callers must.
    public static func parseConsent(content: String, tags: [[String]] = []) -> Consent? {
        guard let object = extractJSONObject(from: content) else { return nil }
        let kind = string(object["kind"]) ?? tagValue("kind", in: tags)
        guard kind == consentKind else { return nil }
        guard int(object["version"]) == version else { return nil }
        let requestId = (string(object["request_id"]) ?? tagValue("request_id", in: tags) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bolt11 = string(object["bolt11"]) ?? ""
        let paymentHash = (string(object["payment_hash"]) ?? "").lowercased()
        let operatorPubkey = (string(object["operator_pubkey_hex"]) ?? "").lowercased()
        let expiresAt = int(object["expires_at"]) ?? 0
        guard !requestId.isEmpty,
              !bolt11.isEmpty,
              isHex64(paymentHash),
              isHex64(operatorPubkey),
              expiresAt > 0 else { return nil }
        return Consent(
            requestId: requestId,
            bolt11: bolt11,
            paymentHash: paymentHash,
            amountSats: int(object["amount_sats"]) ?? 0,
            expiresAt: expiresAt,
            originMcp: string(object["origin_mcp"]) ?? "",
            operatorPubkeyHex: operatorPubkey
        )
    }

    /// Seal pubkey MUST equal the patron's own pubkey. A consent signed by
    /// any other key is rejected.
    public static func verifiedConsent(
        content: String,
        tags: [[String]] = [],
        sealPubkeyHex: String,
        patronPubkeyHex: String
    ) -> Consent? {
        let seal = sealPubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let patron = patronPubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !seal.isEmpty, seal == patron else { return nil }
        return parseConsent(content: content, tags: tags)
    }

    // MARK: - Encode

    public static func encodeResponse(
        requestId: String,
        decision: Decision,
        preimage: String = "",
        paymentHash: String = "",
        paidAt: Int = 0,
        error: String? = nil
    ) -> String {
        var object: [String: Any] = [
            "kind": responseKind,
            "version": version,
            "request_id": requestId,
            "decision": decision.rawValue,
            "preimage": preimage,
            "payment_hash": paymentHash,
            "paid_at": paidAt,
        ]
        if let error {
            object["error"] = error
        } else {
            object["error"] = NSNull()
        }
        return encode(object)
    }

    public static func encodeConsent(_ consent: Consent) -> String {
        encode([
            "kind": consentKind,
            "version": version,
            "request_id": consent.requestId,
            "bolt11": consent.bolt11,
            "payment_hash": consent.paymentHash,
            "amount_sats": consent.amountSats,
            "expires_at": consent.expiresAt,
            "origin_mcp": consent.originMcp,
            "operator_pubkey_hex": consent.operatorPubkeyHex,
        ])
    }

    public static func consent(from request: Request, operatorPubkeyHex: String) -> Consent {
        Consent(
            requestId: request.requestId,
            bolt11: request.bolt11,
            paymentHash: request.paymentHash,
            amountSats: request.amountSats,
            expiresAt: request.expiresAt,
            originMcp: request.originMcp,
            operatorPubkeyHex: operatorPubkeyHex.lowercased()
        )
    }

    public static func replyTags(requestId: String, rumorId: String = "") -> [[String]] {
        var tags: [[String]] = [
            ["kind", responseKind],
            ["request_id", requestId],
        ]
        if !rumorId.isEmpty {
            tags.append(["e", rumorId])
        }
        return tags
    }

    public static func consentTags(requestId: String) -> [[String]] {
        [
            ["kind", consentKind],
            ["request_id", requestId],
        ]
    }

    // MARK: - Preimage

    /// `sha256(preimage) == payment_hash`. Both values are 64 hex characters.
    public static func preimageMatches(preimage: String, paymentHash: String) -> Bool {
        let preimageHex = preimage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hashHex = paymentHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isHex64(preimageHex), isHex64(hashHex),
              let preimageBytes = hexData(preimageHex),
              let expected = hexData(hashHex) else { return false }
        let digest = SHA256.hash(data: preimageBytes)
        return Data(digest) == expected
    }

    // MARK: - Courier traffic / chat

    /// Payment requests, responses, and Watch consent must stay out of logs
    /// and generic chat banners: they carry BOLT11 invoices and preimages.
    public static func isCourierTraffic(content: String, tags: [[String]]) -> Bool {
        if tagValue("kind", in: tags) == requestKind { return true }
        if tagValue("kind", in: tags) == responseKind { return true }
        if tagValue("kind", in: tags) == consentKind { return true }
        guard let object = extractJSONObject(from: content),
              let kind = string(object["kind"]) else { return false }
        return kind == requestKind || kind == responseKind || kind == consentKind
    }

    public static func isConsentTraffic(content: String, tags: [[String]]) -> Bool {
        if tagValue("kind", in: tags) == consentKind { return true }
        guard let object = extractJSONObject(from: content) else { return false }
        return string(object["kind"]) == consentKind
    }

    /// Short conversation-list preview. Never includes a BOLT11 string.
    public static func chatPreview(content: String, tags: [[String]]) -> String? {
        if isConsentTraffic(content: content, tags: tags) {
            return "Payment consent"
        }
        if parseRequest(content: content, tags: tags) != nil {
            return "Payment approval"
        }
        if let object = extractJSONObject(from: content),
           string(object["kind"]) == responseKind {
            let decision = string(object["decision"]) ?? "reply"
            return "Payment \(decision)"
        }
        return nil
    }

    // MARK: - JSON helpers

    /// Greeting plus JSON: take the outermost object, matching Agentic Pay.
    public static func extractJSONObject(from content: String) -> [String: Any]? {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start < end else { return nil }
        let slice = String(text[start...end])
        guard let data = slice.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    static func tagValue(_ name: String, in tags: [[String]]) -> String? {
        tags.first { $0.first == name && $0.count > 1 }?[1]
    }

    static func isHex64(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
        }
    }

    static func hexData(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }
}

/// In-memory `request_id` ledger so a payment cannot run twice.
public struct PaymentApprovalLedger: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable, Codable {
        case inFlight
        case settled
    }

    public private(set) var records: [String: Status]

    public init(records: [String: Status] = [:]) {
        self.records = records
    }

    public func status(of requestId: String) -> Status? {
        records[requestId]
    }

    public func isBlocked(_ requestId: String) -> Bool {
        records[requestId] != nil
    }

    /// Claim `requestId` for payment. False when it is already in flight or settled.
    @discardableResult
    public mutating func begin(_ requestId: String) -> Bool {
        let id = requestId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, records[id] == nil else { return false }
        records[id] = .inFlight
        return true
    }

    public mutating func settle(_ requestId: String) {
        let id = requestId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        records[id] = .settled
    }

    /// Payment failed before sats moved. The patron may retry.
    public mutating func abandon(_ requestId: String) {
        let id = requestId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard records[id] == .inFlight else { return }
        records.removeValue(forKey: id)
    }
}

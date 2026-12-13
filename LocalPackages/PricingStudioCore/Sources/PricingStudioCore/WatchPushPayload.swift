import Foundation

/// The request a Watchifier alert names, when the push carries one.
///
/// tollbooth-watchifier `GET /pending` returns `{ "events": [ <nostr event> ] }`.
/// Each event's `id` is the kind-1059 id. Ingest lowercases that id for the
/// pending key (`event.id.toLowerCase()`) and logs the same lowercase string
/// as `eventId`. The registered recipient is the NIP-98 pubkey: 64 lowercase
/// hex, the same value as the gift-wrap `p` tag (`reg:${pubkey}:${token}`).
///
/// A parallel watchifier change puts that pair on the alert:
///
/// ```
/// { "aps": { "alert": { ... } }, "dpyc": { "eventId": "<event id>", "recipient": "<pubkey>" } }
/// ```
///
/// `recipient` may also be the npub the Watch already holds. A push with no
/// `dpyc` object (the alert main still sends) is not a target: the Watch
/// refreshes the way it always has.
public struct WatchPushTarget: Equatable, Sendable {
    /// Canonical event id. Hex ids are lowercased so they match `GET /pending`.
    public let eventId: String
    /// Trimmed recipient, hex lowercased when it is hex. Otherwise the npub.
    public let recipient: String

    public init(eventId: String, recipient: String) {
        self.eventId = eventId
        self.recipient = recipient
    }
}

public enum WatchPushPayload {

    public static let key = "dpyc"

    /// Nil when `userInfo` has no usable `dpyc` object. That includes an old
    /// server, an empty id, and camel/snake copies of `eventId` that disagree.
    public static func target(in userInfo: [AnyHashable: Any]) -> WatchPushTarget? {
        guard let object = object(in: userInfo) else { return nil }
        guard let eventId = canonicalEventId(string(aliased(object, camel: "eventId", snake: "event_id"))),
              let recipient = canonicalRecipient(string(object["recipient"])) else {
            return nil
        }
        return WatchPushTarget(eventId: eventId, recipient: recipient)
    }

    /// Trimmed, and lowercased when every character is hex. Non-hex ids,
    /// which tests use, keep their case.
    public static func canonicalEventId(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.allSatisfy(\.isHexDigit) {
            return trimmed.lowercased()
        }
        return trimmed
    }

    public static func sameEvent(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = canonicalEventId(lhs), let right = canonicalEventId(rhs) else { return false }
        return left == right
    }

    private static func canonicalRecipient(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("npub1") {
            return trimmed
        }
        if trimmed.allSatisfy({ $0.isHexDigit || $0.isWhitespace }) {
            let hex = trimmed.filter { !$0.isWhitespace }
            guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
            return hex.lowercased()
        }
        return trimmed
    }

    /// Camel wins when both are present and name the same id. Unequal copies
    /// are rejected, the same way the hub rejects conflicting aliases.
    private static func aliased(_ object: [String: Any], camel: String, snake: String) -> Any? {
        let left = string(object[camel])
        let right = string(object[snake])
        switch (left, right) {
        case let (first?, second?):
            guard canonicalEventId(first) == canonicalEventId(second) else { return nil }
            return first
        case let (first?, nil):
            return first
        case let (nil, second?):
            return second
        case (nil, nil):
            return nil
        }
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        return nil
    }

    private static func object(in userInfo: [AnyHashable: Any]) -> [String: Any]? {
        if let found = dictionary(userInfo[key]) { return found }
        if let aps = userInfo["aps"], let nested = dictionary(aps), let found = dictionary(nested[key]) {
            return found
        }
        return nil
    }

    private static func dictionary(_ value: Any?) -> [String: Any]? {
        guard let value else { return nil }
        if let dict = value as? [String: Any] { return dict }
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict {
                out[String(describing: key)] = item
            }
            return out
        }
        if let data = value as? Data {
            return jsonObject(data)
        }
        if let text = value as? String, let data = text.data(using: .utf8) {
            return jsonObject(data)
        }
        return nil
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// One saved key, as the push's recipient has to be matched to it.
public struct WatchIdentityRef: Equatable, Sendable {
    public let npub: String
    public let publicKeyHex: String

    public init(npub: String, publicKeyHex: String) {
        self.npub = npub
        self.publicKeyHex = publicKeyHex
    }
}

public enum WatchRecipientMatch {

    /// The npub whose hex pubkey or npub equals `recipient`. Nil when none do,
    /// so the roster keeps its saved order and the refresh still runs.
    public static func npub(matching recipient: String?, in identities: [WatchIdentityRef]) -> String? {
        guard let recipient else { return nil }
        let trimmed = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let byNpub = identities.first(where: { $0.npub.lowercased() == lower }) {
            return byNpub.npub
        }
        let hex = lower.filter { !$0.isWhitespace }
        return identities.first(where: { $0.publicKeyHex.lowercased() == hex })?.npub
    }
}

/// Which loaded event a push should open. Nil when the push named nothing
/// that is actually in the list: the face then uses the normal queue.
public enum WatchPushedRequestRouting {

    public static func eventToOpen(focusedEventId: String?, eventIds: [String]) -> String? {
        guard let focusedEventId, WatchPushPayload.canonicalEventId(focusedEventId) != nil else {
            return nil
        }
        return eventIds.first { WatchPushPayload.sameEvent($0, focusedEventId) }
    }
}

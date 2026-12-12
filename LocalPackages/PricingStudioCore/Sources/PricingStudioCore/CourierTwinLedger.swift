import Foundation

/// Counts each courier request once toward unread and banners.
///
/// The courier sends every request twice, as a form and as a text copy, and
/// the two arrive as separate events. A request is one message. The form is
/// the copy that should count. A text copy that counts on its own is how a
/// NIP-04 kind-4 twin leaks out as a "1 new message" banner.
///
/// Batch paths — the background drain, the foreground catch-up, and the poll
/// fallback — pass `.suppress`. A text copy is skipped and does not consume
/// the nonce, so the form can still post Allow Access when it arrives. The
/// live socket instead waits `textCopyHold` and then counts the text copy
/// only if the form has not.
///
/// Counted nonces are remembered across launches (bounded, with a TTL). A
/// background drain is a new process; an empty in-memory set treated the text
/// copy as unseen even when the form had already counted.
public struct CourierTwinLedger: Sendable {

    /// How long a live-socket text copy waits for its form before it may count.
    public static let textCopyHold: Duration = .seconds(5)

    /// Two copies of one message are treated as one for 48 hours, the same
    /// window `DMConversation.isCopy` uses.
    public static let ttl: TimeInterval = 48 * 60 * 60

    public static let maxEntries = ExpiringTokenLedger.defaultMaxEntries

    /// UserDefaults key for nonces whose form has already counted.
    public static let storageKey = "dm.courierTwinLedger"

    /// Whether a lone text copy may count.
    ///
    /// `.countWhenFormHasNot` is the old batch rule: a lone text copy counted,
    /// and consumed the nonce, when its form was not in the batch. `.suppress`
    /// is the batch rule. A suppressed text copy does not consume the nonce.
    /// The live socket still waits `textCopyHold` and may announce a text copy,
    /// but it does not record that nonce — recording it would keep a later
    /// launch from posting Allow Access for the form.
    public enum TextCopies: Sendable, Equatable {
        case countWhenFormHasNot
        case suppress
    }

    private var tokens: ExpiringTokenLedger

    /// In-memory ledger. Tests that only care about one batch use this.
    public init() {
        self.tokens = ExpiringTokenLedger(ttl: Self.ttl, maxEntries: Self.maxEntries)
    }

    /// Ledger that survives a new process. `now` is the clock used to drop
    /// expired rows on load.
    public init(
        defaults: UserDefaults,
        key: String = CourierTwinLedger.storageKey,
        ttl: TimeInterval = CourierTwinLedger.ttl,
        maxEntries: Int = CourierTwinLedger.maxEntries,
        now: Date = Date()
    ) {
        self.tokens = ExpiringTokenLedger(
            defaults: defaults,
            key: key,
            ttl: ttl,
            maxEntries: maxEntries,
            now: now
        )
    }

    /// Whether a message with this request nonce counts. A message that is no
    /// courier request (nil) always counts. A nonce already counted, and still
    /// inside the TTL, does not.
    public mutating func counts(nonce: String?, now: Date = Date()) -> Bool {
        guard let nonce else { return true }
        return tokens.insert(nonce, now: now)
    }

    /// Whether `nonce` is already counted. Does not record it. The live
    /// socket uses this so a text copy can see that the form won without
    /// writing the text copy's nonce down.
    public func contains(nonce: String?, now: Date = Date()) -> Bool {
        guard let nonce else { return false }
        return tokens.tokens(now: now).contains(nonce)
    }

    /// Nonces still counted at `now`, oldest first.
    public func countedNonces(now: Date = Date()) -> [String] {
        tokens.tokens(now: now)
    }

    /// The ids of messages that count. Forms are visited before text copies,
    /// so a batch holding both counts the form. With `.suppress` (the default),
    /// a text copy is skipped and its nonce is left for the form.
    public mutating func countedIds(
        _ messages: [(id: String, formNonce: String?, textNonce: String?)],
        now: Date = Date(),
        textCopies: TextCopies = .suppress
    ) -> Set<String> {
        let ordered = messages.filter { $0.formNonce != nil } + messages.filter { $0.formNonce == nil }
        var ids: Set<String> = []
        for message in ordered {
            let isTextCopy = message.formNonce == nil && message.textNonce != nil
            if textCopies == .suppress && isTextCopy { continue }
            if counts(nonce: message.formNonce ?? message.textNonce, now: now) {
                ids.insert(message.id)
            }
        }
        return ids
    }
}

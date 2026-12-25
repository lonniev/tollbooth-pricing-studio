import Foundation

/// Resume an already-open Secure Courier credential channel.
///
/// tollbooth-dpyc 0.140.0 refuses a second `request_credential_channel` for
/// the same npub and service while the first request can still be answered
/// (`courier_channel_busy`) and does not return the open channel's session
/// phrase. `receive_credentials` still needs that phrase. The phrase was
/// already delivered to the mailbox the form DM was addressed to, so the
/// party that received the DM can recover it and land on the ready card —
/// Open Messages to reply, Collect Reply only after the human has sent it.
/// Collecting immediately would drain the relay before a reply exists and
/// strand the card on Reply Not Found.
///
/// This type never talks to a relay or an operator. Callers pass messages
/// the mailbox has already decrypted.
public enum CourierChannelResume: Sendable {

    /// How long a courier request stays answerable on 0.140.0
    /// (`_DEFAULT_FRESHNESS` / `DM_EXPIRES_IN`).
    public static let freshnessWindow: TimeInterval = 3600

    public static let busyCode = "courier_channel_busy"

    /// One decrypted mailbox message, stripped of transport details.
    public struct InboundMessage: Equatable, Sendable {
        public let isFromMe: Bool
        public let content: String
        public let tags: [[String]]
        public let createdAt: Date

        public init(isFromMe: Bool, content: String, tags: [[String]], createdAt: Date) {
            self.isFromMe = isFromMe
            self.content = content
            self.tags = tags
            self.createdAt = createdAt
        }
    }

    /// The session phrase and rendezvous of an open credential channel.
    public struct OpenChannel: Equatable, Sendable, Codable {
        public let nonce: String
        public let rendezvousRelay: String
        public let service: String
        public let mailboxNpub: String
        public let endpoint: String
        public let savedAt: Date

        public init(
            nonce: String,
            rendezvousRelay: String,
            service: String,
            mailboxNpub: String,
            endpoint: String,
            savedAt: Date
        ) {
            self.nonce = nonce
            self.rendezvousRelay = rendezvousRelay
            self.service = service
            self.mailboxNpub = mailboxNpub
            self.endpoint = endpoint
            self.savedAt = savedAt
        }

        public func isFresh(now: Date = Date(), window: TimeInterval = freshnessWindow) -> Bool {
            now.timeIntervalSince(savedAt) < window && !nonce.isEmpty
        }
    }

    /// What Retry should do after Channel Failed.
    public enum RetryStep: Equatable, Sendable {
        /// A session phrase is already known: drain the relays with it.
        case collect(nonce: String, rendezvousRelay: String)
        /// No phrase yet: ask the operator to open a channel.
        case requestChannel
    }

    /// Where the courier card lands when a channel is already open, or when
    /// Retry recovers that channel's phrase.
    public enum ResumeStep: Equatable, Sendable {
        /// Phrase recovered: show the ready card. Do not drain the relay yet.
        case ready(OpenChannel)
        /// Channel is busy and the phrase could not be recovered.
        case missingPhrase
        /// No open channel: ask the operator to open one.
        case requestChannel
    }

    // MARK: - Busy detection

    /// Whether *code* / *message* is the operator refusing a second open.
    public static func isChannelBusy(code: String?, message: String) -> Bool {
        if code == busyCode { return true }
        let text = message.lowercased()
        return text.contains(busyCode) || text.contains("still open")
    }

    // MARK: - Retry

    /// Prefer collecting with a known phrase over asking for a new channel.
    public static func retryStep(heldNonce: String, heldRelay: String) -> RetryStep {
        let nonce = heldNonce.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nonce.isEmpty, nonce != placeholderNonce else { return .requestChannel }
        return .collect(nonce: nonce, rendezvousRelay: heldRelay)
    }

    /// After `request_credential_channel` is refused as busy: resume onto
    /// the ready card when the mailbox still holds the session phrase.
    public static func resumeAfterBusy(recovered: OpenChannel?) -> ResumeStep {
        guard let channel = usableChannel(recovered) else { return .missingPhrase }
        return .ready(channel)
    }

    /// Retry after Channel Failed: resume a recovered phrase onto ready
    /// rather than draining the relay. Ask for a new channel only when no
    /// phrase is available.
    public static func retryResume(recovered: OpenChannel?) -> ResumeStep {
        guard let channel = usableChannel(recovered) else { return .requestChannel }
        return .ready(channel)
    }

    /// A recovered channel whose phrase can be shown on the ready card.
    private static func usableChannel(_ recovered: OpenChannel?) -> OpenChannel? {
        guard let recovered else { return nil }
        let nonce = recovered.nonce.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nonce.isEmpty, nonce != placeholderNonce else { return nil }
        return recovered
    }

    /// The ready-screen stand-in used when a channel opened without a phrase.
    public static let placeholderNonce = "check your DMs"

    // MARK: - Recover from Messages

    /// The newest inbound credential form (or its text copy) for *service*
    /// that is still inside the freshness window.
    ///
    /// Approval forms are ignored: their phrase belongs to npub-proof, not
    /// `receive_credentials`. Outbound messages are ignored. A form whose
    /// `x-service` names a different service is ignored.
    public static func recoverOpenChannel(
        from messages: [InboundMessage],
        service: String,
        mailboxNpub: String,
        endpoint: String,
        now: Date = Date(),
        window: TimeInterval = freshnessWindow
    ) -> OpenChannel? {
        var best: (channel: OpenChannel, fromForm: Bool)?
        for message in messages where !message.isFromMe {
            guard now.timeIntervalSince(message.createdAt) < window else { continue }
            guard let candidate = channel(
                from: message, service: service, mailboxNpub: mailboxNpub, endpoint: endpoint
            ) else { continue }
            if let current = best {
                if candidate.fromForm != current.fromForm {
                    if candidate.fromForm { best = candidate }
                    continue
                }
                if candidate.channel.savedAt > current.channel.savedAt {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best?.channel
    }

    /// Pick the phrase to collect with: a live in-memory phrase, else one
    /// recovered from the mailbox DM, else a stored one that still matches
    /// this mailbox and service.
    public static func phraseForCollection(
        heldNonce: String,
        heldRelay: String,
        stored: OpenChannel?,
        recovered: OpenChannel?,
        mailboxNpub: String,
        service: String,
        endpoint: String,
        now: Date = Date()
    ) -> OpenChannel? {
        if case .collect(let nonce, let relay) = retryStep(heldNonce: heldNonce, heldRelay: heldRelay) {
            return OpenChannel(
                nonce: nonce, rendezvousRelay: relay, service: service,
                mailboxNpub: mailboxNpub, endpoint: endpoint, savedAt: now
            )
        }
        if let recovered { return recovered }
        if let stored, stored.isFresh(now: now),
           stored.mailboxNpub == mailboxNpub,
           stored.endpoint == endpoint,
           service.isEmpty || stored.service == service {
            return stored
        }
        return nil
    }

    // MARK: - Copy

    /// Headline for the Channel Failed card. Busy is not a reachability fault.
    public static func failureHeadline(code: String?, message: String) -> String {
        if isChannelBusy(code: code, message: message) {
            return "A credential channel is already open."
        }
        return "Couldn't reach the operator."
    }

    /// Ready-card title when resuming a channel that is already open.
    public static let resumeReadyTitle = "Channel Already Open"

    /// Ready-card subtitle when resuming a channel that is already open.
    public static let resumeReadyCopy =
        "A Secure Courier channel is already open. Reply to the DM in Messages, or tap Collect Reply if you already sent it."

    /// Detail when the channel is busy and Messages held no phrase.
    public static func busyWithoutPhraseDetail(serverMessage: String) -> String {
        let trimmed = serverMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = "Open Messages for the courier form, then Retry to resume the open channel."
        if trimmed.isEmpty { return hint }
        return "\(trimmed) \(hint)"
    }

    // MARK: - Persistence

    public static func storageKey(mailboxNpub: String, service: String, endpoint: String) -> String {
        "courier.openChannel.\(mailboxNpub).\(service).\(endpoint)"
    }

    public static func save(_ channel: OpenChannel, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(channel) else { return }
        defaults.set(data, forKey: storageKey(
            mailboxNpub: channel.mailboxNpub, service: channel.service, endpoint: channel.endpoint
        ))
    }

    public static func load(
        mailboxNpub: String,
        service: String,
        endpoint: String,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) -> OpenChannel? {
        let key = storageKey(mailboxNpub: mailboxNpub, service: service, endpoint: endpoint)
        guard let data = defaults.data(forKey: key),
              let channel = try? JSONDecoder().decode(OpenChannel.self, from: data),
              channel.isFresh(now: now),
              channel.mailboxNpub == mailboxNpub,
              channel.endpoint == endpoint,
              service.isEmpty || channel.service == service
        else { return nil }
        return channel
    }

    public static func clear(
        mailboxNpub: String,
        service: String,
        endpoint: String,
        defaults: UserDefaults = .standard
    ) {
        defaults.removeObject(forKey: storageKey(
            mailboxNpub: mailboxNpub, service: service, endpoint: endpoint
        ))
    }

    // MARK: - Message reading

    private static func channel(
        from message: InboundMessage,
        service: String,
        mailboxNpub: String,
        endpoint: String
    ) -> (channel: OpenChannel, fromForm: Bool)? {
        if let payload = CourierPayload.parse(tags: message.tags, requestId: "") {
            guard payload.form.kind == .credentials else { return nil }
            if !service.isEmpty, !payload.form.service.isEmpty, payload.form.service != service {
                return nil
            }
            return (
                OpenChannel(
                    nonce: payload.nonce,
                    rendezvousRelay: payload.rendezvousRelay.absoluteString,
                    service: payload.form.service.isEmpty ? service : payload.form.service,
                    mailboxNpub: mailboxNpub,
                    endpoint: endpoint,
                    savedAt: message.createdAt
                ),
                true
            )
        }
        guard let nonce = CourierPayload.textTwinNonce(content: message.content, tags: message.tags),
              let relay = CourierPayload.twinRendezvousRelay(content: message.content),
              looksLikeCredentialTwin(message.content)
        else { return nil }
        return (
            OpenChannel(
                nonce: nonce,
                rendezvousRelay: relay,
                service: service,
                mailboxNpub: mailboxNpub,
                endpoint: endpoint,
                savedAt: message.createdAt
            ),
            false
        )
    }

    /// Approval text copies carry `confirm` / `cache_duration`. A credential
    /// copy does not, so a proof twin is never used as a receive_credentials nonce.
    private static func looksLikeCredentialTwin(_ content: String) -> Bool {
        let text = content.lowercased()
        if text.contains("cache_duration") { return false }
        if CourierPayload.twinValue(content: content, field: "confirm") != nil { return false }
        return content.contains("@@@")
    }
}

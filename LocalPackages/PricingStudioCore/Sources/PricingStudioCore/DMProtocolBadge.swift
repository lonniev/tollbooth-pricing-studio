import Foundation

/// Which Nostr DM protocols actually landed for a send, and the short
/// badge the chat bubble shows for them.
public struct DMSendProtocols: Equatable, Sendable {
    public var nip17: Bool
    public var nip04: Bool

    public init(nip17: Bool, nip04: Bool) {
        self.nip17 = nip17
        self.nip04 = nip04
    }

    public var anySucceeded: Bool { nip17 || nip04 }

    /// Short badge: `nip17`, `nip04`, or `nip17 + nip04`. Nil when neither landed.
    public var badgeLabel: String? {
        switch (nip17, nip04) {
        case (true, true): return "nip17 + nip04"
        case (true, false): return "nip17"
        case (false, true): return "nip04"
        case (false, false): return nil
        }
    }

    /// Incoming copy: a NIP-17 gift wrap decrypts as NIP-44; NIP-04 stays NIP-04.
    public static func fromIncomingCipher(isNIP44: Bool) -> DMSendProtocols {
        DMSendProtocols(nip17: isNIP44, nip04: !isNIP44)
    }
}

/// Result of a dual-protocol DM publish.
public struct DMSendResult: Equatable, Sendable {
    public let protocols: DMSendProtocols
    public let publishedIds: [String]

    public init(protocols: DMSendProtocols, publishedIds: [String]) {
        self.protocols = protocols
        self.publishedIds = publishedIds
    }
}

/// Decide which protocols a publish actually delivered, and format the badge.
public enum DMProtocolDetermination: Sendable {

    /// One relay's OK / reject for a single protocol leg.
    public struct RelayAccept: Equatable, Sendable {
        public let relay: URL
        public let accepted: Bool
        /// The relay's own message, or why it could not be reached.
        public let detail: String

        public init(relay: URL, accepted: Bool, detail: String = "") {
            self.relay = relay
            self.accepted = accepted
            self.detail = detail
        }
    }

    /// Why the pinned relay did not take the message, one reason per protocol
    /// leg. Nil when the pin accepted a leg, or was never tried.
    public static func pinMissReason(
        nip17Results: [RelayAccept],
        nip04Results: [RelayAccept],
        pinnedRelay: URL
    ) -> String? {
        let legs = [("NIP-17", nip17Results), ("NIP-04", nip04Results)]
            .compactMap { name, results in
                results.first { $0.relay == pinnedRelay }.map { (name, $0) }
            }
        guard !legs.isEmpty, !legs.contains(where: { $0.1.accepted }) else { return nil }
        return legs
            .map { "\($0.0): \($0.1.detail.isEmpty ? "refused without a reason" : $0.1.detail)" }
            .joined(separator: "; ")
    }

    /// A protocol counts as delivered on the pinned relay when that relay
    /// accepted it. Unpinned sends count any accepting relay.
    public static func protocolSucceeded(
        results: [RelayAccept],
        pinnedRelay: URL?
    ) -> Bool {
        if let pinned = pinnedRelay {
            return results.contains { $0.relay == pinned && $0.accepted }
        }
        return results.contains { $0.accepted }
    }

    /// Protocols that landed. When a send is pinned and the pin accepted at
    /// least one leg, report only the legs the pin accepted — that is what
    /// the courier (or other pinned listener) can drain. Otherwise report
    /// any-relay success so a pin-miss bubble still names what left the device.
    public static func delivered(
        nip17Results: [RelayAccept],
        nip04Results: [RelayAccept],
        pinnedRelay: URL?
    ) -> DMSendProtocols {
        let anyRelay = DMSendProtocols(
            nip17: protocolSucceeded(results: nip17Results, pinnedRelay: nil),
            nip04: protocolSucceeded(results: nip04Results, pinnedRelay: nil)
        )
        guard let pinnedRelay else { return anyRelay }

        let pinned = DMSendProtocols(
            nip17: protocolSucceeded(results: nip17Results, pinnedRelay: pinnedRelay),
            nip04: protocolSucceeded(results: nip04Results, pinnedRelay: pinnedRelay)
        )
        return pinned.anySucceeded ? pinned : anyRelay
    }

    /// Badge for a stored copy. Sibling copies of the same message (the
    /// other protocol's echo, still in the conversation before display
    /// dedup) widen a single-protocol label to `nip17 + nip04`.
    public static func badgeLabel(
        displayedIsNIP17: Bool,
        siblingIsNIP17: [Bool] = []
    ) -> String {
        let nip17 = displayedIsNIP17 || siblingIsNIP17.contains(true)
        let nip04 = !displayedIsNIP17 || siblingIsNIP17.contains(false)
        return DMSendProtocols(nip17: nip17, nip04: nip04).badgeLabel
            ?? (displayedIsNIP17 ? "nip17" : "nip04")
    }
}

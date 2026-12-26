import Foundation

/// When the Messages tab (`ChatView`) must re-read conversations from the relays.
///
/// Live subscriptions hand every decrypted DM — historical backfill included —
/// to `ChatViewModel`, which injects it into the visible list. That delivery is
/// the fast path, but it is not guaranteed: an identity keyed mid-session is
/// subscribed only on the next poll reconcile, a relay added to the set after
/// launch carries no filters until it is re-subscribed, and a socket can drop a
/// replay. The Messages tab therefore needs its own reasons to re-read.
///
/// The poll heartbeat (`lastPollAt`) ticks every cycle, so it cannot be the
/// trigger by itself. Unread counts cannot be either: backfill that predates
/// the subscription start, and a first-sight baseline for a newly keyed npub,
/// are deliberately silent and never bump `unreadCounts`. Those are exactly the
/// DMs a newly added operator receives during Secure Courier onboarding.
public enum MessagesRefreshPolicy {

    /// Whether a change to the polling heartbeat should make an open Messages
    /// tab re-read its conversations.
    ///
    /// - Parameters:
    ///   - unreadCount: unread DMs recorded for the identity on screen.
    ///   - inboxChanged: whether a DM reached the inbox since the last
    ///     heartbeat the tab handled, silent backfill included.
    public static func shouldRefreshOnHeartbeat(unreadCount: Int, inboxChanged: Bool) -> Bool {
        unreadCount > 0 || inboxChanged
    }

    /// Whether a cached conversation list may answer a load without a relay read.
    ///
    /// An empty cached list is never authoritative: it is what a fetch that
    /// finished before the DM landed leaves behind, and trusting it for the
    /// cache lifetime keeps the list blank after the DM is on the relay.
    public static func cacheCanAnswerLoad(
        cachedConversationCount: Int,
        age: TimeInterval,
        cacheDuration: TimeInterval
    ) -> Bool {
        cachedConversationCount > 0 && age < cacheDuration
    }

    /// Re-selecting the identity already on screen (returning to its Messages
    /// tab, or Open Messages from the Secure Courier card) must still re-read
    /// the relays when that identity can decrypt.
    public static func shouldReloadOnReselect(hasNsec: Bool) -> Bool {
        hasNsec
    }
}

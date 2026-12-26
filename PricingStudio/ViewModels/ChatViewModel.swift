import DPYCAuthKit
import PricingStudioCore
import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

private let logger = Logger(subsystem: "com.tollbooth.dpyc.PricingStudio", category: "Chat")

/// View model for the DM chat interface.
///
/// Manages conversations, identity switching, and relay communication.
/// Uses a 2-minute in-memory cache to avoid redundant relay fetches.
@MainActor
@Observable
final class ChatViewModel {

    // MARK: - State

    enum State: Sendable {
        case idle
        case loading
        case loaded
        case error(String)
    }

    private(set) var state: State = .idle
    var conversations: [DMConversation] = []
    var selectedConversationId: String?

    /// IDs of optimistically-added messages not yet confirmed by relay.
    private(set) var pendingMessageIds: Set<String> = []

    /// Events that reached the network but NOT the pinned courier
    /// rendezvous. They are live and will echo back, so they are matched
    /// by real event id as well as by the optimistic id they started with.
    private(set) var pinMissedEventIds: Set<String> = []

    /// Protocols that actually landed for an outgoing send, keyed by the
    /// bubble's current event id. Optimistic rows have no entry until
    /// `sendDM` returns, so the pending badge stays blank.
    private(set) var deliveredProtocolsByMessageId: [String: DMSendProtocols] = [:]

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    /// Font customization persisted in UserDefaults.
    var messageFontName: String {
        didSet { UserDefaults.standard.set(messageFontName, forKey: "chat.fontName") }
    }
    var messageFontSize: CGFloat {
        didSet { UserDefaults.standard.set(messageFontSize, forKey: "chat.fontSize") }
    }

    // MARK: - Identity

    private(set) var currentIdentity: ChatIdentity?

    // MARK: - Private

    private let dmService = NostrDMService()
    private var conversationCache: [String: CachedConversations] = [:]  // keyed by npub
    private static let cacheDuration: TimeInterval = 120  // 2 minutes

    // MARK: - Init

    init() {
        self.messageFontName = UserDefaults.standard.string(forKey: "chat.fontName") ?? "SF Mono"
        let savedSize = UserDefaults.standard.double(forKey: "chat.fontSize")
        self.messageFontSize = savedSize > 0 ? savedSize : 14

        // Register for live DM delivery from subscriptions
        DMPollingService.shared.onLiveDM = { [weak self] npub, dm in
            self?.injectLiveDM(npub: npub, dm: dm)
        }
    }

    /// Inject a live DM from subscriptions directly into the active conversation.
    private func injectLiveDM(npub: String, dm: DecryptedDM) {
        let counterpartyHex = dm.isFromMe ? dm.recipientPubkeyHex : dm.senderPubkeyHex

        // Skip self-conversations (sender == recipient)
        if dm.senderPubkeyHex == dm.recipientPubkeyHex { return }
        let myPubHex = try? NostrKeyService.publicKeyHexFromNpub(npub)
        if counterpartyHex == myPubHex { return }

        let isActiveIdentity = currentIdentity?.npub == npub

        // Always update the cache for this npub — even if not currently viewing it.
        // This way switchIdentity finds cached conversations and skips the relay fetch.
        var cached = conversationCache[npub]?.conversations ?? []
        // One snapshot for both copies below: the cache must not spend an
        // optimistic send's id before the visible list has matched it.
        let pending = pendingMessageIds
        var replacedPending: Set<String> = []

        if let idx = cached.firstIndex(where: { $0.counterpartyPubkeyHex == counterpartyHex }) {
            let result = cached[idx].absorb(dm, pendingIds: pending)
            if let id = result.replacedPendingId { replacedPending.insert(id) }
            transferSendMetadata(from: result.replacedMessageId, to: dm.rawEventId)
            if result.appended, !dm.isFromMe { Haptics.messageReceived() }
        } else {
            cached.insert(
                DMConversation(counterpartyPubkeyHex: counterpartyHex, messages: [dm]),
                at: 0
            )
            if !dm.isFromMe { Haptics.messageReceived() }
        }

        conversationCache[npub] = CachedConversations(
            conversations: cached,
            fetchedAt: Date()
        )

        // If this is the active identity, update in-place instead of replacing
        // the entire array — preserves scroll position and reduces SwiftUI diff work
        if isActiveIdentity {
            if let idx = conversations.firstIndex(where: { $0.counterpartyPubkeyHex == counterpartyHex }) {
                let result = conversations[idx].absorb(dm, pendingIds: pending)
                if let id = result.replacedPendingId { replacedPending.insert(id) }
                transferSendMetadata(from: result.replacedMessageId, to: dm.rawEventId)
            } else {
                conversations.insert(
                    DMConversation(counterpartyPubkeyHex: counterpartyHex, messages: [dm]),
                    at: 0
                )
            }
            state = .loaded
        }
        pendingMessageIds.subtract(replacedPending)
    }

    /// Carry a send's delivered-protocol badge (and a pin-miss mark) from
    /// the optimistic id onto the relay echo that replaced it.
    private func transferSendMetadata(from oldId: String?, to newId: String) {
        guard let oldId, oldId != newId else { return }
        if let protocols = deliveredProtocolsByMessageId.removeValue(forKey: oldId) {
            deliveredProtocolsByMessageId[newId] = protocols
        }
        if pinMissedEventIds.contains(oldId) {
            pinMissedEventIds.insert(newId)
        }
    }

    /// Short protocol badge for a bubble. Pending outgoing rows stay blank
    /// so a send in flight never claims `nip04` before the relays answer.
    func protocolBadgeLabel(for dm: DecryptedDM, in conversation: DMConversation) -> String? {
        if let delivered = deliveredProtocolsByMessageId[dm.rawEventId] {
            return delivered.badgeLabel
        }
        // Local optimistic ids are UUIDs; relay event ids are 64-char hex.
        // Hide the protocol until sendDM records what actually landed.
        if dm.isFromMe, UUID(uuidString: dm.rawEventId) != nil {
            return nil
        }
        if pendingMessageIds.contains(dm.rawEventId), dm.isFromMe {
            return nil
        }
        let siblings = conversation.messages.compactMap { other -> Bool? in
            guard other.rawEventId != dm.rawEventId else { return nil }
            guard DMConversation.isCopy(other, of: dm) else { return nil }
            return other.encryption == .nip44
        }
        return DMProtocolDetermination.badgeLabel(
            displayedIsNIP17: dm.encryption == .nip44,
            siblingIsNIP17: siblings
        )
    }

    // MARK: - Merge Conversations

    /// Merge relay-fetched conversations with existing ones.
    /// Preserves existing messages (subscription-injected, optimistic sends)
    /// and adds any new ones from the relay fetch.
    private func mergeConversations(_ incoming: [DMConversation]) {
        var merged = conversations
        for convo in incoming {
            if let idx = merged.firstIndex(where: { $0.counterpartyPubkeyHex == convo.counterpartyPubkeyHex }) {
                // Merge messages: add any from incoming that aren't already present
                let existingIds = Set(merged[idx].messages.map(\.rawEventId))
                let newMessages = convo.messages.filter { !existingIds.contains($0.rawEventId) }
                merged[idx].messages.append(contentsOf: newMessages)
                merged[idx].messages.sort { $0.createdAt < $1.createdAt }
            } else {
                merged.append(convo)
            }
        }
        // Sort conversations by latest message
        merged.sort { ($0.latestMessage?.createdAt ?? .distantPast) > ($1.latestMessage?.createdAt ?? .distantPast) }
        conversations = merged
    }

    // MARK: - Identity Switching

    /// Switch the chat identity. Cancels pending work and resets state.
    /// Auto-loads conversations if the identity has an nsec and cache is fresh.
    func switchIdentity(to identity: ChatIdentity?) {
        guard identity?.npub != currentIdentity?.npub else {
            // Same identity again: the Messages tab came back into view, or
            // Open Messages was tapped while it was already showing. Returning
            // without a read left a list that loaded before the DM arrived
            // blank until relaunch. Re-read quietly; injected messages survive
            // because the load merges.
            if let identity, MessagesRefreshPolicy.shouldReloadOnReselect(hasNsec: identity.hasNsec) {
                Task { await refreshConversations() }
            }
            return
        }
        currentIdentity = identity
        conversations = []
        selectedConversationId = nil
        deliveredProtocolsByMessageId = [:]
        pendingMessageIds = []
        pinMissedEventIds = []

        guard let identity, identity.hasNsec else {
            state = .idle
            return
        }

        // Show cached conversations immediately (if any), then always
        // do a background relay fetch for full history.
        if let cached = conversationCache[identity.npub], !cached.conversations.isEmpty {
            conversations = cached.conversations
            state = .loaded
        }

        // Always fetch from relays — subscription cache is partial (only recent DMs).
        // Silent when we already have something to show; blocking otherwise.
        let hasCachedContent = !conversations.isEmpty
        Task { await loadConversations(silent: hasCachedContent) }
    }

    // MARK: - Load Conversations

    /// Fetch and decrypt conversations from relays.
    /// When `silent` is true, doesn't show the loading spinner (for background refreshes).
    func loadConversations(silent: Bool = false) async {
        guard let identity = currentIdentity,
              let privHex = identity.privateKeyHex else {
            state = .idle
            return
        }

        // Check cache first. An empty cached list never answers: it is what a
        // fetch that finished before the DM landed leaves behind.
        if let cached = conversationCache[identity.npub],
           MessagesRefreshPolicy.cacheCanAnswerLoad(
               cachedConversationCount: cached.conversations.count,
               age: Date().timeIntervalSince(cached.fetchedAt),
               cacheDuration: Self.cacheDuration
           ) {
            conversations = cached.conversations
            state = .loaded
            return
        }

        if !silent { state = .loading }
        let pubHex = identity.publicKeyHex
        let timeout: TimeInterval = 45  // relays can be slow — give them time

        await MainActor.run {
            TrafficLogger.shared.log(.outbound, label: "DM Fetch", detail: "Fetching conversations for \(identity.npub.prefix(12))… (timeout=\(Int(timeout))s)", npub: identity.npub)
        }

        do {
            let dmsByCounterparty = try await withOverallTimeout(seconds: timeout) {
                await self.dmService.fetchConversations(
                    privateKeyHex: privHex,
                    publicKeyHex: pubHex
                )
            }

            let convos = dmsByCounterparty
                .filter { counterparty, _ in counterparty != pubHex }  // exclude self-conversations
                .map { (counterparty, messages) in
                    DMConversation(counterpartyPubkeyHex: counterparty, messages: messages)
                }.sorted { ($0.latestMessage?.createdAt ?? .distantPast) > ($1.latestMessage?.createdAt ?? .distantPast) }

            let msgCount = convos.reduce(0) { $0 + $1.messages.count }
            await MainActor.run {
                TrafficLogger.shared.log(.inbound, label: "DM Fetch", detail: "\(convos.count) conversations, \(msgCount) messages", npub: identity.npub)
            }

            // Merge relay results with existing conversations instead of replacing.
            // This preserves subscription-injected messages and the user's scroll position.
            mergeConversations(convos)
            pendingMessageIds.removeAll()
            conversationCache[identity.npub] = CachedConversations(
                conversations: conversations,
                fetchedAt: Date()
            )
            state = .loaded
            fetchError = nil

            logger.info("Loaded \(convos.count) conversations for \(identity.npub.prefix(12))")
        } catch is ChatTimeoutError {
            let msg = "Relay fetch timed out. Subscription events will populate conversations."
            await MainActor.run {
                TrafficLogger.shared.log(.error, label: "DM Fetch", detail: msg, npub: identity.npub)
            }
            if !silent && conversations.isEmpty {
                state = .error(msg)
            } else {
                state = .loaded
                fetchError = silent ? nil : msg
            }
            logger.error("DM fetch timed out for \(identity.npub.prefix(12))")
        } catch {
            let msg = error.localizedDescription
            await MainActor.run {
                TrafficLogger.shared.log(.error, label: "DM Fetch", detail: msg, npub: identity.npub)
            }
            if !silent && conversations.isEmpty {
                state = .error(msg)
            } else {
                state = .loaded
                fetchError = silent ? nil : msg
            }
            logger.error("DM fetch failed: \(msg)")
        }
    }

    /// Bumped by `requestReload()`; the visible `ChatView` re-reads when it changes.
    private(set) var reloadRequests: Int = 0

    /// Ask the visible Messages tab to re-read its conversations from the relays.
    func requestReload() { reloadRequests += 1 }

    /// Force refresh — bypasses cache. Silent when subscriptions are active.
    func refreshConversations() async {
        if let npub = currentIdentity?.npub {
            conversationCache.removeValue(forKey: npub)
        }
        await loadConversations(silent: DMPollingService.shared.subscriptionsActive)
    }

    // MARK: - Send Message

    /// Last send error, surfaced as an alert instead of replacing the chat view.
    var sendError: String?

    /// Last fetch error, shown as a non-destructive banner when conversations are already loaded.
    var fetchError: String?

    /// Send a DM to the given counterparty via dual protocol.
    ///
    /// A courier reply passes the request's rendezvous relay as *pinnedRelay*
    /// (the courier drains only that relay) and its `e` tag as *replyTags*.
    func sendMessage(
        to counterpartyPubkeyHex: String,
        content: String,
        replyTags: [[String]] = [],
        pinnedRelay: URL? = nil
    ) async {
        guard let identity = currentIdentity,
              let privHex = identity.privateKeyHex else {
            sendError = "No private key available for this identity. Add an nsec in the entity editor."
            return
        }

        // Show optimistic message immediately — before the relay round-trip
        let optimisticId = UUID().uuidString
        // Placeholder cipher only — the bubble hides the protocol badge
        // while this id is pending, then shows what sendDM actually delivered.
        let dm = DecryptedDM(
            rawEventId: optimisticId,
            senderPubkeyHex: identity.publicKeyHex,
            recipientPubkeyHex: counterpartyPubkeyHex,
            content: content,
            createdAt: Date(),
            encryption: .nip04,
            isFromMe: true,
            tags: replyTags
        )
        pendingMessageIds.insert(optimisticId)

        if let idx = conversations.firstIndex(where: { $0.counterpartyPubkeyHex == counterpartyPubkeyHex }) {
            conversations[idx].messages.append(dm)
        } else {
            conversations.insert(
                DMConversation(counterpartyPubkeyHex: counterpartyPubkeyHex, messages: [dm]),
                at: 0
            )
        }

        // Send to relay in background — message is already visible as pending
        do {
            if let pinnedRelay {
                await RelaySettings.shared.ensureRendezvous(pinnedRelay.absoluteString)
            }
            let sendResult = try await dmService.sendDM(
                privateKeyHex: privHex,
                publicKeyHex: identity.publicKeyHex,
                recipientPubkeyHex: counterpartyPubkeyHex,
                message: content,
                pinnedRelay: pinnedRelay,
                extraTags: replyTags
            )
            rememberDeliveredProtocols(
                sendResult.protocols,
                optimisticId: optimisticId,
                content: content,
                counterpartyPubkeyHex: counterpartyPubkeyHex
            )
            // Relay accepted — clear pending state and update cache immediately
            pendingMessageIds.remove(optimisticId)
            Haptics.messageConfirmed()
            if let npub = currentIdentity?.npub {
                conversationCache[npub] = CachedConversations(
                    conversations: conversations,
                    fetchedAt: Date()
                )
            }
            // Signal poll watchers so UI refreshes without waiting for next cycle
            DMPollingService.shared.notifyUpdate()
        } catch DMError.pinnedRelayFailed(let relay, let detail, let publishedIds, let protocols) {
            // A PARTIAL success, not a failure: the event reached other relays
            // and is live on the network. Deleting the row here was wrong twice
            // over — it erases a message that demonstrably exists, and the
            // relay echo then re-adds it moments later as a clean delivery,
            // rendering green "reply sent" for a reply the courier will never
            // see. Keep it, and mark it so the UI can tell the truth.
            rememberDeliveredProtocols(
                protocols,
                optimisticId: optimisticId,
                content: content,
                counterpartyPubkeyHex: counterpartyPubkeyHex
            )
            pendingMessageIds.remove(optimisticId)
            pinMissedEventIds.insert(optimisticId)
            for id in publishedIds { pinMissedEventIds.insert(id) }
            sendError = DMError.pinnedRelayFailed(relay, detail, publishedIds, protocols).localizedDescription
            logger.error("Reply missed the pinned rendezvous \(relay): \(detail)")
        } catch {
            // Send failed outright — nothing reached any relay, so there is no
            // event to echo back. Removing the optimistic row is correct here.
            pendingMessageIds.remove(optimisticId)
            deliveredProtocolsByMessageId.removeValue(forKey: optimisticId)
            if let idx = conversations.firstIndex(where: { $0.counterpartyPubkeyHex == counterpartyPubkeyHex }) {
                conversations[idx].messages.removeAll { $0.rawEventId == optimisticId }
            }
            sendError = error.localizedDescription
            logger.error("Send failed: \(error.localizedDescription)")
        }
    }

    /// Record what the relays accepted, including on a relay echo that
    /// already replaced the optimistic row while the send was in flight.
    private func rememberDeliveredProtocols(
        _ protocols: DMSendProtocols,
        optimisticId: String,
        content: String,
        counterpartyPubkeyHex: String
    ) {
        deliveredProtocolsByMessageId[optimisticId] = protocols
        guard let idx = conversations.firstIndex(where: { $0.counterpartyPubkeyHex == counterpartyPubkeyHex })
        else { return }
        let anchor = conversations[idx].messages.first(where: { $0.rawEventId == optimisticId })?.createdAt ?? Date()
        for msgIdx in conversations[idx].messages.indices {
            let existing = conversations[idx].messages[msgIdx]
            guard existing.isFromMe, existing.content == content else { continue }
            guard abs(existing.createdAt.timeIntervalSince(anchor)) < 120 else { continue }
            deliveredProtocolsByMessageId[existing.rawEventId] = protocols
            if existing.rawEventId == optimisticId {
                conversations[idx].messages[msgIdx] = DecryptedDM(
                    rawEventId: existing.rawEventId,
                    senderPubkeyHex: existing.senderPubkeyHex,
                    recipientPubkeyHex: existing.recipientPubkeyHex,
                    content: existing.content,
                    createdAt: existing.createdAt,
                    encryption: protocols.nip17 ? .nip44 : .nip04,
                    isFromMe: existing.isFromMe,
                    tags: existing.tags,
                    messageId: existing.messageId
                )
            }
        }
    }

    // MARK: - Delete Messages (NIP-09)

    /// Request deletion of specific events from relays.
    func requestDeletion(eventIds: [String]) async {
        guard let identity = currentIdentity,
              let privHex = identity.privateKeyHex else { return }

        await dmService.requestDeletion(
            privateKeyHex: privHex,
            publicKeyHex: identity.publicKeyHex,
            eventIds: eventIds
        )

        // Remove from local state
        for i in conversations.indices {
            conversations[i].messages.removeAll { eventIds.contains($0.rawEventId) }
        }
        conversations.removeAll { $0.messages.isEmpty }
    }

    /// Delete all messages in the selected conversation from relays.
    func clearAllMessages() async {
        guard let convId = selectedConversationId,
              let convo = conversations.first(where: { $0.id == convId }) else { return }

        let eventIds = convo.messages.map(\.rawEventId)
        await requestDeletion(eventIds: eventIds)
    }

    // MARK: - Selected Conversation

    var selectedConversation: DMConversation? {
        guard let id = selectedConversationId else { return nil }
        return conversations.first { $0.id == id }
    }
}

// MARK: - Haptics

/// Gentle haptic cues for Nostr chat events. Centralized so the "feel" stays
/// consistent and so new touch points can reuse the same vocabulary. Inbound
/// DMs get a medium bump (unsolicited — worth a nudge); an outbound DM clearing
/// from pending to relay-confirmed gets a lighter tick (an ack, not an alert).
@MainActor
enum Haptics {

    /// A new inbound DM landed in a conversation.
    static func messageReceived() {
        #if canImport(UIKit)
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        #endif
    }

    /// An outbound DM transitioned from sent-but-pending to relay-confirmed.
    static func messageConfirmed() {
        #if canImport(UIKit)
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        #endif
    }
}

// MARK: - Cache

private struct CachedConversations {
    let conversations: [DMConversation]
    let fetchedAt: Date
}

// MARK: - Timeout

private struct ChatTimeoutError: Error {}

/// Race an async operation against a deadline. Throws ChatTimeoutError on timeout.
private func withOverallTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @Sendable @escaping () async -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw ChatTimeoutError()
        }
        guard let result = try await group.next() else {
            throw ChatTimeoutError()
        }
        group.cancelAll()
        return result
    }
}

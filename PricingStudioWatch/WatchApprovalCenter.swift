import DPYCAuthKit
import Foundation
import os
import PricingStudioCore
import UserNotifications

private let watchApprovalLogger = Logger(
    subsystem: "com.tollbooth.dpyc.PricingStudio.watchkitapp",
    category: "WatchApproval"
)

/// One Allow Access request the Watch has decrypted and classified.
struct WatchApprovalItem: Identifiable, Equatable {
    let id: String
    let notificationID: String
    let operatorName: String
    let reason: String
    let duration: String
    let durationOptions: [String]
    let durationTitle: String
    let nonce: String
    let expiresAt: Date
    let trustHeadline: String
    let signerNpub: String
    /// Identity whose `GET /pending` returned this wrap. The same key decrypts
    /// it, signs the reply DM, and signs `POST /publish`.
    let ownerNpub: String
    let replyToHex: String
    let pinnedRelay: URL
    let replyContent: String
    let replyTags: [[String]]
    let eventId: String
    let requestId: String

    var isExpired: Bool { expiresAt <= Date() }

    var approvalRequest: ProofApprovalService.ApprovalRequest {
        ProofApprovalService.ApprovalRequest(
            signerNpub: signerNpub,
            replyToHex: replyToHex,
            pinnedRelay: pinnedRelay,
            replyContent: replyContent,
            eventId: eventId,
            requestId: requestId
        )
    }
}

/// Decrypts kind-1059 wraps on the Watch, shows Grant Proxy, and publishes
/// the signed NIP-59 reply through tollbooth-watchifier.
///
/// Every Keychain identity is registered and polled. A request for a Patron
/// key that is not the first identity still reaches the wrist, and the approve
/// tap signs with that same key.
@MainActor
final class WatchApprovalCenter: ObservableObject {
    static let shared = WatchApprovalCenter()

    static let pairingMessage = "Open Pricing Studio on your iPhone after Keychain Sharing is on. This Watch can grant proxy once your Patron key is in the shared Keychain group."
    static let offerSeconds: TimeInterval = 2 * 60 * 60
    private static let relayKey = "watchifier.relayURLs"

    @Published private(set) var items: [WatchApprovalItem] = []
    @Published private(set) var pairingNeeded = false
    @Published private(set) var hasLoadedIdentities = false
    /// "Approved." or "Rejected." until the next refresh that does not race a tap.
    @Published private(set) var outcomeNote: String?
    /// Plain failure wording. The raw Watchifier string stays in `watchifier.lastError`.
    @Published private(set) var faceNotice: String?
    @Published private(set) var identityCount = 0
    /// Event id whose Approve tap is waiting on `POST /publish`.
    @Published private(set) var submittingEventId: String?

    private var skippedInvalidCount = 0
    /// Last skip note already written to the log, so a refresh does not repeat it.
    private var loggedSkipNote: String?
    private var resolved = WatchResolvedEvents()
    /// Local notifications already posted. A refresh must not post these again.
    private var notified = WatchNotifiedEvents()
    /// Bumped when the wrist approves, declines, or a submit fails, so a
    /// `GET /pending` that was already in flight cannot overwrite that note.
    private var decisionEpoch = 0

    private init() {}

    func register(deviceToken: Data) async {
        let hex = CourierBridgeWake.hexEncodeDeviceToken(deviceToken)
        let roster = WatchKeyStore.loadRoster()
        adopt(roster)
        guard !roster.identities.isEmpty else {
            if roster.skippedInvalidCount > 0 {
                showUnusableKeys()
            } else {
                showPairing()
            }
            return
        }
        pairingNeeded = false
        let epoch = decisionEpoch
        let report = await WatchApprovalRoster.registerAll(
            bridges(for: roster.identities),
            deviceToken: hex,
            environment: apsEnvironment,
            bundleId: bundleId,
            relays: cachedRelays()
        )
        if !report.registeredNpubs.isEmpty {
            WatchifierPreferences.setRegisteredWatchToken(hex, at: Date())
        }
        // A tap that landed while registration was in flight keeps its note.
        guard epoch == decisionEpoch else { return }
        present(report.failed.map(\.message))
    }

    func noteRegistrationFailure(_ message: String) {
        WatchifierPreferences.setLastError(message)
        faceNotice = WatchAllowAccessFace.notificationRegistrationFailed
    }

    /// Content-free Courier Bridge wake, or an APNs alert that brought the app up.
    func refreshFromWake(_ userInfo: [AnyHashable: Any]) async {
        let woke = CourierBridgeWake.isContentFreeWake(userInfo) || userInfo["aps"] != nil
        guard woke else { return }
        await refresh()
    }

    func refresh() async {
        let roster = WatchKeyStore.loadRoster()
        adopt(roster)
        guard !roster.identities.isEmpty else {
            if roster.skippedInvalidCount > 0 {
                showUnusableKeys()
            } else {
                showPairing()
            }
            return
        }
        pairingNeeded = false
        let epoch = decisionEpoch
        let report = await WatchApprovalRoster.poll(bridges(for: roster.identities))
        guard !report.batches.isEmpty else {
            // A decision landed while this refresh was in flight. Keep its note.
            guard epoch == decisionEpoch else { return }
            outcomeNote = nil
            present(report.failed.map(\.message))
            return
        }
        let now = Date()
        resolved.prune(now: now)
        notified.prune(now: now)
        // Merge after the fetches return so an approve that finished while
        // they were in flight is already in `resolved` and cannot come back.
        let owned = WatchApprovalRoster.merge(report.batches, hiding: resolved, now: now)
        let next = classify(owned, identities: roster.identities)
            .filter { !resolved.contains($0.eventId, now: now) }
        items = next
        postLocalNotifications(for: next, now: now)
        guard epoch == decisionEpoch else { return }
        outcomeNote = nil
        present(report.failed.map(\.message))
    }

    @discardableResult
    func approve(_ item: WatchApprovalItem, duration: String? = nil) async -> Bool {
        guard !item.isExpired else {
            noteDecision("This proxy offer has expired.")
            return false
        }
        let chosen = duration ?? item.duration
        let now = Date()
        let prepared: WatchApprovalRoster.PreparedApproval
        do {
            prepared = try WatchApprovalRoster.prepare(
                eventId: item.eventId,
                ownerNpub: item.ownerNpub,
                replyContent: item.replyContent,
                duration: chosen,
                resolved: resolved,
                submittingEventId: submittingEventId,
                now: now
            )
        } catch {
            noteDecision("Already decided.")
            return false
        }
        guard let identity = WatchKeyStore.identity(npub: prepared.ownerNpub) else {
            showPairing()
            return false
        }
        outcomeNote = nil
        submittingEventId = item.eventId
        defer { submittingEventId = nil }
        do {
            let wrap = try WatchReplySigner.giftWrap(
                replyContent: prepared.replyContent,
                replyTags: item.replyTags,
                replyToHex: item.replyToHex,
                identity: identity
            )
            let signed = try WatchReplySigner.json(wrap)
            _ = try await client(for: identity).publish(
                signedEventJSON: signed,
                relayURL: item.pinnedRelay,
                resolveEventId: prepared.resolveEventId
            )
            resolved.insert(item.eventId, now: Date())
            dismiss(item)
            noteDecision(WatchAllowAccessFace.approved)
            WatchifierPreferences.setLastError(nil)
            rememberRelay(item.pinnedRelay)
            return true
        } catch {
            record(error)
            return false
        }
    }

    /// Reject completes without a reply. The operator's drain finds nothing.
    /// The id is remembered so the next refresh cannot put the row back.
    func reject(_ item: WatchApprovalItem) {
        guard WatchApprovalRoster.declineEnabled(
            submittingEventId: submittingEventId,
            eventId: item.eventId,
            resolved: resolved,
            now: Date()
        ) else { return }
        resolved.insert(item.eventId, now: Date())
        dismiss(item)
        noteDecision(WatchAllowAccessFace.rejected)
    }

    func approveEnabled(for item: WatchApprovalItem, now: Date = Date()) -> Bool {
        WatchApprovalRoster.approveEnabled(
            isExpired: item.isExpired,
            submittingEventId: submittingEventId,
            eventId: item.eventId,
            resolved: resolved,
            now: now
        )
    }

    func declineEnabled(for item: WatchApprovalItem, now: Date = Date()) -> Bool {
        WatchApprovalRoster.declineEnabled(
            submittingEventId: submittingEventId,
            eventId: item.eventId,
            resolved: resolved,
            now: now
        )
    }

    func handleNotification(action: String, request: ProofApprovalService.ApprovalRequest) async {
        if let item = items.first(where: { $0.eventId == request.eventId }) {
            if action == ProofApprovalService.approveActionId {
                await approve(item)
            } else if action == ProofApprovalService.rejectActionId {
                reject(item)
            }
            return
        }
        let rebuilt = item(from: request)
        if action == ProofApprovalService.approveActionId {
            await approve(rebuilt)
        } else if action == ProofApprovalService.rejectActionId {
            reject(rebuilt)
        }
    }

    // MARK: - Classification

    /// Decrypt each wrap with the identity that fetched it, and only that one.
    private func classify(
        _ owned: [WatchApprovalRoster.OwnedWrap],
        identities: [WatchKeyStore.Identity]
    ) -> [WatchApprovalItem] {
        var found: [WatchApprovalItem] = []
        var seenNonces: Set<String> = []
        var seenEvents: Set<String> = []
        for entry in owned {
            guard seenEvents.insert(entry.event.id).inserted else { continue }
            guard entry.event.kind == NostrEventKind.giftWrap.rawValue else { continue }
            guard let identity = identities.first(where: { $0.npub == entry.ownerNpub }) else { continue }
            let wrap = entry.event
            let event = NostrEvent(
                id: wrap.id,
                pubkey: wrap.pubkey,
                created_at: wrap.created_at,
                kind: wrap.kind,
                tags: wrap.tags,
                content: wrap.content,
                sig: wrap.sig
            )
            guard let unwrapped = try? GiftWrap.unwrap(event, recipientPrivateKeyHex: privateKey(identity)),
                  let challenge = ProofApprovalService.classify(
                    tags: unwrapped.rumor.tags,
                    requestId: unwrapped.rumor.id
                  ) else { continue }
            guard seenNonces.insert(challenge.nonce).inserted else { continue }
            let item = makeItem(
                wrap: wrap,
                challenge: challenge,
                sealPubkey: unwrapped.sealPubkey,
                identity: identity
            )
            rememberRelay(item.pinnedRelay)
            found.append(item)
        }
        return found.sorted { $0.expiresAt < $1.expiresAt }
    }

    private func makeItem(
        wrap: WatchifierWrappedEvent,
        challenge: ProofApprovalService.ProofChallenge,
        sealPubkey: String,
        identity: WatchKeyStore.Identity
    ) -> WatchApprovalItem {
        let trust = ProofProvenance.assess(
            attestationJSON: challenge.payload.attestationJSON,
            expectedSenderPubkeyHex: sealPubkey,
            expectedSubjectNpub: identity.npub,
            expectedChallenge: challenge.nonce,
            knownOperatorPubkeyHexes: [identity.publicKeyHex],
            priorContactPubkeyHexes: [identity.publicKeyHex],
            resolvedOperatorName: identity.npub,
            claimedService: challenge.payload.form.title,
            signatureValidator: { event in
                verifyEventSignature(NostrEvent(
                    id: event.id,
                    pubkey: event.pubkey,
                    created_at: event.created_at,
                    kind: event.kind,
                    tags: event.tags,
                    content: event.content,
                    sig: event.sig
                ))
            }
        )
        let durationOptions = ProofApprovalService.durationOptions(for: challenge)
        let duration = ProofApprovalService.initialDuration(
            preferred: ProofApprovalService.defaultDuration,
            options: durationOptions
        )
        let reply = ProofApprovalService.buildApprovalReply(challenge, duration: duration)
        return WatchApprovalItem(
            id: challenge.nonce,
            notificationID: "proof-\(challenge.nonce)",
            operatorName: trust.resolvedIdentity ?? trust.headline,
            reason: trust.reason ?? trust.detail,
            duration: duration,
            durationOptions: durationOptions,
            durationTitle: ProofApprovalService.durationTitle(for: challenge),
            nonce: challenge.nonce,
            expiresAt: expiry(createdAt: wrap.created_at),
            trustHeadline: trust.headline,
            signerNpub: identity.npub,
            ownerNpub: identity.npub,
            replyToHex: sealPubkey,
            pinnedRelay: challenge.pinnedRelay,
            replyContent: reply,
            replyTags: challenge.payload.replyTags,
            eventId: wrap.id,
            requestId: challenge.payload.requestId
        )
    }

    private func item(from request: ProofApprovalService.ApprovalRequest) -> WatchApprovalItem {
        let nonce = nonce(in: request.replyContent) ?? request.eventId
        let duration = ProofApprovalService.defaultDuration
        return WatchApprovalItem(
            id: nonce,
            notificationID: "proof-\(nonce)",
            operatorName: WatchAllowAccessFace.screenTitle,
            reason: "",
            duration: duration,
            durationOptions: [duration],
            durationTitle: ProofApprovalService.durationFallbackTitle,
            nonce: nonce,
            expiresAt: Date().addingTimeInterval(Self.offerSeconds),
            trustHeadline: "",
            signerNpub: request.signerNpub,
            ownerNpub: request.signerNpub,
            replyToHex: request.replyToHex,
            pinnedRelay: request.pinnedRelay,
            replyContent: request.replyContent,
            replyTags: request.replyTags,
            eventId: request.eventId,
            requestId: request.requestId
        )
    }

    private func expiry(createdAt: Int) -> Date {
        guard createdAt > 1_000_000_000 else {
            return Date().addingTimeInterval(Self.offerSeconds)
        }
        return Date(timeIntervalSince1970: TimeInterval(createdAt) + Self.offerSeconds)
    }

    private func nonce(in reply: String) -> String? {
        guard let data = reply.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let nonce = object["nonce"] as? String, !nonce.isEmpty else { return nil }
        return nonce
    }

    private func privateKey(_ identity: WatchKeyStore.Identity) -> String {
        (try? NostrKeyService.privateKeyHexFromNsec(identity.nsec)) ?? ""
    }

    // MARK: - Notifications

    /// Posts a local notification once per `eventId`. Later refreshes of a
    /// still-pending wrap skip it, so the default sound does not fire again.
    private func postLocalNotifications(for items: [WatchApprovalItem], now: Date) {
        let fresh = WatchApprovalRoster.eventIdsToNotify(
            items.map(\.eventId),
            alreadyNotified: notified,
            now: now
        )
        guard !fresh.isEmpty else { return }
        let pending = Dictionary(uniqueKeysWithValues: items.map { ($0.eventId, $0) })
        let center = UNUserNotificationCenter.current()
        for eventId in fresh {
            guard let item = pending[eventId] else { continue }
            notified.insert(eventId, now: now)
            let content = UNMutableNotificationContent()
            content.title = WatchAllowAccessFace.screenTitle
            content.subtitle = item.operatorName
            content.body = item.reason
            content.sound = .default
            content.categoryIdentifier = ProofApprovalService.categoryId
            content.threadIdentifier = ProofApprovalService.approvalThreadIdentifier(nonce: item.nonce)
            content.userInfo = item.approvalRequest.userInfo
            let request = UNNotificationRequest(
                identifier: item.notificationID,
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    /// Approve and reject both come through here. Drop the row and the local
    /// notification, delivered or still queued, so the haptic does not linger.
    private func dismiss(_ item: WatchApprovalItem) {
        items.removeAll { $0.eventId == item.eventId || $0.id == item.id }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [item.notificationID])
        center.removePendingNotificationRequests(withIdentifiers: [item.notificationID])
    }

    // MARK: - Client

    private func bridges(for identities: [WatchKeyStore.Identity]) -> [WatchifierIdentityBridge] {
        identities.map { WatchifierIdentityBridge(npub: $0.npub, client: client(for: $0)) }
    }

    private func client(for identity: WatchKeyStore.Identity) -> WatchifierClient {
        let prefs = WatchifierPreferences.load()
        return WatchifierClient(
            baseURL: prefs.resolvedBridgeURL,
            transport: URLSessionWatchifierTransport()
        ) { request in
            do {
                return try WatchNIP98.authorizationHeader(for: request, identity: identity)
            } catch {
                throw WatchifierClientError.signerFailed("Could not sign the Watchifier request.")
            }
        }
    }

    private var bundleId: String {
        Bundle.main.bundleIdentifier ?? "com.tollbooth.dpyc.PricingStudio.watchkitapp"
    }

    private var apsEnvironment: WatchifierEnvironment {
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }

    private func cachedRelays() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: Self.relayKey) ?? []).compactMap(URL.init(string:))
    }

    private func rememberRelay(_ url: URL) {
        var relays = UserDefaults.standard.stringArray(forKey: Self.relayKey) ?? []
        let text = url.absoluteString
        guard !relays.contains(text) else { return }
        relays.append(text)
        UserDefaults.standard.set(relays, forKey: Self.relayKey)
    }

    private func adopt(_ roster: WatchKeyStore.Roster) {
        hasLoadedIdentities = true
        identityCount = roster.identities.count
        skippedInvalidCount = roster.skippedInvalidCount
    }

    /// Raw failure strings go to `watchifier.lastError`. The face gets a plain sentence.
    /// A skipped key is logged and stored there too, and does not change the face
    /// while another identity is connected.
    private func present(_ failures: [String]) {
        let raws = failures.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let skippedNote = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
        logSkippedKeys(skippedNote)
        if raws.isEmpty {
            faceNotice = nil
            WatchifierPreferences.setLastError(skippedNote)
            return
        }
        var diagnostic = raws.joined(separator: "\n")
        if let skippedNote {
            diagnostic = skippedNote + "\n" + diagnostic
        }
        WatchifierPreferences.setLastError(diagnostic)
        faceNotice = WatchAllowAccessFace.message(forTechnical: raws)
    }

    private func showUnusableKeys() {
        pairingNeeded = false
        items = []
        identityCount = 0
        faceNotice = WatchAllowAccessFace.syncKeysOnPhone
        outcomeNote = nil
        hasLoadedIdentities = true
        let note = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
        logSkippedKeys(note)
        WatchifierPreferences.setLastError(note)
    }

    private func showPairing() {
        pairingNeeded = true
        items = []
        identityCount = 0
        faceNotice = nil
        outcomeNote = nil
        hasLoadedIdentities = true
        WatchifierPreferences.setLastError(Self.pairingMessage)
    }

    /// Count only. The note never includes an npub or an nsec.
    private func logSkippedKeys(_ note: String?) {
        guard note != loggedSkipNote else { return }
        loggedSkipNote = note
        guard let note else { return }
        watchApprovalLogger.notice("\(note, privacy: .public)")
    }

    private func noteDecision(_ text: String) {
        decisionEpoch += 1
        outcomeNote = text
        faceNotice = nil
    }

    private func record(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let skippedNote = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
        logSkippedKeys(skippedNote)
        if let skippedNote {
            WatchifierPreferences.setLastError(skippedNote + "\n" + message)
        } else {
            WatchifierPreferences.setLastError(message)
        }
        decisionEpoch += 1
        outcomeNote = nil
        faceNotice = WatchAllowAccessFace.message(forTechnical: message)
    }
}

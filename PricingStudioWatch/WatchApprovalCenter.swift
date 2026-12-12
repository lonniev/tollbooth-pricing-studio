import DPYCAuthKit
import Foundation
import PricingStudioCore
import UserNotifications

/// One Allow Access request the Watch has decrypted and classified.
struct WatchApprovalItem: Identifiable, Equatable {
    let id: String
    let notificationID: String
    let operatorName: String
    let reason: String
    let duration: String
    let nonce: String
    let expiresAt: Date
    let trustHeadline: String
    let signerNpub: String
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

/// Decrypts kind-1059 wraps on the Watch, shows Allow Access, and publishes
/// the signed NIP-59 reply through tollbooth-watchifier.
@MainActor
final class WatchApprovalCenter: ObservableObject {
    static let shared = WatchApprovalCenter()

    static let pairingMessage = "Open Pricing Studio on your iPhone after Keychain Sharing is on. This Watch signs Allow Access once your Patron key is in the shared Keychain group."
    static let offerSeconds: TimeInterval = 2 * 60 * 60
    private static let relayKey = "watchifier.relayURLs"

    @Published private(set) var items: [WatchApprovalItem] = []
    @Published private(set) var pairingNeeded = false
    @Published private(set) var status = "Waiting for Allow Access."

    private init() {}

    func register(deviceToken: Data) async {
        let hex = CourierBridgeWake.hexEncodeDeviceToken(deviceToken)
        guard let identity = WatchKeyStore.loadIdentities().first else {
            showPairing()
            return
        }
        pairingNeeded = false
        do {
            try await client(for: identity).register(
                deviceToken: hex,
                environment: apsEnvironment,
                bundleId: bundleId,
                relays: cachedRelays()
            )
            WatchifierPreferences.setRegisteredWatchToken(hex, at: Date())
            WatchifierPreferences.setLastError(nil)
            status = "Registered with Watchifier."
        } catch {
            record(error)
        }
    }

    func noteRegistrationFailure(_ message: String) {
        WatchifierPreferences.setLastError(message)
        status = message
    }

    /// Content-free Courier Bridge wake, or an APNs alert that brought the app up.
    func refreshFromWake(_ userInfo: [AnyHashable: Any]) async {
        let woke = CourierBridgeWake.isContentFreeWake(userInfo) || userInfo["aps"] != nil
        guard woke else { return }
        await refresh()
    }

    func refresh() async {
        let identities = WatchKeyStore.loadIdentities()
        guard let identity = identities.first else {
            showPairing()
            return
        }
        pairingNeeded = false
        do {
            let wraps = try await client(for: identity).fetchPending()
            let next = classify(wraps, identities: identities)
            items = next
            postLocalNotifications(for: next)
            status = next.isEmpty ? "No Allow Access waiting." : "\(next.count) Allow Access"
            WatchifierPreferences.setLastError(nil)
        } catch {
            record(error)
        }
    }

    func approve(_ item: WatchApprovalItem) async {
        guard !item.isExpired else {
            status = "This Allow Access offer has expired."
            return
        }
        guard let identity = WatchKeyStore.identity(npub: item.signerNpub) else {
            showPairing()
            return
        }
        do {
            let wrap = try WatchReplySigner.giftWrap(
                replyContent: item.replyContent,
                replyTags: item.replyTags,
                replyToHex: item.replyToHex,
                identity: identity
            )
            let signed = try WatchReplySigner.json(wrap)
            _ = try await client(for: identity).publish(
                signedEventJSON: signed,
                relayURL: item.pinnedRelay,
                resolveEventId: true
            )
            rememberRelay(item.pinnedRelay)
            dismiss(item)
            status = "Approved."
        } catch {
            record(error)
        }
    }

    /// Reject completes without a reply. The operator's drain finds nothing.
    func reject(_ item: WatchApprovalItem) {
        dismiss(item)
        status = "Rejected."
    }

    func handleNotification(action: String, userInfo: [AnyHashable: Any]) async {
        guard let request = ProofApprovalService.ApprovalRequest(userInfo: userInfo) else { return }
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

    private func classify(
        _ wraps: [WatchifierWrappedEvent],
        identities: [WatchKeyStore.Identity]
    ) -> [WatchApprovalItem] {
        var found: [WatchApprovalItem] = []
        var seenNonces: Set<String> = []
        for wrap in wraps where wrap.kind == NostrEventKind.giftWrap.rawValue {
            let event = NostrEvent(
                id: wrap.id,
                pubkey: wrap.pubkey,
                created_at: wrap.created_at,
                kind: wrap.kind,
                tags: wrap.tags,
                content: wrap.content,
                sig: wrap.sig
            )
            for identity in identities {
                guard let unwrapped = try? GiftWrap.unwrap(event, recipientPrivateKeyHex: privateKey(identity)),
                      let challenge = ProofApprovalService.classify(
                        tags: unwrapped.rumor.tags,
                        requestId: unwrapped.rumor.id
                      ) else { continue }
                guard seenNonces.insert(challenge.nonce).inserted else { break }
                let item = makeItem(
                    wrap: wrap,
                    challenge: challenge,
                    sealPubkey: unwrapped.sealPubkey,
                    identity: identity
                )
                rememberRelay(item.pinnedRelay)
                found.append(item)
                break
            }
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
        let duration = ProofApprovalService.defaultDuration
        let reply = ProofApprovalService.buildApprovalReply(challenge, duration: duration)
        return WatchApprovalItem(
            id: challenge.nonce,
            notificationID: "proof-\(challenge.nonce)",
            operatorName: trust.resolvedIdentity ?? trust.headline,
            reason: trust.reason ?? trust.detail,
            duration: duration,
            nonce: challenge.nonce,
            expiresAt: expiry(createdAt: wrap.created_at),
            trustHeadline: trust.headline,
            signerNpub: identity.npub,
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
        return WatchApprovalItem(
            id: nonce,
            notificationID: "proof-\(nonce)",
            operatorName: "Allow Access",
            reason: "",
            duration: ProofApprovalService.defaultDuration,
            nonce: nonce,
            expiresAt: Date().addingTimeInterval(Self.offerSeconds),
            trustHeadline: "",
            signerNpub: request.signerNpub,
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

    private func postLocalNotifications(for items: [WatchApprovalItem]) {
        let center = UNUserNotificationCenter.current()
        for item in items {
            let content = UNMutableNotificationContent()
            content.title = "Allow Access"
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

    private func dismiss(_ item: WatchApprovalItem) {
        items.removeAll { $0.id == item.id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [item.notificationID])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [item.notificationID])
    }

    // MARK: - Client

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

    private func showPairing() {
        pairingNeeded = true
        items = []
        status = Self.pairingMessage
        WatchifierPreferences.setLastError(Self.pairingMessage)
    }

    private func record(_ error: Error) {
        let message = error.localizedDescription
        WatchifierPreferences.setLastError(message)
        status = message
    }
}

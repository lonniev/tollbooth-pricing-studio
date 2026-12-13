import DPYCAuthKit
import Foundation
import os
import PricingStudioCore
import WatchKit

private let watchApprovalLogger = Logger(
    subsystem: "com.tollbooth.dpyc.PricingStudio.watchkitapp",
    category: "WatchApproval"
)

/// One Allow Access request the Watch has decrypted and classified.
struct WatchApprovalItem: Identifiable, Equatable {
    let id: String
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
}

/// Decrypts kind-1059 wraps on the Watch, shows Grant Proxy, and publishes
/// the signed NIP-59 reply through tollbooth-watchifier.
///
/// Every Keychain identity is registered and polled. A request for a Patron
/// key that is not the first identity still reaches the wrist, and the approve
/// tap signs with that same key.
///
/// Foreground refresh, a push wake, and device-token registration all go
/// through `WatchTrafficGuard`. Overlapping calls share one in-flight request.
/// The guard detaches that request, so a SwiftUI `.task` restart cancels the
/// view's task and not the `URLSession` call Watchifier is already answering.
@MainActor
final class WatchApprovalCenter: ObservableObject {
    static let shared = WatchApprovalCenter()

    static let pairingMessage = "Open Pricing Studio on your iPhone after Keychain Sharing is on. This Watch can grant proxy once your Patron key is in the shared Keychain group."
    static let offerSeconds: TimeInterval = 2 * 60 * 60
    private static let relayKey = "watchifier.relayURLs"

    @Published private(set) var items: [WatchApprovalItem] = []
    @Published private(set) var pairingNeeded = false
    @Published private(set) var hasLoadedIdentities = false
    /// False until a `GET /pending` pass hears back. All Clear waits on this,
    /// so a registration that finishes first cannot say the queue is empty.
    @Published private(set) var hasCompletedRefresh = false
    /// Event id from a `dpyc` push, until that request is on screen or the
    /// refresh that looked for it comes back without it.
    @Published private(set) var focusedEventId: String?
    /// "Granted for 2 hours." or "Declined." until the hold elapses.
    /// A refresh must not clear this early.
    @Published private(set) var outcomeNote: String?
    /// Plain failure wording. The raw Watchifier string stays in `watchifier.lastError`.
    @Published private(set) var faceNotice: String?
    @Published private(set) var identityCount = 0
    /// Event id whose Grant tap is waiting on `POST /publish`.
    @Published private(set) var submittingEventId: String?
    /// True while Restart is clearing this process and asking the guard again.
    @Published private(set) var isRestarting = false
    /// Bumped so the foreground `.task` starts a fresh loop after Restart.
    @Published private(set) var foregroundLoop = 0
    /// `1.23.4 (482) · 08d2aaa` for All Clear. Read from the bundle once.
    @Published private(set) var buildLine: String
    /// Set when a newer TestFlight build has been published. Nil otherwise.
    @Published private(set) var updateNotice: String?

    private var skippedInvalidCount = 0
    /// Last skip note already written to the log, so a refresh does not repeat it.
    private var loggedSkipNote: String?
    private var resolved = WatchResolvedEvents()
    /// Keeps `outcomeNote` readable after a tap. `refresh()` consults it
    /// instead of clearing the sentence in the same turn.
    private var outcomeHold: WatchOutcomeHold?
    /// Bumped when the wrist grants, declines, or a submit fails, so a
    /// `GET /pending` that was already in flight cannot overwrite that note.
    private var decisionEpoch = 0
    private let traffic = WatchTrafficGuard()
    /// Bumped when a new foreground loop starts. A restarted `.task` must
    /// not leave the previous loop polling beside it.
    private var foregroundGeneration = 0
    private var pollRetryTask: Task<Void, Never>?
    private var registerRetryTask: Task<Void, Never>?
    private var lastDeviceToken: Data?
    private var approveTask: Task<Void, Never>?
    /// So a cancelled Grant's `defer` cannot clear the submission that replaced it.
    private var approveToken = UUID()
    /// Set for the one refresh Restart asks for. A normal poll does not arm it,
    /// so a wake inside the floor still does not schedule an extra `GET /pending`.
    private var retryWhenSpacingAllows = false
    /// Same idea for `POST /register`. There is no foreground register loop,
    /// so a Restart that lands inside the success window has to ask again when
    /// the guard says the window has closed.
    private var retryRegisterWhenSpacingAllows = false
    private var updateClock = WatchUpdateClock()
    private var updateCheckInFlight = false
    /// Recipient from the same push as `focusedEventId`. Not shown.
    private var focusedRecipient: String?

    private init() {
        let running = WatchBundleBuild.current()
        buildLine = running.faceLine
        updateClock = WatchUpdateStore.load()
        updateNotice = updateClock.notice
    }

    func register(deviceToken: Data) async {
        lastDeviceToken = deviceToken
        // A tap already named a request. Registering every identity first
        // would hold the one wire and leave the face on Checking. The tap's
        // refresh registers after that request is fetched. A token this
        // process already registered recently is skipped by the ledger.
        if focusedEventId != nil && !hasCompletedRefresh {
            return
        }
        await registerStoredToken()
    }

    func noteRegistrationFailure(_ message: String) {
        WatchifierPreferences.setLastError(message)
        faceNotice = WatchAllowAccessFace.notificationRegistrationFailed
    }

    /// Content-free Courier Bridge wake, or an APNs alert that brought the app up.
    func refreshFromWake(_ userInfo: [AnyHashable: Any]) async {
        notePush(userInfo)
        let woke = CourierBridgeWake.isContentFreeWake(userInfo) || userInfo["aps"] != nil || focusedEventId != nil
        guard woke else { return }
        await refresh()
    }

    /// A tap on Watchifier's alert, including a cold launch from that tap.
    /// The named recipient is fetched first. Registration runs after, and
    /// only for identities the ledger does not already consider fresh.
    func openFromNotification(_ userInfo: [AnyHashable: Any]) async {
        await openFromNotification(target: WatchPushPayload.target(in: userInfo))
    }

    /// A tap, after `dpyc` has already been read off the non-Sendable payload.
    /// Nil is an old server: refresh, and do not pretend a request was named.
    func openFromNotification(target: WatchPushTarget?) async {
        if let target {
            remember(target)
        }
        await refresh()
        await registerStoredToken()
    }

    /// Drop the pushed-request focus so a queue can show its list again.
    func dismissPushFocus() {
        focusedEventId = nil
        focusedRecipient = nil
    }

    /// Remember a `dpyc` target. A push without one leaves the current focus
    /// alone: the wake and the tap can arrive as two calls, and only one of
    /// them has to carry the key. Old servers send no key, and this does nothing.
    private func notePush(_ userInfo: [AnyHashable: Any]) {
        guard let target = WatchPushPayload.target(in: userInfo) else { return }
        remember(target)
    }

    private func remember(_ target: WatchPushTarget) {
        focusedRecipient = target.recipient
        let alreadyShown = items.contains { WatchPushPayload.sameEvent($0.eventId, target.eventId) }
        if focusedEventId != target.eventId {
            focusedEventId = target.eventId
        }
        if !alreadyShown {
            assign(\.hasCompletedRefresh, false)
        }
    }

    /// The leading identity answered. If it is the pushed request, put that
    /// row on the face now. This does not mark the refresh complete: the
    /// rest of the roster is still walking, and an empty answer here is not
    /// All Clear.
    func integratePriorityBatch(_ batch: WatchApprovalRoster.Batch, epoch: Int) {
        guard epoch == decisionEpoch, let focus = focusedEventId else { return }
        guard batch.events.contains(where: { WatchPushPayload.sameEvent($0.id, focus) }) else { return }
        let roster = WatchKeyStore.loadRoster()
        let now = Date()
        resolved.prune(now: now)
        let owned = WatchApprovalRoster.merge([batch], hiding: resolved, now: now)
        let found = classify(owned, identities: roster.identities)
            .filter { WatchPushPayload.sameEvent($0.eventId, focus) }
        guard !found.isEmpty else { return }
        var next = items
        for item in found where !next.contains(where: { WatchPushPayload.sameEvent($0.eventId, item.eventId) }) {
            next.append(item)
        }
        assign(\.items, next.sorted { $0.expiresAt < $1.expiresAt })
        assign(\.pairingNeeded, false)
        assign(\.hasLoadedIdentities, true)
    }

    /// Polite poll while Grant Proxy is on screen. The view's `.task` owns
    /// this loop. Wakes and `applicationDidBecomeActive` call `refresh()`
    /// once; the guard drops them when this loop already polled.
    func maintainWhileActive() async {
        foregroundGeneration += 1
        let generation = foregroundGeneration
        // Poll first. The catalog check is a different host and must not
        // delay Grant Proxy, and `shouldCheck` makes the later passes free.
        await refresh()
        await considerUpdateCheck()
        let spacing = WatchTrafficPolicy.standard.foregroundInterval
        while !Task.isCancelled, generation == foregroundGeneration {
            try? await Task.sleep(for: .seconds(spacing))
            if Task.isCancelled || generation != foregroundGeneration { return }
            await refresh()
            await considerUpdateCheck()
        }
    }

    /// What a force-quit gives the wrist, without leaving the process and
    /// without bypassing `WatchTrafficGuard`.
    ///
    /// Clears the queue, the face, the confirmation, and remembered
    /// approve/decline ids (`WatchSessionMemory.cleared`). Cancels in-flight
    /// Watchifier calls and an in-flight Grant. Reloads keys on the next
    /// `refresh` / `registerStoredToken`. Those asks go through the guard, so
    /// a Restart inside the floor does not send. Does not call `exit`.
    func restart() async {
        guard !isRestarting else { return }
        isRestarting = true
        defer { isRestarting = false }

        clearTransientMemory()
        retryWhenSpacingAllows = true
        retryRegisterWhenSpacingAllows = true
        approveTask?.cancel()
        approveTask = nil
        approveToken = UUID()
        // The old foreground loop must stop before the new one starts, or
        // both would poll. The new loop starts only after cancel has landed,
        // so its retry is not the one this function then cancels.
        foregroundGeneration += 1
        cancelPollRetry()
        cancelRegisterRetry()
        await traffic.cancelInFlight()
        cancelPollRetry()
        cancelRegisterRetry()
        foregroundLoop += 1
        WKApplication.shared().registerForRemoteNotifications()
        await registerStoredToken()
        // The catalog fetch can take its timeout. It must not keep Restart disabled.
        isRestarting = false
        await considerUpdateCheck()
    }

    /// The decision button owns this task so Restart can cancel the publish.
    func beginApprove(_ item: WatchApprovalItem, duration: String) {
        approveTask?.cancel()
        let token = UUID()
        approveToken = token
        let task = Task { @MainActor in
            _ = await self.approve(item, duration: duration, token: token)
        }
        approveTask = task
    }

    /// At most one catalog read per `WatchUpdateNotice.minimumInterval`.
    /// Launch, the open-face loop, and Restart all come through here. A
    /// failure leaves the notice unchanged and still consumes the interval.
    func considerUpdateCheck(now: Date = Date()) async {
        guard !updateCheckInFlight else { return }
        guard WatchUpdateNotice.shouldCheck(lastAttempt: updateClock.lastAttempt, now: now) else { return }
        updateCheckInFlight = true
        defer { updateCheckInFlight = false }
        updateClock.lastAttempt = now
        WatchUpdateStore.save(updateClock)
        let running = WatchBundleBuild.current().buildNumber
        let payload = await WatchBuildCatalogClient.payload(
            from: WatchBuildCatalog.latestBuildURL,
            transport: URLSessionBuildCatalogTransport()
        )
        updateClock.notice = WatchUpdateNotice.apply(
            previousNotice: updateClock.notice,
            runningBuild: running,
            payload: payload
        )
        WatchUpdateStore.save(updateClock)
        assign(\.updateNotice, updateClock.notice)
    }

    func refresh() async {
        let roster = WatchKeyStore.loadRoster()
        guard !roster.identities.isEmpty else {
            retryWhenSpacingAllows = false
            showEmpty(roster)
            return
        }
        let refs = roster.identities.map {
            WatchIdentityRef(npub: $0.npub, publicKeyHex: $0.publicKeyHex)
        }
        let leading = WatchRecipientMatch.npub(matching: focusedRecipient, in: refs)
        let bridges = bridges(for: roster.identities)
        let epoch = decisionEpoch
        let outcome = await traffic.runPending {
            await WatchApprovalRoster.poll(bridges, leadingNpub: leading, onBatch: { batch in
                await MainActor.run {
                    WatchApprovalCenter.shared.integratePriorityBatch(batch, epoch: epoch)
                }
            })
        }
        // Joiners and calls inside the floor must not publish. Publishing
        // the same screen again is what made watchOS resign active and
        // start the next poll. A poll that started before Restart lost the
        // epoch race and must not publish either.
        switch outcome {
        case .performed(let report):
            guard epoch == decisionEpoch else { return }
            armPollRetry(outcome)
            adopt(roster)
            await applyPoll(report, roster: roster, epoch: epoch)
        case .suppressed(let retryAfter):
            if let focus = focusedEventId,
               !items.contains(where: { WatchPushPayload.sameEvent($0.eventId, focus) }) {
                schedulePollRetry(after: retryAfter)
            }
            armPollRetry(outcome)
        case .shared(_):
            armPollRetry(outcome)
        }
    }

    @discardableResult
    func approve(_ item: WatchApprovalItem, duration: String? = nil, token: UUID) async -> Bool {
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
            // A second tap while this grant is in flight, or just after it
            // landed, must not replace the confirmation the first tap shows.
            if let refusal = error as? WatchApprovalRefusal {
                if case .alreadySubmitting = refusal { return false }
            }
            if outcomeNote.map(WatchAllowAccessFace.isDecision) == true { return false }
            noteDecision("Already decided.")
            return false
        }
        guard let identity = WatchKeyStore.identity(npub: prepared.ownerNpub) else {
            showPairing()
            return false
        }
        clearOutcome()
        let epoch = decisionEpoch
        submittingEventId = item.eventId
        defer {
            if approveToken == token, submittingEventId == item.eventId {
                submittingEventId = nil
            }
        }
        do {
            let wrap = try WatchReplySigner.giftWrap(
                replyContent: prepared.replyContent,
                replyTags: item.replyTags,
                replyToHex: item.replyToHex,
                identity: identity
            )
            let signed = try WatchReplySigner.json(wrap)
            let publisher = client(for: identity)
            let relay = item.pinnedRelay
            let resolveId = prepared.resolveEventId
            _ = try await traffic.runExclusive {
                try await publisher.publish(
                    signedEventJSON: signed,
                    relayURL: relay,
                    resolveEventId: resolveId
                )
            }
            // Restart bumped the epoch and cancelled this task. Drop the
            // result: the publish may already have reached Watchifier, and
            // the next poll is what shows it again.
            guard epoch == decisionEpoch, !Task.isCancelled else { return false }
            resolved.insert(item.eventId, now: Date())
            dismiss(item)
            let chosenCode = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = chosenCode.isEmpty ? ProofApprovalService.defaultDuration : chosenCode
            noteDecision(WatchAllowAccessFace.granted(for: ProofApprovalService.durationLabel(for: code)))
            WatchifierPreferences.setLastError(nil)
            rememberRelay(item.pinnedRelay)
            return true
        } catch {
            guard epoch == decisionEpoch else { return false }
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
        noteDecision(WatchAllowAccessFace.declined)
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
        let duration = ProofApprovalService.initialDuration(for: challenge)
        let reply = ProofApprovalService.buildApprovalReply(challenge, duration: duration)
        return WatchApprovalItem(
            id: challenge.nonce,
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

    private func expiry(createdAt: Int) -> Date {
        guard createdAt > 1_000_000_000 else {
            return Date().addingTimeInterval(Self.offerSeconds)
        }
        return Date(timeIntervalSince1970: TimeInterval(createdAt) + Self.offerSeconds)
    }

    private func privateKey(_ identity: WatchKeyStore.Identity) -> String {
        (try? NostrKeyService.privateKeyHexFromNsec(identity.nsec)) ?? ""
    }

    /// Grant and decline both come through here. Drop the row. Watchifier's
    /// APNs alert is the only banner; this app does not post another.
    private func dismiss(_ item: WatchApprovalItem) {
        items.removeAll { $0.eventId == item.eventId || $0.id == item.id }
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

    private func registerStoredToken() async {
        guard let deviceToken = lastDeviceToken else {
            retryRegisterWhenSpacingAllows = false
            return
        }
        let hex = CourierBridgeWake.hexEncodeDeviceToken(deviceToken)
        let roster = WatchKeyStore.loadRoster()
        guard !roster.identities.isEmpty else {
            retryRegisterWhenSpacingAllows = false
            showEmpty(roster)
            return
        }
        let now = Date()
        let due = Set(WatchRegisterLedger.due(
            identities: roster.identities.map(\.npub),
            token: hex,
            now: now,
            records: WatchRegisterLedger.load()
        ))
        let bridges = bridges(for: roster.identities).filter { due.contains($0.npub) }
        guard !bridges.isEmpty else {
            retryRegisterWhenSpacingAllows = false
            return
        }
        let relays = cachedRelays()
        let environment = apsEnvironment
        let bundle = bundleId
        let epoch = decisionEpoch
        let outcome = await traffic.runRegister(key: hex) {
            await WatchApprovalRoster.registerAll(
                bridges,
                deviceToken: hex,
                environment: environment,
                bundleId: bundle,
                relays: relays
            )
        }
        switch outcome {
        case .performed(let report):
            if !report.registeredNpubs.isEmpty {
                let registeredAt = Date()
                WatchifierPreferences.setRegisteredWatchToken(hex, at: registeredAt)
                WatchRegisterLedger.save(WatchRegisterLedger.marking(
                    report.registeredNpubs,
                    token: hex,
                    at: registeredAt,
                    records: WatchRegisterLedger.load()
                ))
            }
            guard epoch == decisionEpoch else { return }
            armRegisterRetry(outcome)
            adopt(roster)
            await applyRegistration(report, epoch: epoch)
        case .suppressed(_), .shared(_):
            armRegisterRetry(outcome)
        }
    }

    /// Merge a poll the guard actually ran. A key that succeeded keeps its
    /// events. A key that was cancelled does not erase them and does not
    /// write the outage sentence. A transport failure writes that sentence
    /// only when every key failed and nothing is loaded.
    private func applyPoll(
        _ report: WatchApprovalRoster.PollReport,
        roster: WatchKeyStore.Roster,
        epoch: Int
    ) async {
        let faults = report.failed.map(\.fault)
        let follow = WatchPollPresentation.followUp(
            successfulKeyCount: report.batches.count,
            failed: faults,
            cancelledCount: report.cancelledCount
        )
        // A poll that lost the epoch race belongs to the session Restart
        // already cleared. It must not put rows back or schedule a retry.
        guard epoch == decisionEpoch else { return }
        assign(\.pairingNeeded, false)
        if let next = WatchPollPresentation.replacementItems(
            successfulKeyCount: report.batches.count,
            merged: mergedItems(report, roster: roster)
        ) {
            assign(\.items, next)
        }
        if report.batches.count > 0 {
            assign(\.hasCompletedRefresh, true)
            if let focus = focusedEventId,
               !items.contains(where: { WatchPushPayload.sameEvent($0.eventId, focus) }) {
                focusedEventId = nil
                focusedRecipient = nil
            }
        }
        settleOutcome()
        let cancelledOnly = report.failed.isEmpty && report.cancelledCount > 0 && report.batches.isEmpty
        if cancelledOnly {
            // Stay on the spinner when the wrist has not heard from the
            // bridge yet. All Clear would be a lie, and the outage
            // sentence would be one too: this poll was cancelled.
            if items.isEmpty && faceNotice == nil {
                assign(\.hasLoadedIdentities, false)
            }
        } else {
            recordDiagnostics(report.failed)
            apply(WatchPollPresentation.faceUpdate(
                failed: faults,
                successfulKeyCount: report.batches.count,
                loadedItemCount: items.count
            ))
        }
        await schedule(follow, poll: true)
    }

    /// Events from keys that answered. A key that failed or was cancelled
    /// contributes nothing, so it cannot wipe the other key's grant. The
    /// caller drops this array when no key answered.
    private func mergedItems(
        _ report: WatchApprovalRoster.PollReport,
        roster: WatchKeyStore.Roster
    ) -> [WatchApprovalItem] {
        guard !report.batches.isEmpty else { return [] }
        let now = Date()
        resolved.prune(now: now)
        // Merge after the fetches return so a grant that finished while
        // they were in flight is already in `resolved` and cannot come back.
        let owned = WatchApprovalRoster.merge(report.batches, hiding: resolved, now: now)
        return classify(owned, identities: roster.identities)
            .filter { !resolved.contains($0.eventId, now: now) }
    }

    /// Registration does not own the outage sentence. A blip posting the
    /// token must not cover a grant the poll already loaded. The poll is
    /// what says Grant Proxy could not be reached, and what clears it.
    private func applyRegistration(
        _ report: WatchApprovalRoster.RegistrationReport,
        epoch: Int
    ) async {
        let faults = report.failed.map(\.fault)
        let follow = WatchPollPresentation.followUp(
            successfulKeyCount: report.registeredNpubs.count,
            failed: faults,
            cancelledCount: report.cancelledCount
        )
        guard epoch == decisionEpoch else { return }
        assign(\.pairingNeeded, false)
        let cancelledOnly = report.failed.isEmpty
            && report.cancelledCount > 0
            && report.registeredNpubs.isEmpty
        if !cancelledOnly {
            recordDiagnostics(report.failed)
            apply(registrationFace(report))
        }
        await schedule(follow, poll: false)
    }

    private func registrationFace(
        _ report: WatchApprovalRoster.RegistrationReport
    ) -> WatchFaceUpdate {
        let faults = report.failed.map(\.fault)
        if faults.isEmpty {
            return report.registeredNpubs.isEmpty ? .unchanged : .clear
        }
        let transientOnly = faults.allSatisfy { $0.kind == .transient }
        if transientOnly && report.registeredNpubs.isEmpty {
            return .unchanged
        }
        return WatchPollPresentation.faceUpdate(
            failed: faults,
            successfulKeyCount: report.registeredNpubs.count,
            loadedItemCount: items.count
        )
    }

    private func schedule(_ follow: WatchFollowUp, poll: Bool) async {
        switch follow {
        case .recovered, .terminal:
            if poll {
                await traffic.resetPendingBackoff()
                cancelPollRetry()
            } else {
                await traffic.resetRegisterBackoff()
                cancelRegisterRetry()
            }
        case .retryTransport:
            if poll {
                if let delay = await traffic.notePendingTransportFailure() {
                    schedulePollRetry(after: delay)
                } else {
                    cancelPollRetry()
                }
            } else if let delay = await traffic.noteRegisterTransportFailure() {
                scheduleRegisterRetry(after: delay)
            } else {
                cancelRegisterRetry()
            }
        }
    }

    private func schedulePollRetry(after delay: TimeInterval) {
        let previous = pollRetryTask
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self.refresh()
        }
        pollRetryTask = task
        previous?.cancel()
    }

    private func scheduleRegisterRetry(after delay: TimeInterval) {
        let previous = registerRetryTask
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self.registerStoredToken()
        }
        registerRetryTask = task
        previous?.cancel()
    }

    private func cancelPollRetry() {
        pollRetryTask?.cancel()
        pollRetryTask = nil
    }

    private func cancelRegisterRetry() {
        registerRetryTask?.cancel()
        registerRetryTask = nil
    }

    /// `WatchSessionMemory.cleared`, applied to this process. Keychain,
    /// UserDefaults, and the traffic guard's clocks are not touched.
    private func clearTransientMemory() {
        let cleared = WatchSessionMemory(
            itemCount: items.count,
            faceNotice: faceNotice,
            outcomeNote: outcomeNote,
            submittingEventId: submittingEventId,
            resolvedEventIds: [],
            identityCount: identityCount,
            hasLoadedIdentities: hasLoadedIdentities,
            hasCompletedRefresh: hasCompletedRefresh,
            pairingNeeded: pairingNeeded,
            skippedInvalidCount: skippedInvalidCount,
            decisionEpoch: decisionEpoch
        ).cleared()
        decisionEpoch = cleared.decisionEpoch
        outcomeHold = nil
        resolved = WatchResolvedEvents()
        loggedSkipNote = nil
        skippedInvalidCount = cleared.skippedInvalidCount
        submittingEventId = cleared.submittingEventId
        assign(\.items, [] as [WatchApprovalItem])
        assign(\.outcomeNote, cleared.outcomeNote)
        assign(\.faceNotice, cleared.faceNotice)
        assign(\.identityCount, cleared.identityCount)
        assign(\.pairingNeeded, cleared.pairingNeeded)
        assign(\.hasLoadedIdentities, cleared.hasLoadedIdentities)
        assign(\.hasCompletedRefresh, cleared.hasCompletedRefresh)
        focusedEventId = nil
        focusedRecipient = nil
    }

    private func armPollRetry(_ outcome: WatchCadenceOutcome<WatchApprovalRoster.PollReport>) {
        guard retryWhenSpacingAllows else { return }
        retryWhenSpacingAllows = false
        guard case .retryAfter(let delay) = WatchRestartScheduling.followUp(
            outcome,
            ifSharedWait: WatchTrafficPolicy.standard.minimumPendingInterval
        ) else { return }
        schedulePollRetry(after: delay)
    }

    private func armRegisterRetry(
        _ outcome: WatchCadenceOutcome<WatchApprovalRoster.RegistrationReport>
    ) {
        guard retryRegisterWhenSpacingAllows else { return }
        retryRegisterWhenSpacingAllows = false
        guard case .retryAfter(let delay) = WatchRestartScheduling.followUp(
            outcome,
            ifSharedWait: WatchTrafficPolicy.standard.minimumRegisterInterval
        ) else { return }
        scheduleRegisterRetry(after: delay)
    }

    private func showEmpty(_ roster: WatchKeyStore.Roster) {
        focusedEventId = nil
        focusedRecipient = nil
        skippedInvalidCount = roster.skippedInvalidCount
        if roster.skippedInvalidCount > 0 {
            showUnusableKeys()
        } else {
            showPairing()
        }
    }

    private func adopt(_ roster: WatchKeyStore.Roster) {
        assign(\.hasLoadedIdentities, true)
        assign(\.identityCount, roster.identities.count)
        skippedInvalidCount = roster.skippedInvalidCount
    }

    /// Raw failure strings go to `watchifier.lastError`. They do not choose
    /// the sentence: `WatchPollPresentation` does, so one key's blip cannot
    /// overwrite a grant another key already produced.
    private func recordDiagnostics(_ failures: [WatchApprovalRoster.IdentityFailure]) {
        let raws = failures.map { $0.message.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let skippedNote = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
        logSkippedKeys(skippedNote)
        if raws.isEmpty {
            WatchifierPreferences.setLastError(skippedNote)
            return
        }
        var diagnostic = raws.joined(separator: "\n")
        if let skippedNote {
            diagnostic = skippedNote + "\n" + diagnostic
        }
        WatchifierPreferences.setLastError(diagnostic)
    }

    private func apply(_ update: WatchFaceUpdate) {
        switch update {
        case .unchanged:
            break
        case .clear:
            assign(\.faceNotice, nil as String?)
        case .show(let text):
            assign(\.faceNotice, text as String?)
        }
    }

    private func showUnusableKeys() {
        if !pairingNeeded,
           items.isEmpty,
           identityCount == 0,
           faceNotice == WatchAllowAccessFace.syncKeysOnPhone,
           hasLoadedIdentities {
            let note = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
            logSkippedKeys(note)
            WatchifierPreferences.setLastError(note)
            return
        }
        assign(\.pairingNeeded, false)
        assign(\.items, [] as [WatchApprovalItem])
        assign(\.identityCount, 0)
        clearOutcome()
        assign(\.faceNotice, WatchAllowAccessFace.syncKeysOnPhone as String?)
        assign(\.hasLoadedIdentities, true)
        let note = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
        logSkippedKeys(note)
        WatchifierPreferences.setLastError(note)
    }

    private func showPairing() {
        if pairingNeeded, items.isEmpty, identityCount == 0, faceNotice == nil, hasLoadedIdentities {
            return
        }
        assign(\.pairingNeeded, true)
        assign(\.items, [] as [WatchApprovalItem])
        assign(\.identityCount, 0)
        assign(\.faceNotice, nil as String?)
        clearOutcome()
        assign(\.hasLoadedIdentities, true)
        WatchifierPreferences.setLastError(Self.pairingMessage)
    }

    /// Skip the `@Published` setter when the value is unchanged. The setter
    /// fires even then, and on watchOS that rebuilds the scene, cancels the
    /// in-flight poll, and starts another.
    private func assign<T: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<WatchApprovalCenter, T>,
        _ value: T
    ) {
        guard self[keyPath: keyPath] != value else { return }
        self[keyPath: keyPath] = value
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
        let now = Date()
        let hold = WatchOutcomeHold(text: text, now: now)
        outcomeHold = hold
        assign(\.outcomeNote, text as String?)
        assign(\.faceNotice, nil as String?)
        let epoch = decisionEpoch
        Task { @MainActor in
            while epoch == decisionEpoch, !Task.isCancelled {
                let remaining = outcomeHold?.until.timeIntervalSinceNow ?? 0
                if remaining <= 0 {
                    settleOutcome()
                    return
                }
                try? await Task.sleep(for: .seconds(remaining))
            }
        }
    }

    /// Drop a confirmation immediately. Bumps the epoch so the hold's sleep
    /// cannot write the old sentence back.
    private func clearOutcome() {
        decisionEpoch += 1
        outcomeHold = nil
        assign(\.outcomeNote, nil as String?)
    }

    /// Leave a confirmation that has not finished its hold. Clear it once
    /// `until` has passed so All Clear can show.
    private func settleOutcome(now: Date = Date()) {
        let retained = WatchOutcomeHold.retainedNote(outcomeHold, now: now)
        if retained == nil {
            outcomeHold = nil
        }
        assign(\.outcomeNote, retained)
    }

    private func record(_ error: Error) {
        // A publish cancelled because the view went away is not an outage.
        guard case .cancelled = WatchWireFault.classify(error) else {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let skippedNote = PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
            logSkippedKeys(skippedNote)
            if let skippedNote {
                WatchifierPreferences.setLastError(skippedNote + "\n" + message)
            } else {
                WatchifierPreferences.setLastError(message)
            }
            clearOutcome()
            assign(\.faceNotice, WatchAllowAccessFace.message(forTechnical: message) as String?)
            return
        }
    }
}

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
    /// Present when this wrap is an Agentic Pay `payment_approval`.
    let payment: PaymentApproval.Request?

    var isExpired: Bool { expiresAt <= Date() }
    var isPayment: Bool { payment != nil }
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
///
/// A `dpyc` push is a `WatchPendingFocus` record, written before any of that
/// work. A roster pass that started earlier, or that was suspended, cannot
/// clear it or say All Clear. The focused fetch asks for that one recipient.
@MainActor
final class WatchApprovalCenter: ObservableObject {
    static let shared = WatchApprovalCenter()

    static let pairingMessage = "Open Pricing Studio on your iPhone after Keychain Sharing is on. This Watch can grant proxy once your Patron key is in the shared Keychain group."
    static let offerSeconds: TimeInterval = 2 * 60 * 60
    private static let relayKey = "watchifier.relayURLs"

    @Published private(set) var items: [WatchApprovalItem] = []
    @Published private(set) var pairingNeeded = false
    @Published private(set) var hasLoadedIdentities = false
    /// False until a roster pass that is allowed to speak, or a focused fetch
    /// that got a 200, has heard back. All Clear waits on this, so a
    /// registration that finishes first cannot say the queue is empty.
    /// A pass that started before the push, or that spanned a suspension,
    /// cannot set it.
    @Published private(set) var hasCompletedRefresh = false
    /// The request a `dpyc` push named. Persisted. Restart keeps it while it
    /// is unresolved. Only presented, confirmed gone, expiry, and Grant or
    /// Decline clear it.
    @Published private(set) var pendingFocus: WatchPendingFocus?
    /// Back on a queue of two or more hides the forced detail. The record stays.
    /// A new push turns this on again.
    @Published private(set) var opensPushedRequest = true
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
    private var suspension = WatchSuspensionTracker()
    private var rosterPass: WatchRosterPass?
    private enum PassKind: Equatable {
        case roster
        case focused
    }
    private var passKind: PassKind?
    /// The sleep before the next focused fetch. Distinct from the roster retry.
    private var focusedWait: Task<Void, Never>?
    /// Bumped when a new focused fetch is armed, so a finished wait cannot
    /// clear the one that replaced it.
    private var focusedGeneration = 0
    private var expiryTask: Task<Void, Never>?
    private var goneBrief: Task<Void, Never>?
    /// Keys this process has already fetched in the current roster walk.
    private var rosterCoverage = WatchRosterCoverage()
    /// Full-pass spacing, the decision cooldown, and whether a pass is in flight.
    private var rosterCadence = WatchRosterCadence()
    /// True while this center is inside a roster `runPending`. A second trigger shares.
    private var rosterInFlight = false
    /// True while the recipient `GET /pending` is the call this center is making.
    private var focusFetchActive = false
    /// The roster pass that should stop once the pushed event is on the face.
    private var passHalt = WatchRosterHalt()

    private init() {
        let running = WatchBundleBuild.current()
        buildLine = running.faceLine
        updateClock = WatchUpdateStore.load()
        updateNotice = updateClock.notice
        pendingFocus = WatchPendingFocusStore.load()
        armExpiry()
        if pendingFocus?.state == .confirmedGone {
            armGoneBrief()
        }
    }

    /// Active, inactive, and background. A pass stamped with an older epoch
    /// was suspended and its answer cannot settle the face.
    func noteScenePhase(_ phase: WatchScenePhase) {
        suspension.note(phase)
    }

    func register(deviceToken: Data) async {
        lastDeviceToken = deviceToken
        // Opening a named request owns the wire. Registration runs once that
        // request has a face, from `applyFocus`. A token this process already
        // registered recently is skipped by the ledger.
        if pendingFocus?.defersRegistration == true {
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
        let woke = CourierBridgeWake.isContentFreeWake(userInfo) || userInfo["aps"] != nil
        guard woke || WatchPushPayload.target(in: userInfo) != nil else { return }
        await openFromNotification(target: WatchPushPayload.target(in: userInfo))
    }

    /// A tap, after `dpyc` has already been read off the non-Sendable payload.
    /// Nil is an old server: refresh, and do not pretend a request was named.
    /// The record is written before this awaits. The delegate also writes it
    /// before the hop, and bumps `WatchPassInterrupt` so the resumed roster
    /// pass does not start another identity while this hop is waiting.
    ///
    /// A named recipient is one `GET /pending` for that key. The in-flight
    /// roster pass is cancelled first. It is not resumed, and it is not
    /// reordered in place: that pass already captured its order.
    func openFromNotification(target: WatchPushTarget?) async {
        if let target {
            remember(target, scheduleFetch: false)
        } else {
            adoptStoredFocus()
        }
        switch WatchApprovalTiming.onPushTap(hasRecipient: pendingFocus != nil) {
        case .focusedFetch:
            let roster = WatchKeyStore.loadRoster()
            if roster.identities.isEmpty {
                showEmpty(roster)
            } else {
                await performFocusedFetch(roster: roster, preemptRoster: true, bypassFloor: true)
            }
        case .roster:
            await refresh()
        }
        if pendingFocus?.defersRegistration != true {
            await registerStoredToken()
        }
    }

    /// Drop the forced detail so a queue can show its list again.
    /// The record stays: Back is not "that request is gone".
    func dismissPushFocus() {
        assign(\.opensPushedRequest, false)
    }

    /// Retry on the failed or gone face. A fresh budget, same push.
    func retryFocusedRequest() {
        let keysLoaded = !WatchKeyStore.loadRoster().identities.isEmpty
        assign(\.opensPushedRequest, true)
        applyFocus(WatchPendingFocusMachine.reduce(
            pendingFocus,
            .retry(keysLoaded: keysLoaded),
            now: Date()
        ))
    }

    /// Synchronous. Adopts the record the delegate wrote, then promotes it
    /// once keys are on the wrist. A second delivery of the same id does not
    /// reset the attempt budget.
    ///
    /// `scheduleFetch` is false when the caller is about to preempt the
    /// roster and fetch. Scheduling here would set `focusedWait` and make
    /// that caller return without sending.
    private func remember(_ target: WatchPushTarget, scheduleFetch: Bool) {
        adoptStoredFocus()
        rosterCadence.decidedAt = nil
        let keysLoaded = !WatchKeyStore.loadRoster().identities.isEmpty
        let now = Date()
        assign(\.opensPushedRequest, true)
        applyFocus(
            WatchPendingFocusMachine.reduce(
                pendingFocus,
                .receive(
                    eventId: target.eventId,
                    recipient: target.recipient,
                    at: now,
                    keysLoaded: keysLoaded
                ),
                now: now
            ),
            schedule: scheduleFetch
        )
    }

    /// The leading identity answered. Every wrap that identity returned stays
    /// in the queue, including ones the push did not name. If the named wrap
    /// is in this batch, put it on the face now. This does not mark the
    /// refresh complete: the rest of the roster is still walking, and an
    /// empty answer here is not All Clear.
    func integratePriorityBatch(_ batch: WatchApprovalRoster.Batch, epoch: Int) {
        guard epoch == decisionEpoch, let focus = pendingFocus else { return }
        guard focus.isUnresolved || focus.state == .presented else { return }
        let roster = WatchKeyStore.loadRoster()
        let now = Date()
        resolved.prune(now: now)
        let owned = WatchApprovalRoster.merge([batch], hiding: resolved, now: now)
        let found = classify(owned, identities: roster.identities)
            .filter { !resolved.contains($0.eventId, now: now) }
        if !found.isEmpty {
            mergeLoaded(found)
            assign(\.pairingNeeded, false)
            assign(\.hasLoadedIdentities, true)
        }
        guard found.contains(where: { WatchPushPayload.sameEvent($0.eventId, focus.eventId) }) else { return }
        assign(\.hasCompletedRefresh, true)
        applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .found, now: now))
        if WatchApprovalTiming.stopRosterWhenEventFound {
            passHalt.stop()
        }
    }

    /// Polite poll while Grant Proxy is on screen. The view's `.task` owns
    /// this loop. Wakes and `applicationDidBecomeActive` call `refresh()`
    /// once. Both go through `WatchRosterCadence`, so a tick does not start
    /// a full pass while one is in flight, inside the foreground interval,
    /// or only partway through the roster.
    func maintainWhileActive() async {
        foregroundGeneration += 1
        let generation = foregroundGeneration
        // Poll first. The catalog check is a different host and must not
        // delay Grant Proxy, and `shouldCheck` makes the later passes free.
        await refresh()
        await considerUpdateCheck()
        while !Task.isCancelled, generation == foregroundGeneration {
            let wireFinished = rosterCadence.lastWireFinishedAt
            switch cadenceAction() {
            case .wait(let remaining):
                try? await Task.sleep(for: .seconds(max(remaining, 0.5)))
            case .pausedForApproval:
                try? await Task.sleep(for: .seconds(WatchRosterCadence.fullPassInterval))
            case .shareInFlight:
                try? await Task.sleep(for: .seconds(WatchRosterCadence.burstFloor))
            case .startFullPass, .resumeRemaining:
                await refresh()
                // A suppressed ask did not move the wire. Sleep the floor
                // instead of asking again on the next turn of this loop.
                if rosterCadence.lastWireFinishedAt == wireFinished, !rosterInFlight, !focusFetchActive {
                    try? await Task.sleep(for: .seconds(WatchRosterCadence.burstFloor))
                }
            }
            if Task.isCancelled || generation != foregroundGeneration { return }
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
    /// An unresolved push is kept and the focused fetch is asked again.
    func restart() async {
        guard !isRestarting else { return }
        isRestarting = true
        defer { isRestarting = false }

        let keysLoaded = !WatchKeyStore.loadRoster().identities.isEmpty
        clearTransientMemory()
        assign(\.opensPushedRequest, true)
        retryWhenSpacingAllows = true
        retryRegisterWhenSpacingAllows = true
        approveTask?.cancel()
        approveTask = nil
        approveToken = UUID()
        // The old foreground loop must stop before the new one starts, or
        // both would poll. The new loop starts only after cancel has landed,
        // so its retry is not the one this function then cancels.
        foregroundGeneration += 1
        focusedWait?.cancel()
        focusedWait = nil
        cancelPollRetry()
        cancelRegisterRetry()
        await traffic.cancelInFlight()
        cancelPollRetry()
        cancelRegisterRetry()
        // After the in-flight call is cancelled, so this fetch is not the one
        // cancel just stopped. Unresolved records stay. Presented rows were
        // cleared with the queue, so that request is opened again.
        applyFocus(WatchPendingFocusMachine.reduce(
            pendingFocus,
            .restart(keysLoaded: keysLoaded),
            now: Date()
        ))
        foregroundLoop += 1
        WKApplication.shared().registerForRemoteNotifications()
        if pendingFocus?.defersRegistration != true {
            await registerStoredToken()
        }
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
        if focusFetchActive { return }
        adoptStoredFocus()
        expireFocusIfNeeded()
        let roster = WatchKeyStore.loadRoster()
        guard !roster.identities.isEmpty else {
            retryWhenSpacingAllows = false
            showEmpty(roster)
            return
        }
        if shouldFocusFetch {
            // A retry is already armed. Starting another here would spend an
            // attempt inside the backoff. The armed fetch preempts a roster
            // pass; this one does not start a second.
            guard focusedWait == nil else { return }
            await performFocusedFetch(roster: roster, preemptRoster: true, bypassFloor: false)
            return
        }
        switch cadenceAction() {
        case .startFullPass:
            await performRosterPass(roster: roster, fullReset: true)
        case .resumeRemaining:
            await performRosterPass(roster: roster, fullReset: false)
        case .shareInFlight, .pausedForApproval, .wait:
            return
        }
    }

    @discardableResult
    func approve(_ item: WatchApprovalItem, duration: String? = nil, token: UUID) async -> Bool {
        if item.isPayment {
            return await approvePayment(item, token: token)
        }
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
            resolveFocus(item.eventId)
            rosterCadence.decidedAt = Date()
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
        if item.isPayment {
            beginPaymentDeny(item)
            return
        }
        guard WatchApprovalRoster.declineEnabled(
            submittingEventId: submittingEventId,
            eventId: item.eventId,
            resolved: resolved,
            now: Date()
        ) else { return }
        resolved.insert(item.eventId, now: Date())
        dismiss(item)
        resolveFocus(item.eventId)
        rosterCadence.decidedAt = Date()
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
            guard let unwrapped = try? GiftWrap.unwrap(event, recipientPrivateKeyHex: privateKey(identity)) else { continue }
            switch PaymentApproval.classifyWatch(
                content: unwrapped.rumor.content,
                tags: unwrapped.rumor.tags,
                requestId: unwrapped.rumor.id
            ) {
            case .payment(let request):
                guard seenNonces.insert(request.requestId).inserted else { continue }
                let item = makePaymentItem(
                    wrap: wrap,
                    request: request,
                    sealPubkey: unwrapped.sealPubkey,
                    identity: identity
                )
                rememberRelay(item.pinnedRelay)
                found.append(item)
            case .grantProxy:
                guard let challenge = ProofApprovalService.classify(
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
            case .invalid:
                continue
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
            requestId: challenge.payload.requestId,
            payment: nil
        )
    }

    private func makePaymentItem(
        wrap: WatchifierWrappedEvent,
        request: PaymentApproval.Request,
        sealPubkey: String,
        identity: WatchKeyStore.Identity
    ) -> WatchApprovalItem {
        let origin = request.originMcp.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = request.description.isEmpty ? request.agentNote : request.description
        return WatchApprovalItem(
            id: request.requestId,
            operatorName: origin.isEmpty ? "Agentic Pay" : origin,
            reason: note,
            duration: "",
            durationOptions: [],
            durationTitle: "",
            nonce: request.requestId,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(request.expiresAt)),
            trustHeadline: "",
            signerNpub: identity.npub,
            ownerNpub: identity.npub,
            replyToHex: sealPubkey,
            pinnedRelay: publishRelay(),
            replyContent: "",
            replyTags: PaymentApproval.replyTags(requestId: request.requestId, rumorId: wrap.id),
            eventId: wrap.id,
            requestId: request.requestId,
            payment: request
        )
    }

    private func publishRelay() -> URL {
        if let cached = cachedRelays().first { return cached }
        return URL(string: RelayRegistry.defaultRelay)!
    }

    private func approvePayment(_ item: WatchApprovalItem, token: UUID) async -> Bool {
        guard let request = item.payment else { return false }
        guard !item.isExpired else {
            await publishPaymentReply(item, decision: .expired, error: "expired")
            noteDecision(WatchAllowAccessFace.paymentExpired)
            return false
        }
        guard WatchApprovalRoster.approveEnabled(
            isExpired: item.isExpired,
            submittingEventId: submittingEventId,
            eventId: item.eventId,
            resolved: resolved,
            now: Date()
        ) else { return false }
        guard let identity = WatchKeyStore.identity(npub: item.ownerNpub) else {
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
            if request.dryRun {
                try await publishPaymentReplyThrowing(item, identity: identity, decision: .approved)
                guard epoch == decisionEpoch, !Task.isCancelled else { return false }
                finishPayment(item, note: WatchAllowAccessFace.paymentApproved)
            } else {
                let consent = PaymentApproval.consent(from: request, operatorPubkeyHex: item.replyToHex)
                try await publishConsentThrowing(consent, item: item, identity: identity)
                guard epoch == decisionEpoch, !Task.isCancelled else { return false }
                finishPayment(item, note: WatchAllowAccessFace.payingOnPhone)
            }
            return true
        } catch {
            guard epoch == decisionEpoch else { return false }
            record(error)
            return false
        }
    }

    private func beginPaymentDeny(_ item: WatchApprovalItem) {
        approveTask?.cancel()
        let token = UUID()
        approveToken = token
        approveTask = Task { @MainActor in
            _ = await self.denyPayment(item, token: token)
        }
    }

    private func denyPayment(_ item: WatchApprovalItem, token: UUID) async -> Bool {
        guard item.isPayment else { return false }
        guard WatchApprovalRoster.declineEnabled(
            submittingEventId: submittingEventId,
            eventId: item.eventId,
            resolved: resolved,
            now: Date()
        ) else { return false }
        guard let identity = WatchKeyStore.identity(npub: item.ownerNpub) else {
            showPairing()
            return false
        }
        submittingEventId = item.eventId
        defer {
            if approveToken == token, submittingEventId == item.eventId {
                submittingEventId = nil
            }
        }
        let decision: PaymentApproval.Decision = item.isExpired ? .expired : .denied
        do {
            try await publishPaymentReplyThrowing(
                item,
                identity: identity,
                decision: decision,
                error: decision == .expired ? "expired" : nil
            )
            finishPayment(
                item,
                note: decision == .expired
                    ? WatchAllowAccessFace.paymentExpired
                    : WatchAllowAccessFace.declined
            )
            return true
        } catch {
            record(error)
            return false
        }
    }

    private func finishPayment(_ item: WatchApprovalItem, note: String) {
        resolved.insert(item.eventId, now: Date())
        dismiss(item)
        resolveFocus(item.eventId)
        rosterCadence.decidedAt = Date()
        noteDecision(note)
        WatchifierPreferences.setLastError(nil)
        rememberRelay(item.pinnedRelay)
    }

    private func publishPaymentReply(
        _ item: WatchApprovalItem,
        decision: PaymentApproval.Decision,
        error: String?
    ) async {
        guard let identity = WatchKeyStore.identity(npub: item.ownerNpub) else { return }
        try? await publishPaymentReplyThrowing(item, identity: identity, decision: decision, error: error)
        finishPayment(item, note: WatchAllowAccessFace.paymentExpired)
    }

    private func publishPaymentReplyThrowing(
        _ item: WatchApprovalItem,
        identity: WatchKeyStore.Identity,
        decision: PaymentApproval.Decision,
        error: String? = nil
    ) async throws {
        let request = item.payment
        let content = PaymentApproval.encodeResponse(
            requestId: item.requestId,
            decision: decision,
            paymentHash: request?.dryRun == true ? "" : (request?.paymentHash ?? ""),
            error: error
        )
        let wrap = try WatchReplySigner.giftWrap(
            replyContent: content,
            replyTags: PaymentApproval.replyTags(requestId: item.requestId, rumorId: item.requestId),
            replyToHex: item.replyToHex,
            identity: identity
        )
        try await publishWrap(wrap, item: item, identity: identity)
    }

    private func publishConsentThrowing(
        _ consent: PaymentApproval.Consent,
        item: WatchApprovalItem,
        identity: WatchKeyStore.Identity
    ) async throws {
        let wrap = try WatchReplySigner.giftWrap(
            replyContent: PaymentApproval.encodeConsent(consent),
            replyTags: PaymentApproval.consentTags(requestId: consent.requestId),
            replyToHex: identity.publicKeyHex,
            identity: identity
        )
        try await publishWrap(wrap, item: item, identity: identity)
    }

    private func publishWrap(
        _ wrap: NostrEvent,
        item: WatchApprovalItem,
        identity: WatchKeyStore.Identity
    ) async throws {
        let signed = try WatchReplySigner.json(wrap)
        let publisher = client(for: identity)
        _ = try await traffic.runExclusive {
            try await publisher.publish(
                signedEventJSON: signed,
                relayURL: item.pinnedRelay,
                resolveEventId: item.eventId
            )
        }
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
        let cached = (UserDefaults.standard.stringArray(forKey: Self.relayKey) ?? []).compactMap(URL.init(string:))
        if cached.isEmpty, let fallback = URL(string: RelayRegistry.defaultRelay) {
            return [fallback]
        }
        return cached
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
        adoptStoredFocus()
        let effect = WatchRosterPassAdmission.effect(
            pass: rosterPass,
            focus: pendingFocus,
            currentSuspensionEpoch: suspension.value,
            now: Date()
        )
        // A pass that started before the push, or that was suspended, still
        // holds the answer it fetched then. It must not settle, clear the
        // record, or become All Clear. The focused fetch owns that request.
        guard effect.maySetCompletedRefresh else {
            if shouldFocusFetch, focusedWait == nil, !focusFetchActive {
                scheduleFocusedFetch(after: 0)
            }
            return
        }
        assign(\.pairingNeeded, false)
        // A pass that stopped early must not replace the queue with the keys
        // it happened to finish. The pushed rows were already inserted.
        // A resume that skipped a covered key keeps that key's wraps.
        let incoming = mergedItems(report, roster: roster)
        if rosterCoverage.isComplete, WatchPollPresentation.replacementItems(
            successfulKeyCount: report.batches.count,
            merged: incoming
        ) != nil {
            let fetched = Set(report.batches.map(\.ownerNpub))
            let next = WatchPendingQueue.applyingPoll(
                existing: items,
                fetchedOwners: fetched,
                incoming: incoming,
                ownerNpub: { $0.ownerNpub },
                eventId: { $0.eventId },
                hiding: resolved,
                now: Date()
            ).sorted { $0.expiresAt < $1.expiresAt }
            assign(\.items, next)
        }
        if report.batches.count > 0 {
            if rosterCoverage.isComplete {
                assign(\.hasCompletedRefresh, true)
            }
            if let focus = pendingFocus, focus.isUnresolved || focus.state == .presented {
                let named = report.batches.contains { batch in
                    batch.events.contains { WatchPushPayload.sameEvent($0.id, focus.eventId) }
                }
                if items.contains(where: { WatchPushPayload.sameEvent($0.eventId, focus.eventId) }) {
                    applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .found, now: Date()))
                } else if named, focus.isUnresolved {
                    // The wrap was in the 200 and did not become a row.
                    applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .decryptFailed, now: Date()))
                } else if shouldFocusFetch, focusedWait == nil, !focusFetchActive {
                    // This pass was allowed to settle and still did not hold
                    // the named request. Ask that identity on its own.
                    scheduleFocusedFetch(after: 0)
                }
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
        if approvalIsOnScreen || focusFetchActive || shouldFocusFetch {
            cancelPollRetry()
        } else {
            await schedule(follow, poll: true)
        }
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
        // `pendingFocus` is not session memory. Restart keeps an unresolved
        // record and asks for it again. The roster walk starts over: Restart
        // is a fresh ask, not a resume of the pass it just cancelled.
        rosterCadence.decidedAt = nil
        rosterCadence.lastFullPassFinishedAt = nil
        rosterCadence.lastWireFinishedAt = nil
        rosterCoverage = WatchRosterCoverage()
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

    /// `GET /pending` for identities this walk has not fetched yet.
    ///
    /// `fullReset` starts at the top. A resume passes `covered` through so
    /// the interrupted key is next and keys already fetched are not repeated.
    /// The stamp is taken when the guard actually starts the pass.
    private func performRosterPass(roster: WatchKeyStore.Roster, fullReset: Bool) async {
        if rosterInFlight || focusFetchActive { return }
        rosterInFlight = true
        defer { rosterInFlight = false }
        let bridges = bridges(for: roster.identities)
        let order = roster.identities.map(\.npub)
        let epoch = decisionEpoch
        let halt = WatchRosterHalt()
        let outcome = await traffic.runPending {
            if Task.isCancelled {
                return WatchApprovalRoster.PollReport(batches: [], failed: [], cancelledCount: 1)
            }
            let covered: Set<String> = await MainActor.run {
                WatchApprovalCenter.shared.beginRosterWalk(fullReset: fullReset, order: order, halt: halt)
            }
            return await WatchApprovalRoster.poll(bridges, covered: covered, halt: halt, onBatch: { batch in
                await MainActor.run {
                    WatchApprovalCenter.shared.noteCovered(batch.ownerNpub)
                    WatchApprovalCenter.shared.integratePriorityBatch(batch, epoch: epoch)
                }
            })
        }
        // Joiners and calls inside the floor must not publish. Publishing
        // the same screen again is what made watchOS resign active and
        // start the next poll. A poll that started before Restart lost the
        // epoch race and must not publish either. A `.shared` roster answer
        // is not the focused fetch: that path pre-empts instead of re-arming.
        switch outcome {
        case .performed(let report):
            noteWireFinished()
            guard epoch == decisionEpoch else { return }
            armPollRetry(outcome)
            adopt(roster)
            await applyPoll(report, roster: roster, epoch: epoch)
        case .suppressed(let retryAfter):
            if shouldFocusFetch, !focusFetchActive {
                scheduleFocusedFetch(after: retryAfter)
            } else if !rosterCoverage.isComplete, !shouldFocusFetch, !approvalIsOnScreen {
                schedulePollRetry(after: retryAfter)
            }
            armPollRetry(outcome)
        case .shared:
            if shouldFocusFetch, passKind != .focused, focusedWait == nil, !focusFetchActive {
                scheduleFocusedFetch(after: 0)
            }
            armPollRetry(outcome)
        }
    }

    /// One identity: the push's recipient. `.shared` and `.suppressed` do not
    /// count as an attempt and do not read the roster pass's answer.
    ///
    /// `preemptRoster` cancels the pass watchOS resumed. `bypassFloor` is the
    /// tap: that one GET is not held for the anti-burst gap the cancelled
    /// pass just recorded. The fetch does not honor `WatchPassInterrupt`,
    /// because the tap bumped it to stop the roster.
    private func performFocusedFetch(
        roster: WatchKeyStore.Roster,
        preemptRoster: Bool,
        bypassFloor: Bool
    ) async {
        guard !focusFetchActive else { return }
        focusFetchActive = true
        defer { focusFetchActive = false }
        let epoch = decisionEpoch
        if pendingFocus?.state == .awaitingKeys {
            applyFocus(
                WatchPendingFocusMachine.reduce(pendingFocus, .keysLoaded, now: Date()),
                schedule: false
            )
        } else if pendingFocus?.state == .presented {
            let showing = pendingFocus.map { focus in
                items.contains { WatchPushPayload.sameEvent($0.eventId, focus.eventId) }
            } ?? false
            // The row is gone. This fetch opens that same request again.
            // A row that is already on screen is the decision; do not fetch it again.
            if !showing {
                applyFocus(
                    WatchPendingFocusMachine.reduce(pendingFocus, .restart(keysLoaded: true), now: Date()),
                    schedule: false
                )
            }
        }
        guard shouldFocusFetch, epoch == decisionEpoch else { return }
        guard let focus = pendingFocus else { return }
        let refs = roster.identities.map {
            WatchIdentityRef(npub: $0.npub, publicKeyHex: $0.publicKeyHex)
        }
        guard let npub = WatchRecipientMatch.npub(matching: focus.recipient, in: refs),
              let identity = roster.identities.first(where: { $0.npub == npub }) else {
            applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .keysMissing, now: Date()))
            return
        }
        if !rosterCoverage.order.contains(npub) {
            rosterCoverage.rebase(order: roster.identities.map(\.npub))
        }
        let bridges = bridges(for: [identity])
        let outcome = await traffic.runPending(preemptRoster: preemptRoster, bypassFloor: bypassFloor) {
            let startedAt = Date()
            await MainActor.run {
                WatchApprovalCenter.shared.notePass(startedAt: startedAt, kind: .focused)
            }
            return await WatchApprovalRoster.poll(bridges, honorsInterrupt: false, onBatch: { batch in
                await MainActor.run {
                    WatchApprovalCenter.shared.noteCovered(batch.ownerNpub)
                    WatchApprovalCenter.shared.integratePriorityBatch(batch, epoch: epoch)
                }
            })
        }
        // Restart bumps `decisionEpoch` and is how a cancelled fetch is dropped.
        // A view rebuild also cancels this task; the report is still the answer
        // to the fetch that already ran, so cancellation alone is not a miss.
        guard epoch == decisionEpoch else { return }
        let leaderWasFocused = passKind == .focused
        switch WatchFocusedFetchDisposition.disposition(
            outcome,
            leaderWasFocused: leaderWasFocused,
            sharedWait: CourierBridgeDoctrine.minimumPendingSpacing
        ) {
        case .apply:
            if case .performed(let report) = outcome {
                noteWireFinished()
                handleFocused(report, roster: roster, epoch: epoch)
            }
        case .rearm(let delay):
            scheduleFocusedFetch(after: delay)
        case .ignore:
            break
        }
    }

    private func handleFocused(
        _ report: WatchApprovalRoster.PollReport,
        roster: WatchKeyStore.Roster,
        epoch: Int
    ) {
        guard epoch == decisionEpoch else { return }
        guard let focus = pendingFocus else { return }
        // No batch and no fault means the call was cancelled, or it never
        // started. That is not an attempt.
        if report.batches.isEmpty && report.failed.isEmpty {
            applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .cancelled, now: Date()))
            return
        }
        if report.batches.isEmpty {
            recordDiagnostics(report.failed)
            applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .transportFailed, now: Date()))
            return
        }
        adopt(roster)
        assign(\.hasCompletedRefresh, true)
        assign(\.pairingNeeded, false)
        assign(\.faceNotice, nil as String?)
        let now = Date()
        resolved.prune(now: now)
        let owned = WatchApprovalRoster.merge(report.batches, hiding: resolved, now: now)
        let found = classify(owned, identities: roster.identities)
            .filter { !resolved.contains($0.eventId, now: now) }
        // The named wrap is what the tap opens. Every other wrap this
        // recipient still has pending stays in the queue.
        if !found.isEmpty {
            mergeLoaded(found)
        }
        if resolved.contains(focus.eventId, now: now) {
            resolveFocus(focus.eventId)
            return
        }
        let hasEvent = report.batches.contains { batch in
            batch.events.contains { WatchPushPayload.sameEvent($0.id, focus.eventId) }
        }
        if !hasEvent {
            applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .absent, now: now))
            return
        }
        if !found.contains(where: { WatchPushPayload.sameEvent($0.eventId, focus.eventId) }) {
            applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .decryptFailed, now: now))
            return
        }
        applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .found, now: now))
    }

    /// Add newly classified wraps without dropping ones already loaded.
    private func mergeLoaded(_ incoming: [WatchApprovalItem]) {
        let next = WatchPendingQueue.merging(
            existing: items,
            incoming: incoming,
            eventId: { $0.eventId },
            hiding: resolved,
            now: Date()
        ).sorted { $0.expiresAt < $1.expiresAt }
        assign(\.items, next)
    }

    private var shouldFocusFetch: Bool {
        guard let focus = pendingFocus, !focus.expired(at: Date()) else { return false }
        switch focus.state {
        case .awaitingKeys, .fetching:
            return true
        case .presented:
            return !items.contains { WatchPushPayload.sameEvent($0.eventId, focus.eventId) }
        case .idle, .confirmedGone, .failed:
            return false
        }
    }

    private func cadenceAction(now: Date = Date()) -> WatchRosterAction {
        rosterCadence.inFlight = rosterInFlight || focusFetchActive
        rosterCadence.coverageComplete = rosterCoverage.isComplete
        rosterCadence.approvalOnScreen = approvalIsOnScreen
        return rosterCadence.action(now: now)
    }

    /// The decision is on screen. One pending request is that screen. A queue
    /// shows it only while the push is still open.
    private var approvalIsOnScreen: Bool {
        guard let focus = pendingFocus, focus.state == .presented else { return false }
        guard items.contains(where: { WatchPushPayload.sameEvent($0.eventId, focus.eventId) }) else { return false }
        if items.count >= 2 { return opensPushedRequest }
        return true
    }

    private func beginRosterWalk(fullReset: Bool, order: [String], halt: WatchRosterHalt) -> Set<String> {
        notePass(startedAt: Date(), kind: .roster)
        passHalt = halt
        if fullReset {
            rosterCoverage.reset(order: order)
        } else {
            rosterCoverage.rebase(order: order)
        }
        return rosterCoverage.covered
    }

    private func noteCovered(_ npub: String) {
        rosterCoverage.noteCovered(npub)
    }

    private func noteWireFinished() {
        let now = Date()
        rosterCadence.lastWireFinishedAt = now
        if rosterCoverage.isComplete {
            rosterCadence.lastFullPassFinishedAt = now
        }
    }

    private func notePass(startedAt: Date, kind: PassKind) {
        rosterPass = WatchRosterPass(startedAt: startedAt, suspensionEpoch: suspension.value)
        passKind = kind
    }

    private func adoptStoredFocus() {
        let stored = WatchPendingFocusStore.load()
        guard stored != pendingFocus else { return }
        pendingFocus = stored
    }

    private func expireFocusIfNeeded() {
        guard let focus = pendingFocus, focus.expired(at: Date()) else { return }
        applyFocus(WatchPendingFocusMachine.reduce(focus, .tick(Date()), now: Date()))
    }

    private func resolveFocus(_ eventId: String) {
        applyFocus(WatchPendingFocusMachine.reduce(
            pendingFocus,
            .resolved(eventId: eventId),
            now: Date()
        ))
    }

    /// `schedule` is false when the caller is about to run the fetch itself,
    /// so a promotion does not start a second one.
    private func applyFocus(_ transition: WatchPendingFocusTransition, schedule: Bool = true) {
        let previous = pendingFocus
        let next = transition.record
        if previous?.state != next?.state {
            let label = next.map { String(describing: $0.state) } ?? "idle"
            watchApprovalLogger.notice("Pending focus \(label, privacy: .public)")
        }
        let wasDeferring = previous?.defersRegistration == true
        if previous != next {
            pendingFocus = next
            WatchPendingFocusStore.save(next)
        }
        if schedule {
            switch transition.command {
            case .fetchNow:
                scheduleFocusedFetch(after: 0)
            case .fetchAfter(let delay):
                scheduleFocusedFetch(after: delay)
            case nil:
                if next?.isUnresolved != true {
                    focusedWait?.cancel()
                    focusedWait = nil
                }
            }
        }
        if next?.state == .confirmedGone, previous?.state != .confirmedGone {
            armGoneBrief()
        } else if next?.state != .confirmedGone {
            goneBrief?.cancel()
            goneBrief = nil
        }
        if next?.receivedAt != previous?.receivedAt || next == nil || expiryTask == nil {
            armExpiry()
        }
        if wasDeferring, let next, !next.defersRegistration {
            Task { await self.registerStoredToken() }
        }
    }

    private func scheduleFocusedFetch(after delay: TimeInterval) {
        focusedWait?.cancel()
        focusedGeneration += 1
        let generation = focusedGeneration
        focusedWait = Task { @MainActor in
            defer {
                if self.focusedGeneration == generation {
                    self.focusedWait = nil
                }
            }
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, self.focusedGeneration == generation else { return }
            let roster = WatchKeyStore.loadRoster()
            guard !roster.identities.isEmpty else {
                self.showEmpty(roster)
                return
            }
            await self.performFocusedFetch(
                roster: roster,
                preemptRoster: true,
                bypassFloor: delay == 0
            )
        }
    }

    private func armExpiry() {
        expiryTask?.cancel()
        guard let record = pendingFocus else {
            expiryTask = nil
            return
        }
        let remaining = record.receivedAt.addingTimeInterval(WatchifierPending.ttl).timeIntervalSinceNow
        guard remaining > 0 else {
            expiryTask = nil
            applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .tick(Date()), now: Date()))
            return
        }
        expiryTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self.applyFocus(WatchPendingFocusMachine.reduce(self.pendingFocus, .tick(Date()), now: Date()))
        }
    }

    private func armGoneBrief() {
        goneBrief?.cancel()
        goneBrief = Task { @MainActor in
            try? await Task.sleep(for: .seconds(WatchPendingFocusTiming.confirmedGoneHold))
            guard !Task.isCancelled else { return }
            guard self.pendingFocus?.state == .confirmedGone else { return }
            self.applyFocus(WatchPendingFocusMachine.reduce(self.pendingFocus, .briefElapsed, now: Date()))
        }
    }

    private func showEmpty(_ roster: WatchKeyStore.Roster) {
        applyFocus(WatchPendingFocusMachine.reduce(pendingFocus, .keysMissing, now: Date()))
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

import DPYCAuthKit
import SwiftUI
import PricingStudioCore

/// Parameters for initiating a Secure Courier flow.
///
/// `operatorName` / `operatorNpub` describe the service whose vault RECEIVES the
/// secrets — the one that owns `endpointURL`. Callers must not pass some other
/// service here: an Operator topping up at its Authority holds its credits in one
/// place and its credentials in another, and only the second is this flow's subject.
struct CourierParams {
    let operatorName: String
    let operatorNpub: String
    let endpointURL: URL
    let credentialService: String
    /// Humanized field labels that will appear in the courier template.
    /// Named `missingSecrets` for history; in rotate mode these are the
    /// ticked configured secrets, not necessarily missing ones.
    let missingSecrets: [String]
    var greeting: String = ""
    var senderNpub: String = ""  // non-empty for patron context
    var senderName: String = ""  // display name for senderNpub, when set
    /// Deliver (establish missing) vs Rotate (overwrite a chosen subset).
    /// Drives courier-card copy so rotate never says "fill all fields".
    var mode: OperatorSecretRotation.Mode = .deliver

    /// The mailbox the courier's DM lands in, and therefore the conversation the
    /// human must open to reply. The courier addresses whoever is DELIVERING the
    /// secrets — a patron in patron context, the operator itself otherwise.
    var mailboxNpub: String { senderNpub.isEmpty ? operatorNpub : senderNpub }

    /// What to call that mailbox on screen. Never the receiving service's name:
    /// telling someone to open the wrong conversation is how a delivered DM reads
    /// as one that never arrived.
    var mailboxName: String { senderName.isEmpty ? operatorName : senderName }
}

/// Floating card for the Secure Courier flow — stays on screen while
/// the user navigates to Messages and back.
///
/// When used from the patron context, set `senderNpub` to the patron's npub.
/// Auth and DM sender will use that identity instead of `operatorNpub`.
struct SecureCourierCard: View {
    let operatorName: String
    let operatorNpub: String
    let endpointURL: URL
    let credentialService: String
    let missingSecrets: [String]
    var greeting: String = ""
    var senderNpub: String = ""  // defaults to operatorNpub when empty
    var senderName: String = ""  // display name for senderNpub, when set
    var mode: OperatorSecretRotation.Mode = .deliver
    var onOpenMessages: (() -> Void)?  // optional: switch to Messages tab
    /// Fired once when the wheel reports the secrets were stored, so
    /// Authority panes can skip hourly caches and show the new vault.
    var onReceived: (() -> Void)?
    var onDismiss: () -> Void

    /// The npub to use for auth and as the DM sender identity. Also the mailbox
    /// the courier's DM lands in — so it is what the human must be pointed at.
    private var effectiveSender: String { senderNpub.isEmpty ? operatorNpub : senderNpub }

    /// What to call that mailbox on screen.
    private var effectiveSenderName: String { senderName.isEmpty ? operatorName : senderName }

    @State private var phase: Phase = .explain
    @State private var currentNonce: String = ""
    /// The per-conversation rendezvous relay the wheel committed when it
    /// published this challenge. The responder MUST reply on this relay
    /// so the courier's listener finds the DM. Populated from the
    /// open_channel response.
    @State private var currentRendezvousRelay: String = ""
    @State private var expanded = true
    @State private var dragOffset: CGSize = .zero
    @State private var savedOffset: CGSize = .zero
    @State private var showDismissConfirm = false
    @State private var collectStatus = ""
    /// Structured `error_code` from the last Channel Failed, when the operator
    /// sent one. Busy is not a reachability fault.
    @State private var failureCode: String = ""
    /// True when Begin/Retry recovered an already-open channel instead of
    /// opening a new one. Drives the ready-card resume copy.
    @State private var resumingOpenChannel = false

    enum Phase: Equatable {
        case explain
        case calling
        case ready(nonce: String)
        case collecting
        case received(String)
        case collectFailed(nonce: String, error: String)
        case failed(String)

        static func == (lhs: Phase, rhs: Phase) -> Bool {
            switch (lhs, rhs) {
            case (.explain, .explain), (.calling, .calling), (.collecting, .collecting): return true
            case (.ready(let a), .ready(let b)): return a == b
            case (.received(let a), .received(let b)): return a == b
            case (.failed(let a), .failed(let b)): return a == b
            case (.collectFailed(let ap, let ae), .collectFailed(let bp, let be)): return ap == bp && ae == be
            default: return false
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if expanded {
                Divider()
                ScrollView {
                    phaseContent
                        .padding(12)
                }
                .frame(maxHeight: 300)
            }
        }
        // No auto-collect on foreground re-entry. The human may still be
        // composing their reply in the Nostr client. Each collect call
        // destructively drains the relay — wait for "Collect Reply" tap.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary, lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .offset(x: savedOffset.width + dragOffset.width,
                y: savedOffset.height + dragOffset.height)
        .gesture(
            DragGesture()
                .onChanged { value in
                    dragOffset = value.translation
                }
                .onEnded { value in
                    let newY = savedOffset.height + value.translation.height
                    savedOffset = CGSize(
                        width: savedOffset.width + value.translation.width,
                        // Clamp: don't let the card go above its origin
                        height: max(0, newY)
                    )
                    dragOffset = .zero
                }
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: phaseIcon)
                .foregroundStyle(phaseColor)
                .font(.subheadline)

            Text(phaseTitle)
                .font(.subheadline.bold())
                .lineLimit(1)

            Spacer()

            Button {
                withAnimation { expanded.toggle() }
            } label: {
                Image(systemName: expanded ? "chevron.down" : "chevron.up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Button {
                if isActivePhase {
                    showDismissConfirm = true
                } else {
                    onDismiss()
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(isActivePhase ? .tertiary : .secondary)
            }
            .buttonStyle(.plain)
            .confirmationDialog(
                "Secure Courier is in progress",
                isPresented: $showDismissConfirm,
                titleVisibility: .visible
            ) {
                Button("Abandon Courier Flow", role: .destructive) {
                    onDismiss()
                }
                Button("Continue", role: .cancel) {}
            } message: {
                Text("Closing now will lose your courier channel. You would need to start the credential exchange over.")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { expanded.toggle() } }
    }

    /// True when the courier protocol is mid-flight — dismissing would lose state.
    private var isActivePhase: Bool {
        switch phase {
        case .calling, .ready, .collecting, .collectFailed: return true
        case .explain, .received, .failed: return false
        }
    }

    private var phaseIcon: String {
        switch phase {
        case .explain: return "lock.shield.fill"
        case .calling: return "antenna.radiowaves.left.and.right"
        case .ready: return "checkmark.shield.fill"
        case .collecting: return "envelope.open.fill"
        case .received: return "checkmark.seal.fill"
        case .collectFailed: return "envelope.badge.shield.half.filled.fill"
        case .failed: return "xmark.shield.fill"
        }
    }

    private var phaseColor: Color {
        switch phase {
        case .explain, .calling: return .orange
        case .ready: return .green
        case .collecting: return .green
        case .received: return .green
        case .collectFailed: return .orange
        case .failed: return .red
        }
    }

    private var phaseTitle: String {
        switch phase {
        case .explain: return "Secure Courier — \(operatorName)"
        case .calling: return "Contacting \(operatorName)..."
        case .ready:
            return resumingOpenChannel
                ? CourierChannelResume.resumeReadyTitle
                : "Channel Open — Reply via DM"
        case .collecting: return "Collecting Credentials..."
        case .received: return "Credentials Sent."
        case .collectFailed: return "Reply Not Found"
        case .failed: return "Channel Failed"
        }
    }

    // MARK: - Phase Content

    @ViewBuilder
    private var phaseContent: some View {
        switch phase {
        case .explain:
            explainContent
        case .calling:
            callingContent
        case .ready(let nonce):
            readyContent(nonce: nonce)
        case .collecting:
            collectingContent
        case .received(let message):
            receivedContent(message: message)
        case .collectFailed(let nonce, let error):
            collectFailedContent(nonce: nonce, error: error)
        case .failed(let error):
            failedContent(error: error, code: failureCode)
        }
    }

    private var explainContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !greeting.isEmpty {
                Text(greeting)
                    .font(.caption)
                    .foregroundStyle(.primary)
            } else {
                // LocalizedStringKey so **operator** markdown still renders.
                Text(LocalizedStringKey(OperatorSecretRotation.explainCopy(mode: mode, operatorName: operatorName)))
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            ForEach(missingSecrets, id: \.self) { secret in
                HStack(spacing: 4) {
                    Image(systemName: "key.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(secret)
                        .font(.caption2.monospaced())
                }
            }

            Text(mode == .rotate
                 ? "When you tap Begin, a Secure Courier message will arrive in your Nostr DMs with only these fields. Fill them in and reply — omitted fields keep their current vaulted values."
                 : "When you tap Begin, a Secure Courier message will arrive in your Nostr DMs with these fields. Fill them in and reply to securely configure **\(operatorName)**.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button {
                    resumingOpenChannel = false
                    phase = .calling
                    Task { await beginCourierFlow() }
                } label: {
                    Label("Begin", systemImage: "paperplane.fill")
                        .font(.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.orange)
            }
        }
    }

    private var callingContent: some View {
        VStack(spacing: 12) {
            Text("Asking the operator to send a credential form...")
                .font(.caption)
                .foregroundStyle(.secondary)

            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .stroke(.orange.opacity(0.3), lineWidth: 1.5)
                        .frame(width: CGFloat(40 + i * 16), height: CGFloat(40 + i * 16))
                        .scaleEffect(phase == .calling ? 1.1 : 1.0)
                        .opacity(phase == .calling ? 0.6 : 0.3)
                        .animation(
                            .easeInOut(duration: 1.5)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i) * 0.3),
                            value: phase
                        )
                }
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
            }
            .frame(height: 80)

            ProgressView().controlSize(.small)
        }
    }

    private func readyContent(nonce: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if resumingOpenChannel {
                Text(CourierChannelResume.resumeReadyCopy)
                    .font(.caption)
                    .foregroundStyle(.primary)
            } else {
                Text("Open Messages for **\(effectiveSenderName)** and reply to the secure courier form.")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            // Which conversation to open — the mailbox the DM was addressed to,
            // which is not the service receiving the secrets when those differ.
            Text(String(effectiveSender.prefix(24)) + "...")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)

            HStack(spacing: 6) {
                Text("Verify phrase:")
                    .font(.caption2)
                    .foregroundStyle(.primary)
                Text("\"\(nonce)\"")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
            }
            .padding(8)
            .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))

            if !currentRendezvousRelay.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reply via this relay:")
                        .font(.caption2)
                        .foregroundStyle(.primary)
                    Button {
                        UIPasteboard.general.string = currentRendezvousRelay
                    } label: {
                        HStack(spacing: 4) {
                            Text(currentRendezvousRelay)
                                .font(.caption2.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "doc.on.doc")
                                .font(.caption2)
                        }
                        .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                    Text("The courier listens here. Make sure your Nostr client publishes to this relay or your reply will be missed.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }

            Text(OperatorSecretRotation.readyCopy(mode: mode))
                .font(.caption2)
                .foregroundStyle(.secondary)

            courierActionRow(
                leading: onOpenMessages.map { open in
                    CourierAction(
                        title: "Open Messages",
                        systemImage: "message.fill",
                        tint: .blue,
                        action: open
                    )
                },
                trailing: CourierAction(
                    title: "Collect Reply",
                    systemImage: "envelope.open.fill",
                    tint: .green,
                    action: {
                        phase = .collecting
                        Task { await collectCredentials() }
                    }
                )
            )
        }
    }

    private var collectingContent: some View {
        VStack(spacing: 12) {
            Text("Telling the operator to pick up your encrypted reply...")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !collectStatus.isEmpty {
                Text(collectStatus)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .stroke(.green.opacity(0.3), lineWidth: 1.5)
                        .frame(width: CGFloat(40 + i * 16), height: CGFloat(40 + i * 16))
                        .scaleEffect(phase == .collecting ? 1.1 : 1.0)
                        .opacity(phase == .collecting ? 0.6 : 0.3)
                        .animation(
                            .easeInOut(duration: 1.5)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i) * 0.3),
                            value: phase
                        )
                }
                Image(systemName: "envelope.open.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
            }
            .frame(height: 80)

            ProgressView().controlSize(.small)
        }
    }

    private func receivedContent(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Secrets received and stored.", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)

            Text("The operator is now configured.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if !message.isEmpty {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            HStack {
                Spacer()
                Button("Done") { onDismiss() }
                    .font(.caption)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    private func collectFailedContent(nonce: String, error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reply not found yet.")
                .font(.caption)
                .foregroundStyle(.orange)

            // Surface the ACTUAL failure when it isn't a plain not-found — a
            // connection/proof error shouldn't masquerade as "reply not found".
            if !error.isEmpty && !error.lowercased().contains("no reply found") {
                Text(error)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.orange.opacity(0.85))
                    .textSelection(.enabled)
            }

            Text(OperatorSecretRotation.collectFailedCopy(mode: mode, nonce: nonce))
                .font(.caption2)
                .foregroundStyle(.secondary)

            courierActionRow(
                leading: onOpenMessages.map { open in
                    CourierAction(
                        title: "Open Messages",
                        systemImage: "message.fill",
                        tint: .blue,
                        action: open
                    )
                },
                trailing: CourierAction(
                    title: "Try Again",
                    systemImage: "arrow.clockwise",
                    tint: .green,
                    action: {
                        phase = .collecting
                        Task { await collectCredentials() }
                    }
                )
            )
        }
    }

    private func failedContent(error: String, code: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CourierChannelResume.failureHeadline(code: code.isEmpty ? nil : code, message: error))
                .font(.caption)
                .foregroundStyle(.red)

            Text(error)
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Retry") {
                    phase = .calling
                    Task { await retryCourierFlow() }
                }
                .font(.caption)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Actions

    private struct CourierAction {
        let title: String
        let systemImage: String
        let tint: Color
        let action: () -> Void
    }

    /// Leading + trailing courier buttons. Side-by-side when they fit;
    /// stacked when a phone, large Dynamic Type, or a narrow card would
    /// otherwise wrap the labels.
    @ViewBuilder
    private func courierActionRow(leading: CourierAction?, trailing: CourierAction) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let leading {
                    courierActionButton(leading)
                }
                Spacer(minLength: 8)
                courierActionButton(trailing)
            }
            VStack(alignment: .trailing, spacing: 8) {
                if let leading {
                    courierActionButton(leading)
                }
                courierActionButton(trailing)
            }
        }
    }

    private func courierActionButton(_ action: CourierAction) -> some View {
        Button(action: action.action) {
            Label(action.title, systemImage: action.systemImage)
                .font(.caption)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .tint(action.tint)
    }

    // MARK: - Network

    /// Retry after Channel Failed. An open channel cannot be requested again
    /// on tollbooth-dpyc 0.140.0, so resume the ready card with the phrase
    /// already held or recovered from the mailbox DM instead of asking for a
    /// new channel — and instead of draining the relay before the human replies.
    private func retryCourierFlow() async {
        let recovered = await resolveOpenChannel()
        if case .ready(let channel) = CourierChannelResume.retryResume(recovered: recovered) {
            landOnReady(channel, resuming: true)
            return
        }
        await beginCourierFlow()
    }

    private func beginCourierFlow() async {
        do {
            let result = try await MCPService().callRequestCredentialChannel(
                endpointURL: endpointURL,
                senderNpub: effectiveSender,
                service: credentialService
            )
            if let data = result.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let nonce = json["nonce"] as? String {
                rememberOpenChannel(
                    nonce: nonce,
                    relay: json["rendezvous_relay"] as? String ?? ""
                )
                resumingOpenChannel = false
                phase = .ready(nonce: nonce)
            } else {
                currentNonce = ""
                currentRendezvousRelay = ""
                resumingOpenChannel = false
                phase = .ready(nonce: CourierChannelResume.placeholderNonce)
            }
        } catch {
            let code = (error as? MCPError)?.errorCode
            let message = error.localizedDescription
            failureCode = code ?? ""
            if CourierChannelResume.isChannelBusy(code: code, message: message) {
                // The open request is still answerable. Resume the ready card
                // so the human can reply (or Collect Reply) rather than
                // draining the relay before a reply exists.
                let recovered = await resolveOpenChannel()
                if case .ready(let channel) = CourierChannelResume.resumeAfterBusy(recovered: recovered) {
                    landOnReady(channel, resuming: true)
                    return
                }
                phase = .failed(CourierChannelResume.busyWithoutPhraseDetail(serverMessage: message))
                return
            }
            phase = .failed(message)
        }
    }

    /// Remember the recovered channel and show the ready card. Collect Reply
    /// stays a tap: each collect drains the relay.
    private func landOnReady(_ channel: CourierChannelResume.OpenChannel, resuming: Bool) {
        rememberOpenChannel(nonce: channel.nonce, relay: channel.rendezvousRelay)
        resumingOpenChannel = resuming
        phase = .ready(nonce: channel.nonce)
    }

    private func resolveOpenChannel() async -> CourierChannelResume.OpenChannel? {
        let stored = CourierChannelResume.load(
            mailboxNpub: effectiveSender,
            service: credentialService,
            endpoint: endpointURL.absoluteString
        )
        if case .collect = CourierChannelResume.retryStep(
            heldNonce: currentNonce, heldRelay: currentRendezvousRelay
        ) {
            return CourierChannelResume.phraseForCollection(
                heldNonce: currentNonce,
                heldRelay: currentRendezvousRelay,
                stored: stored,
                recovered: nil,
                mailboxNpub: effectiveSender,
                service: credentialService,
                endpoint: endpointURL.absoluteString
            )
        }
        // The form DM is the phrase the mailbox was actually sent. Prefer it
        // over a stored copy, then fall back to the store if relays are quiet.
        let recovered = CourierChannelResume.recoverOpenChannel(
            from: await mailboxMessages(),
            service: credentialService,
            mailboxNpub: effectiveSender,
            endpoint: endpointURL.absoluteString
        )
        return CourierChannelResume.phraseForCollection(
            heldNonce: "",
            heldRelay: "",
            stored: stored,
            recovered: recovered,
            mailboxNpub: effectiveSender,
            service: credentialService,
            endpoint: endpointURL.absoluteString
        )
    }

    /// Decrypt this mailbox's DMs. The session phrase is recovered only from
    /// messages this mailbox already received — never from another identity.
    private func mailboxMessages() async -> [CourierChannelResume.InboundMessage] {
        let identity = ChatIdentity(
            npub: effectiveSender,
            displayName: effectiveSenderName,
            entityType: .operator
        )
        guard let privHex = identity.privateKeyHex else { return [] }
        let storedRelay = CourierChannelResume.load(
            mailboxNpub: effectiveSender,
            service: credentialService,
            endpoint: endpointURL.absoluteString
        )?.rendezvousRelay ?? ""
        let relayHint = currentRendezvousRelay.isEmpty ? storedRelay : currentRendezvousRelay
        if !relayHint.isEmpty {
            await RelaySettings.shared.ensureRendezvous(relayHint)
        }
        let rendezvous = URL(string: relayHint)
        let grouped = await NostrDMService.courierDrainService(rendezvous: rendezvous)
            .fetchConversations(
                privateKeyHex: privHex,
                publicKeyHex: identity.publicKeyHex,
                mergeAllRelays: true,
                extraRelays: RelaySettings.shared.relaysIncludingRendezvous(
                    relayHint.isEmpty ? nil : relayHint
                )
            )
        return grouped.values.flatMap { dms in
            dms.map {
                CourierChannelResume.InboundMessage(
                    isFromMe: $0.isFromMe,
                    content: $0.content,
                    tags: $0.tags,
                    createdAt: $0.createdAt
                )
            }
        }
    }

    private func rememberOpenChannel(nonce: String, relay: String) {
        currentNonce = nonce
        currentRendezvousRelay = relay
        if !relay.isEmpty {
            Task { await RelaySettings.shared.ensureRendezvous(relay) }
        }
        CourierChannelResume.save(
            CourierChannelResume.OpenChannel(
                nonce: nonce,
                rendezvousRelay: relay,
                service: credentialService,
                mailboxNpub: effectiveSender,
                endpoint: endpointURL.absoluteString,
                savedAt: Date()
            )
        )
    }

    private func collectCredentials() async {
        phase = .collecting
        // The reply travels operator → Nostr relay → wheel, and a freshly-sent DM
        // can take a while to propagate to the pinned relay the wheel drains. So
        // POLL patiently rather than declaring "not found" on the first miss — each
        // attempt re-triggers the wheel's relay drain. Only a TERMINAL error (no
        // such tool, bad proof/session phrase) stops us early; everything else
        // (relay not yet carrying the DM, cold start, a connection blip) is worth
        // another poll across the window.
        let maxAttempts = 8
        let stepNanos: UInt64 = 3_000_000_000  // ~3s between polls → ~24s window
        var lastError = "No reply found on the relays yet."
        for attempt in 1...maxAttempts {
            collectStatus = "Checking relays… (\(attempt) of \(maxAttempts))"
            do {
                let result = try await MCPService().callReceiveCredentials(
                    endpointURL: endpointURL,
                    senderNpub: effectiveSender,
                    service: credentialService,
                    nonce: currentNonce
                )
                if let data = result.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if json["success"] as? Bool == true {
                        let msg = json["message"] as? String ?? "Credentials stored successfully."
                        collectStatus = ""
                        CourierChannelResume.clear(
                            mailboxNpub: effectiveSender,
                            service: credentialService,
                            endpoint: endpointURL.absoluteString
                        )
                        phase = .received(msg)
                        onReceived?()
                        return
                    }
                    // Soft "not found yet" — keep polling.
                    lastError = json["error"] as? String ?? lastError
                } else {
                    collectStatus = ""
                    CourierChannelResume.clear(
                        mailboxNpub: effectiveSender,
                        service: credentialService,
                        endpoint: endpointURL.absoluteString
                    )
                    phase = .received(result)
                    onReceived?()
                    return
                }
            } catch {
                lastError = error.localizedDescription
                if Self.isTerminalCourierError(lastError) {
                    collectStatus = ""
                    phase = .collectFailed(nonce: currentNonce, error: lastError)
                    return
                }
                // Transient — fall through and poll again.
            }
            if attempt < maxAttempts {
                try? await Task.sleep(nanoseconds: stepNanos)
            }
        }
        collectStatus = ""
        phase = .collectFailed(nonce: currentNonce, error: lastError)
    }

    /// A courier error that will NOT resolve by waiting: the operator lacks the
    /// tool, or the proof / session phrase is wrong. Everything else — the relay
    /// not yet carrying the DM, a cold start, a transient connection error — is
    /// worth another poll.
    private static func isTerminalCourierError(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("does not support")
            || m.contains("proof")
            || m.contains("session phrase")
            || m.contains("nonce")
    }
}

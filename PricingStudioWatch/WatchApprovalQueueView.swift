import PricingStudioCore
import SwiftUI

/// Pending proxy grants only. One request is the decision. Two or more are a queue.
struct WatchApprovalQueueView: View {
    @ObservedObject var center: WatchApprovalCenter
    @Environment(\.scenePhase) private var scenePhase
    /// Set when a row in the two-or-more queue is open. One pending request
    /// does not use this: that decision is the root.
    @State private var openedEventId: String?

    private var focusFace: WatchPendingFocusFace {
        WatchPendingFocusFace.resolve(center.pendingFocus)
    }

    private var screen: WatchRootScreen {
        WatchRootRouting.screen(
            pairingNeeded: center.pairingNeeded,
            hasLoadedIdentities: center.hasLoadedIdentities,
            hasCompletedRefresh: center.hasCompletedRefresh,
            itemCount: center.items.count,
            outcomeNote: center.outcomeNote,
            faceNotice: center.faceNotice,
            focus: focusFace
        )
    }

    var body: some View {
        Group {
            if let item = pushedItem {
                WatchApprovalDetailView(
                    item: item,
                    center: center,
                    onBack: center.items.count > 1 ? { center.dismissPushFocus() } : nil
                )
                .id(item.eventId)
            } else {
                queued
            }
        }
        .onAppear { center.noteScenePhase(Self.phase(scenePhase)) }
        .onChange(of: scenePhase) { _, phase in
            center.noteScenePhase(Self.phase(phase))
        }
        .onChange(of: center.items.map(\.eventId)) { _, ids in
            if let openedEventId, !ids.contains(openedEventId) {
                self.openedEventId = nil
            }
        }
        // Restart bumps `foregroundLoop`, which cancels this task and starts
        // another. Cancelling the task does not cancel the URLSession call;
        // Restart does that through the traffic guard, and the next loop
        // shares whatever is still in flight.
        .task(id: center.foregroundLoop) { await center.maintainWhileActive() }
    }

    /// The request a tap named, once it has been decrypted and is in the queue.
    private var pushedItem: WatchApprovalItem? {
        guard center.opensPushedRequest, focusFace == .presented else { return nil }
        guard let eventId = WatchPushedRequestRouting.eventToOpen(
            focusedEventId: center.pendingFocus?.eventId,
            eventIds: center.items.map(\.eventId)
        ) else { return nil }
        return center.items.first { WatchPushPayload.sameEvent($0.eventId, eventId) }
    }

    /// Checking, or opening the request a tap named. Not All Clear.
    /// One or two lines. 41 mm scales the headline; 45 mm and 49 mm fit it,
    /// and a wrap still fits the bezel.
    private func queuedLoading(_ title: String) -> some View {
        titled {
            VStack(spacing: 8) {
                ProgressView()
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(WatchFaceLayout.minimumScale)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Failed, or confirmed gone. Retry stays on the face. All Clear does not.
    private func focusMessage(_ title: String) -> some View {
        titled {
            VStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(WatchFaceLayout.minimumScale)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity)
                Button(WatchAllowAccessFace.retry) {
                    center.retryFocusedRequest()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 4)
        }
    }

    private static func phase(_ phase: ScenePhase) -> WatchScenePhase {
        switch phase {
        case .active:
            return .active
        case .inactive:
            return .inactive
        case .background:
            return .background
        @unknown default:
            return .background
        }
    }

    private var queued: some View {
        Group {
            switch screen {
            case .loading:
                queuedLoading(WatchAllowAccessFace.focusTitle(for: .loading) ?? WatchAllowAccessFace.checkingForRequests)
            case .openingRequest:
                queuedLoading(WatchAllowAccessFace.focusTitle(for: .openingRequest) ?? WatchAllowAccessFace.openingRequest)
            case .focusFailed:
                focusMessage(WatchAllowAccessFace.focusTitle(for: .focusFailed) ?? WatchAllowAccessFace.couldNotLoadRequest)
            case .focusGone:
                focusMessage(WatchAllowAccessFace.focusTitle(for: .focusGone) ?? WatchAllowAccessFace.requestNoLongerPending)
            case .pairing:
                titled { pairing }
            case .notice, .allClear:
                titled { resting }
            case .confirmation:
                titled { confirmation }
            case .queue:
                if let openedEventId, let item = center.items.first(where: { $0.eventId == openedEventId }) {
                    WatchApprovalDetailView(item: item, center: center, onBack: { self.openedEventId = nil })
                        .id(item.eventId)
                } else {
                    titled { list }
                }
            case .decision:
                if let item = center.items.first {
                    WatchApprovalDetailView(item: item, center: center)
                        .id(item.eventId)
                }
            }
        }
    }

    private var list: some View {
        List {
            if let note = center.outcomeNote {
                Text(note)
                    .font(WatchAllowAccessFace.isDecision(note) ? .headline : .footnote)
            }
            if let notice = center.faceNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(center.items) { item in
                Button {
                    openedEventId = item.eventId
                } label: {
                    HStack(spacing: 4) {
                        row(item)
                        Image(systemName: "chevron.forward")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var pairing: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pair this Watch")
                    .font(.headline)
                Text(WatchApprovalCenter.pairingMessage)
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// All Clear, or a plain sentence when a check fails. A grant or decline
    /// uses `confirmation` instead, so this face does not cover that sentence.
    private var resting: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let note = center.outcomeNote, !WatchAllowAccessFace.isDecision(note) {
                    Text(note)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                if let notice = center.faceNotice {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text(WatchAllowAccessFace.allClearTitle)
                        .font(.headline)
                    Text(WatchAllowAccessFace.allClearBody)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let update = center.updateNotice {
                    Text(update)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                }
                if let footer = readinessFooter {
                    Text(footer)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                // One line. 41mm scales it; 45mm and 49mm fit it at caption2.
                Text(center.buildLine)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .allowsTightening(true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Build \(center.buildLine)")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
        }
    }

    private var confirmation: some View {
        let declined = center.outcomeNote == WatchAllowAccessFace.declined
        return VStack(spacing: 8) {
            Image(systemName: declined ? "xmark.shield.fill" : "checkmark.shield.fill")
                .font(.title2)
                .foregroundStyle(declined ? Color.red : Color.green)
                .accessibilityHidden(true)
            Text(center.outcomeNote ?? "")
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
    }

    /// Connected when the last check succeeded and at least one identity is
    /// on the wrist. A skipped key stays in diagnostics. A notice already on
    /// the face explains itself, so this line stays hidden then.
    private var readinessFooter: String? {
        if center.faceNotice != nil { return nil }
        return WatchAllowAccessFace.readinessFooter(
            identityCount: center.identityCount,
            keysNeedAttention: false
        )
    }

    private func titled<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .safeAreaInset(edge: .top, spacing: 4) {
                WatchGrantProxyTitle(
                    onRestart: { Task { await center.restart() } },
                    restartDisabled: center.isRestarting
                )
                .background(.background)
            }
    }

    private func row(_ item: WatchApprovalItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.isPayment
                 ? WatchAllowAccessFace.paymentAmountLabel(
                    sats: item.payment?.amountSats ?? 0,
                    dryRun: item.payment?.dryRun ?? false
                 )
                 : item.operatorName)
                .font(.headline)
                .lineLimit(2)
            Text(item.isPayment ? item.operatorName : item.reason)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if !item.isPayment {
                Text(item.nonce)
                    .font(.caption2.monospaced().bold())
                    .accessibilityLabel(WatchAllowAccessFace.clueAccessibilityLabel(item.nonce))
            }
            countdown(item.expiresAt)
                .font(.caption2.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func countdown(_ expiresAt: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.remaining(until: expiresAt, now: context.date))
        }
    }

    static func remaining(until expiresAt: Date, now: Date) -> String {
        let seconds = Int(expiresAt.timeIntervalSince(now))
        guard seconds > 0 else { return "Expired" }
        let minutes = seconds / 60
        let rest = seconds % 60
        return String(format: "Expires %d:%02d", minutes, rest)
    }
}

struct WatchApprovalDetailView: View {
    let item: WatchApprovalItem
    @ObservedObject var center: WatchApprovalCenter
    /// Nil when this decision is the root (one pending request). Set when
    /// it was opened from the queue, so the title row can go back without
    /// a system navigation title under the clock.
    var onBack: (() -> Void)?
    @State private var duration: String
    @State private var showDetails = false

    init(item: WatchApprovalItem, center: WatchApprovalCenter, onBack: (() -> Void)? = nil) {
        self.item = item
        self.center = center
        self.onBack = onBack
        _duration = State(initialValue: ProofApprovalService.initialDuration(
            preferred: item.duration,
            options: item.durationOptions
        ))
        _showDetails = State(initialValue: false)
    }

    var body: some View {
        if item.isPayment {
            paymentBody
        } else {
            grantBody
        }
    }

    private var paymentBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if center.submittingEventId == nil, let note = center.outcomeNote {
                    Text(note)
                        .font(WatchAllowAccessFace.isDecision(note) ? .headline : .caption2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if item.payment?.dryRun == true {
                    Text(WatchAllowAccessFace.paymentDryRun)
                        .font(.caption2.bold())
                        .foregroundStyle(.orange)
                }
                prominent(
                    "Amount",
                    WatchAllowAccessFace.paymentAmountLabel(
                        sats: item.payment?.amountSats ?? 0,
                        dryRun: item.payment?.dryRun ?? false
                    ),
                    .headline
                )
                prominent("Origin", item.operatorName, .body)
                if !item.reason.isEmpty {
                    prominent("Note", item.reason, .body)
                }
                if item.isExpired {
                    Text(WatchAllowAccessFace.paymentExpired)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if center.submittingEventId == item.eventId {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                if center.submittingEventId == nil, let notice = center.faceNotice {
                    Text(notice)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Button {
                    center.beginApprove(item, duration: duration)
                } label: {
                    Text(WatchAllowAccessFace.paymentApprove)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!center.approveEnabled(for: item))
                Button(role: .destructive) {
                    center.reject(item)
                } label: {
                    Text(WatchAllowAccessFace.paymentDeny)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(!center.declineEnabled(for: item))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .top, spacing: 4) {
            WatchGrantProxyTitle(
                title: WatchAllowAccessFace.decisionScreenTitle(isPayment: true),
                onBack: onBack,
                onRestart: { Task { await center.restart() } },
                restartDisabled: center.isRestarting
            )
            .background(.background)
        }
    }

    private var grantBody: some View {
        let pinsClue = WatchFaceLayout.clueFitsPinned(item.nonce)
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !pinsClue {
                    clue
                }
                Text(WatchAllowAccessFace.clueHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if center.submittingEventId == nil, let note = center.outcomeNote {
                    Text(note)
                        .font(WatchAllowAccessFace.isDecision(note) ? .headline : .caption2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                prominent("Operator", item.operatorName, .headline)
                prominent("Reason", item.reason, .body)
                durationChoices
                if center.submittingEventId == item.eventId {
                    ProgressView("Granting…")
                        .frame(maxWidth: .infinity)
                }
                if center.submittingEventId == nil, let notice = center.faceNotice {
                    Text(notice)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Button {
                    center.beginApprove(item, duration: duration)
                } label: {
                    Text(WatchAllowAccessFace.grantButtonTitle(forDurationCode: duration))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(!center.approveEnabled(for: item))
                Button(role: .destructive) {
                    center.reject(item)
                } label: {
                    Text("Decline")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(!center.declineEnabled(for: item))
                // DisclosureGroup is unavailable on watchOS. This starts collapsed.
                Button {
                    showDetails.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text("Details")
                        Spacer(minLength: 4)
                        Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .font(.footnote)
                if showDetails {
                    VStack(alignment: .leading, spacing: 6) {
                        detailLine("Provenance", item.trustHeadline)
                        detailLine("npub", item.signerNpub)
                        WatchApprovalQueueView.countdownLine(item.expiresAt)
                    }
                    .font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .top, spacing: 4) {
            VStack(spacing: 2) {
                WatchGrantProxyTitle(
                    title: WatchAllowAccessFace.decisionScreenTitle(isPayment: false),
                    onBack: onBack,
                    onRestart: { Task { await center.restart() } },
                    restartDisabled: center.isRestarting
                )
                if pinsClue {
                    clue
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                }
            }
            .background(.background)
        }
    }

    /// The request's one-time nonce, for the person to compare with the app
    /// or agent that asked. Pinned, it stays in view beside Approve.
    private var clue: some View {
        Text(item.nonce)
            .font(.title3.monospaced().bold())
            .foregroundStyle(.yellow)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(WatchAllowAccessFace.clueAccessibilityLabel(item.nonce))
    }

    /// The form's `cache_duration` codes, on this screen. The selection stays
    /// the code; the chip shows the plain label. Default is the form's default.
    private var durationChoices: some View {
        let rows = stride(from: 0, to: item.durationOptions.count, by: 2).map { index -> [String] in
            Array(item.durationOptions[index..<min(index + 2, item.durationOptions.count)])
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(item.durationTitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { option in
                        durationChip(option)
                    }
                    if row.count == 1 {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func durationChip(_ option: String) -> some View {
        let selected = duration == option
        let chip = Button {
            duration = option
        } label: {
            HStack(spacing: 2) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption2.bold())
                        .accessibilityHidden(true)
                }
                Text(ProofApprovalService.durationLabel(for: option))
                    .font(selected ? .caption2.bold() : .caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.small)
        .accessibilityLabel(ProofApprovalService.durationLabel(for: option))
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
        .disabled(!center.approveEnabled(for: item))
        // The two styles are different types, so pick one per branch.
        if selected {
            chip.buttonStyle(.borderedProminent)
                .tint(.green)
        } else {
            chip.buttonStyle(.bordered)
                .tint(.secondary)
        }
    }

    private func prominent(_ title: String, _ value: String, _ font: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(font)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailLine(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(.caption2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Screen title, 8 points below the watchOS clock. The words live in the
/// view so they do not sit under a system navigation bar.
private struct WatchGrantProxyTitle: View {
    var title: String = WatchAllowAccessFace.screenTitle
    var onBack: (() -> Void)? = nil
    var onRestart: (() -> Void)? = nil
    var restartDisabled: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .allowsTightening(true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let onRestart {
                Button(action: onRestart) {
                    Text("Restart")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .disabled(restartDisabled)
                .layoutPriority(1)
                .accessibilityLabel("Restart")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .padding(.horizontal, 8)
    }
}

fileprivate extension WatchApprovalQueueView {
    static func countdownLine(_ expiresAt: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(remaining(until: expiresAt, now: context.date))
                .font(.footnote.monospacedDigit())
        }
    }
}

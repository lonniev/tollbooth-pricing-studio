import PricingStudioCore
import SwiftUI

/// Pending Allow Access only. No DM thread, no traffic list.
struct WatchApprovalQueueView: View {
    @ObservedObject var center: WatchApprovalCenter

    var body: some View {
        NavigationStack {
            Group {
                if center.pairingNeeded {
                    pairing
                } else if center.items.isEmpty {
                    empty
                } else {
                    list
                }
            }
            .navigationTitle("Allow Access")
        }
        .task { await center.refresh() }
    }

    private var list: some View {
        List {
            if let note = center.outcomeNote {
                Text(note)
                    .font(isDecision ? .headline : .footnote)
            }
            ForEach(center.items) { item in
                NavigationLink {
                    WatchApprovalDetailView(item: item, center: center)
                } label: {
                    row(item)
                }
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

    private var empty: some View {
        VStack(spacing: 8) {
            Text(center.outcomeNote ?? center.status)
                .font(isDecision ? .headline : .footnote)
                .multilineTextAlignment(.center)
        }
    }

    private var isDecision: Bool {
        center.outcomeNote == "Approved." || center.outcomeNote == "Rejected."
    }

    private func row(_ item: WatchApprovalItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.operatorName)
                .font(.headline)
                .lineLimit(2)
            Text(item.reason)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            countdown(item.expiresAt)
                .font(.caption2.monospacedDigit())
        }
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
    @Environment(\.dismiss) private var dismiss
    @State private var duration: String

    init(item: WatchApprovalItem, center: WatchApprovalCenter) {
        self.item = item
        self.center = center
        _duration = State(initialValue: ProofApprovalService.initialDuration(
            preferred: item.duration,
            options: item.durationOptions
        ))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                labeled("Operator", item.operatorName)
                labeled("Reason", item.reason)
                durationPicker
                labeled("Nonce", item.nonce)
                labeled("Provenance", item.trustHeadline)
                WatchApprovalQueueView.countdownLine(item.expiresAt)
                if center.submittingEventId == item.eventId {
                    ProgressView("Approving…")
                        .frame(maxWidth: .infinity)
                }
                if let note = center.outcomeNote, center.submittingEventId == nil {
                    Text(note)
                        .font(.caption2)
                }
                Button("Approve") {
                    let chosen = duration
                    Task {
                        if await center.approve(item, duration: chosen) {
                            dismiss()
                        }
                    }
                }
                .disabled(!center.approveEnabled(for: item))
                Button("Reject", role: .destructive) {
                    center.reject(item)
                    dismiss()
                }
                .disabled(!center.declineEnabled(for: item))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Allow Access")
    }

    /// Compact watchOS picker. The choices are the form's own duration
    /// examples (`ProofApprovalService.durationOptions`), defaulting to 2h.
    private var durationPicker: some View {
        Picker(item.durationTitle, selection: $duration) {
            ForEach(item.durationOptions, id: \.self) { option in
                Text(option).tag(option)
            }
        }
        .pickerStyle(.navigationLink)
        .disabled(!center.approveEnabled(for: item))
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(.footnote)
        }
    }
}

private extension WatchApprovalQueueView {
    static func countdownLine(_ expiresAt: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(remaining(until: expiresAt, now: context.date))
                .font(.footnote.monospacedDigit())
        }
    }
}

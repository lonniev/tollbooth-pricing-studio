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
                    List(center.items) { item in
                        NavigationLink {
                            WatchApprovalDetailView(item: item, center: center)
                        } label: {
                            row(item)
                        }
                    }
                }
            }
            .navigationTitle("Allow Access")
        }
        .task { await center.refresh() }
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
            Text(center.status)
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                labeled("Operator", item.operatorName)
                labeled("Reason", item.reason)
                labeled("Duration", item.duration)
                labeled("Nonce", item.nonce)
                labeled("Provenance", item.trustHeadline)
                WatchApprovalQueueView.countdownLine(item.expiresAt)
                Button("Approve") {
                    Task {
                        await center.approve(item)
                        dismiss()
                    }
                }
                .disabled(item.isExpired)
                Button("Reject", role: .destructive) {
                    center.reject(item)
                    dismiss()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Allow Access")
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

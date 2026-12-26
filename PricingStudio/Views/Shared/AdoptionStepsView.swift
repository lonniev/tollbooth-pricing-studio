import SwiftUI
import PricingStudioCore

/// The two steps of an adoption, each with its own state, so nobody stares at
/// one spinner wondering what it waits for. The Operator asks; the Authority
/// approves, which also sets up the Operator's database.
struct AdoptionStepsView: View {
    enum StepState: Equatable {
        case pending
        case running
        case done
        case failed
    }

    let ask: StepState
    /// `nil` when this flow does not approve: the Authority's owner decides later.
    let approve: StepState?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(symbol: "paperplane", title: "Ask", state: ask)
            if let approve {
                row(symbol: "checkmark.seal", title: "Approve · sets up its database", state: approve)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("adoptionSteps")
    }

    private func row(symbol: String, title: String, state: StepState) -> some View {
        HStack(spacing: 10) {
            marker(for: state)
                .frame(width: 22)
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(title)
                .foregroundStyle(state == .pending ? .secondary : .primary)
        }
    }

    @ViewBuilder
    private func marker(for state: StepState) -> some View {
        switch state {
        case .pending:
            Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running:
            ProgressView()
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }
}

/// Pinned above a sheet Form so ask/approve progress, success, and failure
/// stay on screen without scrolling past the Authority list.
struct AdoptionSheetStatusBanner<Extra: View>: View {
    enum Tone {
        case running
        case success
        case failure
    }

    let tone: Tone
    let headline: String
    var detail: String? = nil
    var steps: (ask: AdoptionStepsView.StepState, approve: AdoptionStepsView.StepState?)? = nil
    var retryTitle: String? = nil
    var onRetry: (() -> Void)? = nil
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                switch tone {
                case .running:
                    ProgressView()
                        .controlSize(.small)
                case .success:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .failure:
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
                Text(headline)
                    .font(.headline)
                    .foregroundStyle(tone == .failure ? Color.red : Color.primary)
                Spacer(minLength: 0)
            }
            if let steps {
                AdoptionStepsView(ask: steps.ask, approve: steps.approve)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(tone == .failure ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            extra()
            if tone == .failure, let onRetry {
                Button(retryTitle ?? "Retry", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("adoptionRetryButton")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bannerBackground)
        .accessibilityIdentifier("adoptionStatusBanner")
    }

    private var bannerBackground: Color {
        switch tone {
        case .running:
            return Color.accentColor.opacity(0.12)
        case .success:
            return Color.green.opacity(0.12)
        case .failure:
            return Color.red.opacity(0.12)
        }
    }
}

extension AdoptionSheetStatusBanner where Extra == EmptyView {
    init(
        tone: Tone,
        headline: String,
        detail: String? = nil,
        steps: (ask: AdoptionStepsView.StepState, approve: AdoptionStepsView.StepState?)? = nil,
        retryTitle: String? = nil,
        onRetry: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.headline = headline
        self.detail = detail
        self.steps = steps
        self.retryTitle = retryTitle
        self.onRetry = onRetry
        self.extra = { EmptyView() }
    }
}

/// Truncated MCP endpoint caption so a wrong FastMCP URL is visible in the sheet.
struct AdoptionEndpointCaption: View {
    let url: String?

    var body: some View {
        if let url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(AdoptionErrorCopy.truncatedEndpoint(url))
                .font(.caption)
                .monospaced()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .accessibilityIdentifier("adoptionEndpointURL")
        }
    }
}

/// Toolbar confirm control: spinner while the call is in flight, Retry after a failure.
struct AdoptionConfirmToolbarButton: View {
    let title: String
    let inFlight: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        if inFlight {
            ProgressView()
                .accessibilityLabel(title)
                .accessibilityIdentifier("adoptionToolbarProgress")
        } else {
            Button(title, action: action)
                .disabled(disabled)
        }
    }
}

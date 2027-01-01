import Foundation

/// Wording for the Watch approval face.
///
/// Technical Watchifier failures, and a saved key that was skipped, stay in
/// `watchifier.lastError`. The strings here are the only ones that belong on
/// the watch face, and each one is either the connected state or something
/// the person can act on.
public enum WatchAllowAccessFace {

    /// Header on checking, opening, pairing, queue, confirmation, notice,
    /// and All Clear. A loaded decision uses `grantScreenTitle` or
    /// `paymentScreenTitle`.
    public static let screenTitle = "Tollbooth DPYC..."
    /// Header once an npub-proof request is on the decision screen.
    public static let grantScreenTitle = "Grant Proxy?"
    public static let allClearTitle = "All Clear"
    public static let allClearBody = "No access requests right now. When an app asks for your sign-off, your Watch will tap you here."

    /// Shown until the first `GET /pending` pass finishes. All Clear is not
    /// this sentence: a launch that has not heard back yet must not say the
    /// queue is empty.
    public static let checkingForRequests = "Checking for requests…"

    /// Shown when a push named a request and that request is not on screen yet.
    public static let openingRequest = "Opening the request…"

    public static func checkingTitle(openingPushedRequest: Bool) -> String {
        openingPushedRequest ? openingRequest : checkingForRequests
    }

    /// The focused fetch used its attempts. Shown with Retry, not All Clear.
    public static let couldNotLoadRequest = "Couldn't load the request"
    /// A 200 that never contained the named event. Shown with Retry, briefly,
    /// then the normal face. Not a silent All Clear.
    public static let requestNoLongerPending = "That request is no longer pending"
    public static let retry = "Retry"

    /// The sentence for a progress or focus face. Nil on every other screen,
    /// so the queue and All Clear cannot pick up the opening line by accident.
    public static func focusTitle(for screen: WatchRootScreen) -> String? {
        switch screen {
        case .openingRequest:
            return openingRequest
        case .loading:
            return checkingForRequests
        case .focusFailed:
            return couldNotLoadRequest
        case .focusGone:
            return requestNoLongerPending
        case .pairing, .decision, .queue, .confirmation, .notice, .allClear:
            return nil
        }
    }

    public static let declined = "Declined."

    /// Header once a `payment_approval` request is on the decision screen.
    public static let paymentScreenTitle = "Approve Payment?"

    /// Title for a loaded decision. Grant and payment keep their own words.
    public static func decisionScreenTitle(isPayment: Bool) -> String {
        isPayment ? paymentScreenTitle : grantScreenTitle
    }

    /// Under the clue on the Grant Proxy screen. The clue is the request's
    /// one-time nonce (`bold-hawk-42`), which the app or agent that asked
    /// also shows. Comparing the two is how a person spots someone else's request.
    public static let clueHint = "Approve only if your app or agent shows this same code."

    public static func clueAccessibilityLabel(_ clue: String) -> String {
        "Code to match: \(clue)"
    }

    public static let paymentApprove = "Approve"
    public static let paymentDeny = "Deny"
    public static let paymentDryRun = "Dry run"
    public static let paymentExpired = "Expired"
    public static let payingOnPhone = "Approved. Paying on iPhone/iPad."
    public static let paymentApproved = "Approved."
    public static let paymentFailed = "Payment failed."

    /// Primary button on the decision screen. It names the selected
    /// `cache_duration` code (`Approve 7d`), so the button confirms the choice and stays short on a 41 mm face.
    /// An empty code is `defaultDuration`, as `durationLabel` treats it.
    public static func grantButtonTitle(forDurationCode code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = trimmed.isEmpty ? ProofApprovalService.defaultDuration : trimmed
        return "Approve \(chosen.lowercased())"
    }

    /// Confirmation held on the face before All Clear.
    public static func granted(for durationLabel: String) -> String {
        "Granted for \(durationLabel)."
    }

    /// No saved key can register. Shown instead of a connected footer.
    public static let syncKeysOnPhone = "Open Pricing Studio on iPhone to sync your keys."
    public static let notificationRegistrationFailed = "This Watch couldn't register for notifications."

    private static let signInFailed = "Sign-in didn't go through. Check the saved keys on your iPhone."
    private static let unreachable = "Couldn't reach Tollbooth DPYC. Your Watch will try again."
    private static let unavailable = "Tollbooth DPYC is unavailable right now. Your Watch will try again."
    private static let unreadable = "The reply from Tollbooth DPYC couldn't be read."
    private static let generic = "Something went wrong. Your Watch will try again."

    public static func isDecision(_ text: String) -> Bool {
        if text == declined || text == payingOnPhone || text == paymentApproved
            || text == paymentFailed || text == paymentExpired {
            return true
        }
        guard text.hasPrefix("Granted for "), text.hasSuffix(".") else { return false }
        return !text.dropFirst("Granted for ".count).dropLast().isEmpty
    }

    public static func paymentAmountLabel(sats: Int, dryRun: Bool) -> String {
        if dryRun { return paymentDryRun }
        return "\(sats) sats"
    }

    /// "Watching 1 identity · Connected", or the plural, when at least one
    /// identity is on the wrist. A skipped key does not change that line —
    /// the count stays in diagnostics.
    ///
    /// When none can connect, `syncKeysOnPhone`. Nil when there is nothing
    /// to watch and the saved keys are fine (the pairing screen covers that).
    public static func readinessFooter(identityCount: Int, keysNeedAttention: Bool) -> String? {
        if identityCount > 0 {
            let noun = identityCount == 1 ? "identity" : "identities"
            return "Watching \(identityCount) \(noun) · Connected"
        }
        guard keysNeedAttention else { return nil }
        return syncKeysOnPhone
    }

    public static func message(forTechnical detail: String) -> String {
        message(forTechnical: [detail])
    }

    /// Plain wording for one or more failure strings. The raw text is not copied through.
    public static func message(forTechnical details: [String]) -> String {
        if details.contains(where: suggestsKeyAttention) { return signInFailed }
        return sentence(for: details.first ?? "")
    }

    /// Auth and signature failures mean a saved key could not register or verify.
    public static func suggestsKeyAttention(_ detail: String) -> Bool {
        let lower = detail.lowercased()
        if lower.contains("watchifier http 401") || lower.contains("watchifier http 403") { return true }
        if lower.contains("bad signature") || lower.contains("could not sign") { return true }
        return false
    }

    private static func sentence(for detail: String) -> String {
        let lower = detail.lowercased()
        if lower.contains("could not be read") || lower.contains("decoding") { return unreadable }
        if lower.contains("watchifier http") { return unavailable }
        if lower.contains("offline") || lower.contains("network") || lower.contains("timed out")
            || lower.contains("connection") || lower.contains("not http") {
            return unreachable
        }
        return generic
    }
}

/// Whether Watch face copy fits a watch face.
///
/// Widths are the full 41 / 45 / 49 mm point sizes. `horizontalChrome` is
/// the resting stack's 4 pt padding on each side plus about 8 pt of bezel
/// on each side. Headline is 17 pt. SF Compact's average advance for this
/// sentence, including the ellipsis, is about 0.56 em. `minimumScale` is
/// what the loading line uses, so a 41 mm face can keep the sentence on
/// one line and a wrap still fits on two.
public enum WatchFaceLayout {
    public struct Screen: Equatable, Sendable {
        public let name: String
        public let points: CGFloat

        public init(name: String, points: CGFloat) {
            self.name = name
            self.points = points
        }
    }

    public static let screens: [Screen] = [
        Screen(name: "41mm", points: 176),
        Screen(name: "45mm", points: 198),
        Screen(name: "49mm", points: 205),
    ]

    public static let horizontalChrome: CGFloat = 24
    public static let headlinePointSize: CGFloat = 17
    public static let headlineAdvance: CGFloat = 0.56
    public static let minimumScale: CGFloat = 0.7

    public static func usableWidth(_ screen: Screen) -> CGFloat {
        screen.points - horizontalChrome
    }

    /// Estimated width of `text` at headline size, scaled.
    public static func estimatedWidth(_ text: String, scale: CGFloat = 1) -> CGFloat {
        CGFloat(text.count) * headlinePointSize * headlineAdvance * scale
    }

    /// True when `text` fits `lines` lines at `scale` on `screen`.
    /// A two-line check uses the longer piece after a break at a space
    /// near the middle, which is how the checking sentences wrap.
    public static func fits(_ text: String, on screen: Screen, scale: CGFloat = 1, lines: Int = 1) -> Bool {
        let width = usableWidth(screen)
        guard width > 0, lines > 0 else { return false }
        if lines == 1 {
            return estimatedWidth(text, scale: scale) <= width
        }
        let piece = longestWrappedLine(text)
        return estimatedWidth(piece, scale: scale) <= width
    }

    public static let cluePointSize: CGFloat = 19
    public static let clueAdvance: CGFloat = 0.62

    /// True when the clue fits one line on every Watch, so it can be pinned
    /// above the scrolling decision. The sender chooses the nonce. One that
    /// is too long, or is not plain printable ASCII, scrolls and wraps in
    /// full instead, so the face never cuts off part of what is compared.
    public static func clueFitsPinned(_ clue: String) -> Bool {
        guard !clue.isEmpty,
              clue.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else { return false }
        let width = CGFloat(clue.count) * cluePointSize * clueAdvance * minimumScale
        return screens.allSatisfy { width <= usableWidth($0) }
    }

    private static func longestWrappedLine(_ text: String) -> String {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return text }
        var best = ""
        var current: [String] = []
        let budget = max(1, text.count / 2)
        var count = 0
        for part in parts {
            let next = count + (current.isEmpty ? 0 : 1) + part.count
            if !current.isEmpty, next > budget {
                best = longer(best, current.joined(separator: " "))
                current = [part]
                count = part.count
            } else {
                current.append(part)
                count = next
            }
        }
        return longer(best, current.joined(separator: " "))
    }

    private static func longer(_ lhs: String, _ rhs: String) -> String {
        lhs.count >= rhs.count ? lhs : rhs
    }
}

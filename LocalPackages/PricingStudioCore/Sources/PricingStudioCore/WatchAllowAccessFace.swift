import Foundation

/// Wording for the Watch Grant Proxy screen.
///
/// Technical Watchifier failures, and a saved key that was skipped, stay in
/// `watchifier.lastError`. The strings here are the only ones that belong on
/// the watch face, and each one is either the connected state or something
/// the person can act on.
public enum WatchAllowAccessFace {

    public static let screenTitle = "Grant Proxy?"
    public static let allClearTitle = "All Clear"
    public static let allClearBody = "No access requests right now. When an app asks for your sign-off, your Watch will tap you here."
    public static let declined = "Declined."

    /// Primary button on the decision screen. `durationLabel` is already
    /// plain language (`2 hours`), not a `cache_duration` code.
    public static func grantButtonTitle(for durationLabel: String) -> String {
        "Grant for \(durationLabel)"
    }

    /// Confirmation held on the face before All Clear.
    public static func granted(for durationLabel: String) -> String {
        "Granted for \(durationLabel)."
    }

    /// No saved key can register. Shown instead of a connected footer.
    public static let syncKeysOnPhone = "Open Pricing Studio on iPhone to sync your keys."
    public static let notificationRegistrationFailed = "This Watch couldn't register for notifications."

    private static let signInFailed = "Sign-in didn't go through. Check the saved keys on your iPhone."
    private static let unreachable = "Couldn't reach Grant Proxy. Your Watch will try again."
    private static let unavailable = "Grant Proxy is unavailable right now. Your Watch will try again."
    private static let unreadable = "The reply from Grant Proxy couldn't be read."
    private static let generic = "Something went wrong. Your Watch will try again."

    public static func isDecision(_ text: String) -> Bool {
        if text == declined { return true }
        guard text.hasPrefix("Granted for "), text.hasSuffix(".") else { return false }
        return !text.dropFirst("Granted for ".count).dropLast().isEmpty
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

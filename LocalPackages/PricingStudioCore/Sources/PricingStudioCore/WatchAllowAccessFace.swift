import Foundation

/// Wording for the Watch Allow Access screen.
///
/// Technical Watchifier failures stay in `watchifier.lastError`. The strings
/// here are the only ones that belong on the watch face.
public enum WatchAllowAccessFace {

    public static let allClearTitle = "All Clear"
    public static let allClearBody = "No access requests right now. When an app asks for your sign-off, your Watch will tap you here."
    public static let approved = "Approved."
    public static let rejected = "Rejected."
    public static let keysNeedAttention = "Some saved keys need attention"
    public static let notificationRegistrationFailed = "This Watch couldn't register for notifications."

    private static let signInFailed = "Sign-in didn't go through. Check the saved keys on your iPhone."
    private static let unreachable = "Couldn't reach Allow Access. Your Watch will try again."
    private static let unavailable = "Allow Access is unavailable right now. Your Watch will try again."
    private static let unreadable = "The reply from Allow Access couldn't be read."
    private static let generic = "Something went wrong. Your Watch will try again."

    public static func isDecision(_ text: String) -> Bool {
        text == approved || text == rejected
    }

    /// "Watching 1 identity · Connected", the plural, or the key-attention line.
    /// Nil when there is nothing to watch and the saved keys are fine.
    public static func readinessFooter(identityCount: Int, keysNeedAttention: Bool) -> String? {
        if keysNeedAttention { return Self.keysNeedAttention }
        guard identityCount > 0 else { return nil }
        let noun = identityCount == 1 ? "identity" : "identities"
        return "Watching \(identityCount) \(noun) · Connected"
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

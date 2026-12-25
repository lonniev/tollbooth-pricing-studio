import Foundation

/// Steward-facing copy for grant-tool failures. Raw JSON, method-not-found
/// dumps, and HTTP bodies stay in the traffic log.
public enum ActiveGrantsErrorCopy {
    public static let unsupportedLabel = "Not supported yet"
    public static let upgradeHint = "Upgrade required"
    public static let loadFailed = "Couldn't load grants"
    public static let revokeFailed = "Couldn't revoke grants"
    public static let keyRequired = "Patron key required"

    /// Older operators that have not shipped `list_active_grants` answer
    /// with tool-not-found or method-not-found. Treat those as a per-operator
    /// capability gap, not a fleet-wide failure.
    public static func isUnsupported(_ raw: String) -> Bool {
        let lowered = raw.lowercased()
        if raw == unsupportedLabel || lowered == unsupportedLabel.lowercased() { return true }
        if lowered.contains("method not found") { return true }
        if lowered.contains("unknown tool") { return true }
        if lowered.contains("unknown method") { return true }
        if lowered.contains("tool not found") { return true }
        if lowered.contains("not found on operator") { return true }
        if lowered.contains("list_active_grants") && lowered.contains("not found") { return true }
        if lowered.contains("revoke_holder_grants") && lowered.contains("not found") { return true }
        if lowered.contains("revoke_peer_grants") && lowered.contains("not found") { return true }
        if lowered.contains("doesn't offer") && lowered.contains("grant") { return true }
        return false
    }

    public static func isUnsupported(_ error: Error) -> Bool {
        if error is ActiveGrantsFetchError { return true }
        return isUnsupported(error.localizedDescription)
    }

    /// Short label for a list or revoke failure. Never returns JSON braces.
    public static func display(_ raw: String, fallback: String = loadFailed) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        if isUnsupported(trimmed) { return unsupportedLabel }
        if needsPatronKey(trimmed) { return keyRequired }
        if containsJSONNoise(trimmed) {
            if let message = extractEmbeddedMessage(from: trimmed), !message.isEmpty {
                let cleaned = cleanMessage(message)
                if isUnsupported(cleaned) { return unsupportedLabel }
                if needsPatronKey(cleaned) { return keyRequired }
                if !containsJSONNoise(cleaned) { return cleaned }
            }
            return fallback
        }
        if trimmed.count > 80 { return fallback }
        return trimmed
    }

    public static func display(_ error: Error, fallback: String = loadFailed) -> String {
        if isUnsupported(error) { return unsupportedLabel }
        return display(error.localizedDescription, fallback: fallback)
    }

    static func needsPatronKey(_ raw: String) -> Bool {
        let lowered = raw.lowercased()
        return lowered.contains("proof is required")
            || lowered.contains("nsec")
            || lowered.contains("nostr key")
            || lowered.contains("patron key")
    }

    static func containsJSONNoise(_ text: String) -> Bool {
        text.contains("{") || text.contains("}") || text.contains("[") || text.contains("]")
    }

    static func extractEmbeddedMessage(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let data = String(text[start...]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let error = json["error"] as? String, !error.isEmpty { return error }
        if let message = json["message"] as? String, !message.isEmpty { return message }
        if let detail = json["detail"] as? String, !detail.isEmpty { return detail }
        return nil
    }

    static func cleanMessage(_ message: String) -> String {
        message
            .replacingOccurrences(of: "\\\"", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Older wheels that have not upgraded `tollbooth-dpyc` yet.
public enum ActiveGrantsFetchError: Error, Sendable, Equatable, LocalizedError {
    case unsupported

    public var errorDescription: String? {
        ActiveGrantsErrorCopy.unsupportedLabel
    }
}

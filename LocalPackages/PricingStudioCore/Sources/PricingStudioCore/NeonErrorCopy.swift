import Foundation

/// Turns Neon API non-200 payloads into short, plain-English UI copy.
///
/// Persistence Status and vendor-spend cards receive strings the Authority
/// wheel already wrapped, for example:
///
///     Neon API read failed: Neon /projects 404: {"request_id":"…","message":"…"}
///     consumption_history 403 — …: ("This endpoint is not available. It is included with Scale plans and above.")
///
/// Those dumps belong in the traffic log. The steward-facing cards should
/// never show raw JSON braces or escaped quotes.
public enum NeonErrorCopy {

    /// Format a Neon error or usage-note string for on-screen display.
    /// Non-Neon / already-plain text is returned unchanged.
    public static func display(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        if isScalePlanConsumption(trimmed) {
            return "Compute history requires a Neon Scale plan."
        }

        if isNotOrganizationMember(trimmed) {
            if let org = extractOrgId(from: trimmed), !org.isEmpty {
                return "Neon org ID \"\(org)\" wasn't found for this API key — check Neon Org Id."
            }
            return "This Neon API key isn't a member of the configured organization — check Neon Org Id."
        }

        if isAuthRejection(trimmed) {
            return "Neon API key was rejected — rotate Neon Api Key."
        }

        if let formatted = formatGenericNeonFailure(trimmed) {
            return formatted
        }

        if containsJSONNoise(trimmed) {
            if let message = extractEmbeddedMessage(from: trimmed), !message.isEmpty {
                if let status = extractHTTPStatus(from: trimmed) {
                    return "Neon returned HTTP \(status): \(ensurePeriod(cleanMessage(message)))"
                }
                return ensurePeriod(cleanMessage(message))
            }
            return stripJSONNoise(trimmed)
        }

        return trimmed
    }

    // MARK: - Classification

    static func isScalePlanConsumption(_ text: String) -> Bool {
        let lowered = text.lowercased()
        if lowered.contains("included with scale plans") { return true }
        if lowered.contains("consumption_history") && lowered.contains("403") { return true }
        if lowered.contains("scale plan") && (lowered.contains("consumption") || lowered.contains("compute")) {
            return true
        }
        return false
    }

    static func isNotOrganizationMember(_ text: String) -> Bool {
        text.lowercased().contains("not an organization member")
    }

    static func isAuthRejection(_ text: String) -> Bool {
        let lowered = text.lowercased()
        // Scale-plan 403 is a capability gap, not a rejected key.
        if isScalePlanConsumption(text) { return false }
        if lowered.contains("not an organization member") { return false }

        let mentionsNeon = lowered.contains("neon")
        let status = extractHTTPStatus(from: text)
        if mentionsNeon, status == 401 || status == 403 { return true }
        if mentionsNeon, lowered.contains("unauthorized") { return true }
        if mentionsNeon, lowered.contains("invalid api key") { return true }
        if mentionsNeon, lowered.contains("authentication failed") { return true }
        return false
    }

    // MARK: - Generic JSON / parenthesized bodies

    static func formatGenericNeonFailure(_ text: String) -> String? {
        let lowered = text.lowercased()
        let looksNeon = lowered.contains("neon")
            || lowered.contains("request_id")
            || containsJSONNoise(text)
        guard looksNeon else { return nil }

        guard let message = extractEmbeddedMessage(from: text), !message.isEmpty else {
            return nil
        }
        let cleaned = cleanMessage(message)
        guard !cleaned.isEmpty else { return nil }

        if let status = extractHTTPStatus(from: text) {
            return "Neon returned HTTP \(status): \(ensurePeriod(cleaned))"
        }
        // A Neon-looking JSON dump with no status still must not leak braces.
        if containsJSONNoise(text) {
            return ensurePeriod(cleaned)
        }
        return nil
    }

    static func extractEmbeddedMessage(from text: String) -> String? {
        if let jsonMessage = extractJSONMessage(from: text) {
            return jsonMessage
        }
        if let paren = extractParenthesizedMessage(from: text) {
            return paren
        }
        return nil
    }

    /// Pull `"message": "…"` out of a JSON object, including truncated payloads
    /// that never close the string or the object.
    static func extractJSONMessage(from text: String) -> String? {
        guard let keyRange = text.range(of: "\"message\"", options: .caseInsensitive) else {
            return nil
        }
        var idx = keyRange.upperBound
        while idx < text.endIndex, text[idx].isWhitespace { idx = text.index(after: idx) }
        guard idx < text.endIndex, text[idx] == ":" else { return nil }
        idx = text.index(after: idx)
        while idx < text.endIndex, text[idx].isWhitespace { idx = text.index(after: idx) }
        guard idx < text.endIndex, text[idx] == "\"" else { return nil }
        idx = text.index(after: idx)

        var chars: [Character] = []
        var escaped = false
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                chars.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                break
            } else {
                chars.append(ch)
            }
            idx = text.index(after: idx)
        }
        let value = String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Pull `("…")` or `('…')` bodies the wheel appends after a status line.
    static func extractParenthesizedMessage(from text: String) -> String? {
        guard let open = text.lastIndex(of: "(") else { return nil }
        var idx = text.index(after: open)
        while idx < text.endIndex, text[idx].isWhitespace { idx = text.index(after: idx) }
        guard idx < text.endIndex else { return nil }
        let quote = text[idx]
        guard quote == "\"" || quote == "'" else { return nil }
        idx = text.index(after: idx)
        var chars: [Character] = []
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == quote { break }
            chars.append(ch)
            idx = text.index(after: idx)
        }
        let value = String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func extractOrgId(from text: String) -> String? {
        // Matches org_id:"slug", org_id:\"slug\", "org_id": "slug", including
        // truncated tails that never close the quote.
        let pattern = #"org_id\\*"?\s*[:=]\s*\\*"?([A-Za-z0-9][A-Za-z0-9._-]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let idRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[idRange])
    }

    static func extractHTTPStatus(from text: String) -> Int? {
        // "Neon /projects 404:", "HTTP 500", "consumption_history 403"
        let pattern = #"(?:HTTP\s+|Neon\s+\S+\s+|consumption_history\s+|/)(\d{3})\b"#
        if let status = firstIntMatch(pattern, in: text), (400...599).contains(status) {
            return status
        }
        let fallback = #"\b([45]\d{2})\b"#
        if let status = firstIntMatch(fallback, in: text) {
            return status
        }
        return nil
    }

    // MARK: - Cleanup

    static func containsJSONNoise(_ text: String) -> Bool {
        text.contains("{") || text.contains("\\\"") || text.contains("\"request_id\"")
    }

    static func cleanMessage(_ message: String) -> String {
        var cleaned = message
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("\"") { cleaned.removeFirst() }
        while cleaned.hasSuffix("\"") { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        // Drop a trailing comma left by truncated JSON.
        while cleaned.hasSuffix(",") { cleaned.removeLast() }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripJSONNoise(_ text: String) -> String {
        var stripped = text
        if let brace = stripped.firstIndex(of: "{") {
            stripped = String(stripped[..<brace])
        }
        stripped = stripped
            .replacingOccurrences(of: "\\\"", with: "\"")
            .trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespacesAndNewlines))
        return stripped.isEmpty ? "Neon request failed." : ensurePeriod(stripped)
    }

    static func ensurePeriod(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") {
            return trimmed
        }
        return trimmed + "."
    }

    private static func firstIntMatch(_ pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let idRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[idRange])
    }
}

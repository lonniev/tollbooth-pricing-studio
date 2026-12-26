import Foundation

/// Steward-facing copy for `request_adoption` / `approve_operator_request`
/// failures. Raw JSON, NSError dumps, and MCP prefixes stay off the sheet.
public enum AdoptionErrorCopy {

    /// Which MCP endpoint the failed call was talking to.
    public enum Party: String, Sendable {
        case `operator`
        case authority
    }

    public static let timeout = "The MCP endpoint timed out. Try again."
    public static let genericFailure = "The adoption request failed. Try again."
    public static let missingRequestAdoption =
        "This operator's MCP has no request_adoption tool. It needs tollbooth-dpyc 0.45.0 or newer."

    /// Format a thrown adoption error for on-screen display.
    public static func display(
        _ error: Error,
        endpointURL: String? = nil,
        party: Party = .operator
    ) -> String {
        if let urlError = error as? URLError {
            return display(urlError: urlError, endpointURL: endpointURL, party: party)
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return display(
                urlErrorCode: ns.code,
                fallback: ns.localizedDescription,
                endpointURL: endpointURL,
                party: party
            )
        }
        return display(error.localizedDescription, endpointURL: endpointURL, party: party)
    }

    /// Format a raw adoption failure string. Already-clean copy is returned
    /// with JSON and NSError noise stripped.
    public static func display(
        _ raw: String,
        endpointURL: String? = nil,
        party: Party = .operator
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return genericFailure }

        if isTimeout(trimmed) {
            return timeout
        }
        if isUnreachable(trimmed) {
            return unreachableCopy(endpointURL: endpointURL, party: party, raw: trimmed)
        }
        if isMissingRequestAdoption(trimmed) {
            return missingRequestAdoption
        }
        if let auth = authCopy(trimmed, party: party) {
            return auth
        }
        if let http = httpCopy(trimmed, endpointURL: endpointURL, party: party) {
            return http
        }
        if let soft = extractSoftError(from: trimmed), !soft.isEmpty {
            let cleaned = cleanMessage(soft)
            if !cleaned.isEmpty, !containsJSONNoise(cleaned) {
                return ensurePeriod(cleaned)
            }
        }
        if containsJSONNoise(trimmed) || looksLikeNSErrorDump(trimmed) {
            if let message = extractEmbeddedMessage(from: trimmed), !message.isEmpty {
                let cleaned = cleanMessage(message)
                if !cleaned.isEmpty, !containsJSONNoise(cleaned), !looksLikeNSErrorDump(cleaned) {
                    return display(cleaned, endpointURL: endpointURL, party: party)
                }
            }
            return genericFailure
        }

        let stripped = stripPrefixes(trimmed)
        if stripped != trimmed {
            return display(stripped, endpointURL: endpointURL, party: party)
        }
        if stripped.count > 180 {
            return genericFailure
        }
        return ensurePeriod(stripped)
    }

    /// Middle-truncated endpoint for captions. Empty input stays empty.
    public static func truncatedEndpoint(_ url: String, maxLength: Int = 52) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxLength > 8, trimmed.count > maxLength else { return trimmed }
        let keep = maxLength - 1
        let head = keep / 2
        let tail = keep - head
        return String(trimmed.prefix(head)) + "…" + String(trimmed.suffix(tail))
    }

    /// Host (or a short URL fallback) for "could not reach … at host" copy.
    public static func host(from endpointURL: String?) -> String? {
        guard let endpointURL else { return nil }
        let trimmed = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return truncatedEndpoint(trimmed, maxLength: 40)
    }

    // MARK: - URLError

    static func display(
        urlError: URLError,
        endpointURL: String?,
        party: Party
    ) -> String {
        display(
            urlErrorCode: urlError.errorCode,
            fallback: urlError.localizedDescription,
            endpointURL: endpointURL,
            party: party
        )
    }

    static func display(
        urlErrorCode: Int,
        fallback: String,
        endpointURL: String?,
        party: Party
    ) -> String {
        switch urlErrorCode {
        case URLError.timedOut.rawValue:
            return timeout
        case URLError.cannotFindHost.rawValue,
             URLError.cannotConnectToHost.rawValue,
             URLError.dnsLookupFailed.rawValue,
             URLError.networkConnectionLost.rawValue,
             URLError.notConnectedToInternet.rawValue,
             URLError.internationalRoamingOff.rawValue,
             URLError.secureConnectionFailed.rawValue,
             URLError.cannotLoadFromNetwork.rawValue:
            return unreachableCopy(endpointURL: endpointURL, party: party, raw: fallback)
        default:
            return display(fallback, endpointURL: endpointURL, party: party)
        }
    }

    // MARK: - Classification

    static func isTimeout(_ text: String) -> Bool {
        let lowered = text.lowercased()
        if lowered.contains("timed out") || lowered.contains("timeout") { return true }
        if lowered.contains("request timeout") { return true }
        if lowered.contains("sseinitializationtimeout") { return true }
        if lowered.contains("code=-1001") || lowered.contains("code = -1001") { return true }
        if extractHTTPStatus(from: text) == 408 { return true }
        return false
    }

    static func isUnreachable(_ text: String) -> Bool {
        let lowered = text.lowercased()
        if lowered.contains("endpoint not found") { return true }
        if lowered.contains("hostname could not be found") { return true }
        if lowered.contains("could not connect to the server") { return true }
        if lowered.contains("could not connect to the host") { return true }
        if lowered.contains("a server with the specified hostname") { return true }
        if lowered.contains("dns") && (lowered.contains("fail") || lowered.contains("lookup")) { return true }
        if lowered.contains("network connection was lost") { return true }
        if lowered.contains("internet connection appears to be offline") { return true }
        if lowered.contains("not connected to the internet") { return true }
        if lowered.contains("failed to connect") { return true }
        if lowered.contains("connection refused") { return true }
        if lowered.contains("no route to host") { return true }
        if lowered.contains("code=-1003") || lowered.contains("code = -1003") { return true }
        if lowered.contains("code=-1004") || lowered.contains("code = -1004") { return true }
        if lowered.contains("code=-1006") || lowered.contains("code = -1006") { return true }
        if lowered.contains("code=-1009") || lowered.contains("code = -1009") { return true }
        if extractHTTPStatus(from: text) == 404 { return true }
        if lowered.contains("http 404") || lowered.contains("status code 404") { return true }
        return false
    }

    static func isMissingRequestAdoption(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("no request_adoption tool")
            || (lowered.contains("request_adoption") && lowered.contains("not found"))
            || (lowered.contains("request_adoption") && lowered.contains("0.45.0"))
    }

    static func authCopy(_ text: String, party: Party) -> String? {
        let lowered = text.lowercased()
        let status = extractHTTPStatus(from: text)
        let mentionsAuth = lowered.contains("authentication required")
            || lowered.contains("access forbidden")
            || lowered.contains("unauthorized")
            || lowered.contains("http authorization error")
            || status == 401
            || status == 403
        guard mentionsAuth else { return nil }
        switch party {
        case .operator:
            return "The operator's MCP endpoint rejected this request. Check that this device holds the operator's key."
        case .authority:
            return "The Authority's MCP endpoint rejected this request. Check that this device holds the Authority's key."
        }
    }

    static func httpCopy(_ text: String, endpointURL: String?, party: Party) -> String? {
        guard let status = extractHTTPStatus(from: text) else { return nil }
        if status == 404 {
            return unreachableCopy(endpointURL: endpointURL, party: party, raw: text)
        }
        if status == 408 {
            return timeout
        }
        if (400...499).contains(status) {
            return "The MCP endpoint returned HTTP \(status). Check the URL and try again."
        }
        if (500...599).contains(status) {
            return "The MCP endpoint returned HTTP \(status). Try again in a moment."
        }
        return nil
    }

    static func unreachableCopy(endpointURL: String?, party: Party, raw: String) -> String {
        let hostLabel = host(from: endpointURL) ?? hostGuess(from: raw)
        switch party {
        case .operator:
            if let hostLabel, !hostLabel.isEmpty {
                return "Could not reach this operator's MCP endpoint at \(hostLabel). Check the URL in Edit Operator."
            }
            return "Could not reach this operator's MCP endpoint. Check the URL in Edit Operator."
        case .authority:
            if let hostLabel, !hostLabel.isEmpty {
                return "Could not reach the Authority's MCP endpoint at \(hostLabel). Check the Authority's URL."
            }
            return "Could not reach the Authority's MCP endpoint. Check the Authority's URL."
        }
    }

    // MARK: - Extraction / cleanup

    static func extractHTTPStatus(from text: String) -> Int? {
        let patterns = [
            #"HTTP(?:\s+error)?:?\s+(\d{3})\b"#,
            #"Unexpected HTTP response:\s+(\d{3})\b"#,
            #"Server error:\s+(\d{3})\b"#,
            #"status(?:\s+code)?\s+(\d{3})\b"#,
            #"\bHTTP\s+(\d{3})\b"#,
        ]
        for pattern in patterns {
            if let status = firstIntMatch(pattern, in: text), (400...599).contains(status) {
                return status
            }
        }
        return nil
    }

    static func extractSoftError(from text: String) -> String? {
        let lowered = text.lowercased()
        guard lowered.contains("success") || lowered.contains("error_code") || lowered.contains("\"error\"") else {
            return nil
        }
        if let json = jsonObject(from: text) {
            if let error = json["error"] as? String, !error.isEmpty { return error }
            if let message = json["message"] as? String, !message.isEmpty { return message }
            if let code = json["error_code"] as? String, !code.isEmpty { return code }
        }
        return extractJSONStringField("error", from: text)
            ?? extractJSONStringField("message", from: text)
    }

    static func extractEmbeddedMessage(from text: String) -> String? {
        if let json = jsonObject(from: text) {
            if let error = json["error"] as? String, !error.isEmpty { return error }
            if let message = json["message"] as? String, !message.isEmpty { return message }
            if let detail = json["detail"] as? String, !detail.isEmpty { return detail }
        }
        return extractJSONStringField("error", from: text)
            ?? extractJSONStringField("message", from: text)
            ?? extractJSONStringField("detail", from: text)
    }

    static func jsonObject(from text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"),
              let data = String(text[start...]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    /// Pull `"field": "…"` even from truncated JSON that never closes.
    static func extractJSONStringField(_ field: String, from text: String) -> String? {
        let needle = "\"\(field)\""
        guard let keyRange = text.range(of: needle, options: .caseInsensitive) else {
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

    static func containsJSONNoise(_ text: String) -> Bool {
        text.contains("{") || text.contains("}") || text.contains("[") || text.contains("]")
    }

    static func looksLikeNSErrorDump(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("error domain=")
            || lowered.contains("nsurlerrordomain")
            || lowered.contains("userinfo=")
    }

    static func stripPrefixes(_ text: String) -> String {
        let prefixes = [
            "MCP tool call failed: ",
            "MCP connection failed: ",
            "Transport error: ",
            "Internal error: ",
            "Server error: ",
            "Invalid response from MCP server",
        ]
        for prefix in prefixes {
            if text.hasPrefix(prefix) {
                return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    static func cleanMessage(_ message: String) -> String {
        message
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func ensurePeriod(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") {
            return trimmed
        }
        return trimmed + "."
    }

    static func hostGuess(from raw: String) -> String? {
        // "Could not connect to the server." has no host; skip.
        let pattern = #"https?://([^/\s]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        guard let match = regex.firstMatch(in: raw, options: [], range: range),
              match.numberOfRanges >= 2,
              let hostRange = Range(match.range(at: 1), in: raw) else {
            return nil
        }
        return String(raw[hostRange])
    }

    private static func firstIntMatch(_ pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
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

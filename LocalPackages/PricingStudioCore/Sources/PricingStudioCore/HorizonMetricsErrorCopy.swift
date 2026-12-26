import Foundation

/// Typed Horizon `/api/v0` failures. Descriptions never include the API key.
public enum HorizonMetricsError: Error, Equatable, Sendable, LocalizedError {
    case missingApiKey
    case unauthorized
    case forbidden
    case notFound
    case rateLimited
    case httpError(statusCode: Int, message: String)
    case decodingError
    case networkError(String)

    public var errorDescription: String? {
        HorizonMetricsErrorCopy.display(self)
    }
}

/// Steward-facing copy for Horizon metrics reads. Raw JSON stays off the cards.
public enum HorizonMetricsErrorCopy {
    public static let missingApiKey = "Add a Horizon API key in Settings."
    public static let unauthorized = "Horizon API key was rejected — check the key in Settings."
    public static let forbidden = "This Horizon API key cannot read that organization."
    public static let notFound = "Horizon did not find that project or target."
    public static let rateLimited = "Horizon rate limit reached. Wait a moment and try again."
    public static let decodingError = "Horizon returned a response Pricing Studio could not read."
    public static let networkError = "Could not reach Horizon. Try again in a moment."
    public static let billingForbidden = "This Horizon key cannot read billing."
    public static let billingNotFound = "No Horizon billing record for this organization."
    public static let invoiceNotFound = "No upcoming Horizon invoice."

    public static func display(_ error: HorizonMetricsError) -> String {
        switch error {
        case .missingApiKey:
            return missingApiKey
        case .unauthorized:
            return unauthorized
        case .forbidden:
            return forbidden
        case .notFound:
            return notFound
        case .rateLimited:
            return rateLimited
        case .httpError(let statusCode, let message):
            let cleaned = display(message, fallback: "Horizon returned HTTP \(statusCode).")
            if cleaned == "Horizon returned HTTP \(statusCode)." {
                return cleaned
            }
            return "Horizon returned HTTP \(statusCode): \(ensurePeriod(cleaned))"
        case .decodingError:
            return decodingError
        case .networkError(let message):
            let cleaned = display(message, fallback: networkError)
            return cleaned
        }
    }

    public static func display(_ raw: String, fallback: String = networkError) -> String {
        let trimmed = redactSecrets(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        if containsJSONNoise(trimmed) {
            if let message = extractEmbeddedMessage(from: trimmed), !message.isEmpty {
                let cleaned = redactSecrets(cleanMessage(message))
                if !cleaned.isEmpty, !containsJSONNoise(cleaned) {
                    return cleaned
                }
            }
            return fallback
        }
        if trimmed.count > 160 { return fallback }
        return trimmed
    }

    public static func display(_ error: Error, fallback: String = networkError) -> String {
        if let horizon = error as? HorizonMetricsError {
            return display(horizon)
        }
        return display(error.localizedDescription, fallback: fallback)
    }

    /// Billing routes are often 403/404 for member keys and free plans.
    /// Keep that copy specific so the inspector never shows raw JSON.
    public static func billingDisplay(_ error: Error, invoice: Bool = false) -> String {
        if let horizon = error as? HorizonMetricsError {
            switch horizon {
            case .forbidden:
                return billingForbidden
            case .notFound:
                return invoice ? invoiceNotFound : billingNotFound
            default:
                return display(horizon)
            }
        }
        return display(error, fallback: invoice ? invoiceNotFound : billingNotFound)
    }

    /// Strip API keys and Bearer tokens from any string that might be shown or logged.
    public static func redactSecrets(_ text: String, apiKey: String? = nil) -> String {
        var cleaned = text
        if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                cleaned = cleaned.replacingOccurrences(of: trimmed, with: "[redacted]")
            }
        }
        cleaned = cleaned.replacingOccurrences(
            of: #"fmcp_[A-Za-z0-9_\-]+"#,
            with: "[redacted]",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(
            of: #"Bearer\s+\S+"#,
            with: "Bearer [redacted]",
            options: [.regularExpression, .caseInsensitive]
        )
        return cleaned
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

    static func ensurePeriod(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") {
            return trimmed
        }
        return trimmed + "."
    }
}

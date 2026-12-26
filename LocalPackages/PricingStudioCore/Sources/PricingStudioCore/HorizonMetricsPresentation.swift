import Foundation

/// Color-free tone for a Horizon deployment status badge.
public enum HorizonStatusTone: String, Equatable, Sendable {
    case positive
    case warning
    case negative
    case neutral
}

/// Compact labels for Horizon usage, deployments, and invoices.
public enum HorizonMetricsPresentation {

    public static func errorRatePercent(_ rate: Double) -> String {
        let clamped = max(0, rate)
        let percent = clamped * 100
        if percent == 0 { return "0%" }
        if percent >= 10 || percent == percent.rounded() {
            return String(format: "%.0f%%", percent)
        }
        return String(format: "%.1f%%", percent)
    }

    public static func p95Latency(_ milliseconds: Double) -> String {
        let ms = max(0, milliseconds)
        if ms >= 1000 {
            let seconds = ms / 1000
            if seconds >= 10 {
                return String(format: "%.0fs", seconds)
            }
            return String(format: "%.1fs", seconds)
        }
        if ms == ms.rounded() {
            return "\(Int(ms.rounded())) ms"
        }
        return String(format: "%.0f ms", ms)
    }

    public static func deploymentStatusLabel(_ status: String?) -> String {
        let trimmed = status?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "Unknown" }
        return trimmed.replacingOccurrences(of: "_", with: " ").capitalized
    }

    public static func deploymentStatusTone(_ status: String?) -> HorizonStatusTone {
        switch status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "succeeded":
            return .positive
        case "queued", "deploying":
            return .warning
        case "failed":
            return .negative
        case "superseded":
            return .neutral
        default:
            return .neutral
        }
    }

    /// Relative when recent, otherwise a dated stamp that always includes a 4-digit year.
    public static func timestampLabel(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let interval = now.timeIntervalSince(date)
        if interval >= 0, interval < 60 {
            return "just now"
        }
        if interval >= 0, interval < 3600 {
            let minutes = Int(interval / 60)
            return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        }
        if interval >= 0, interval < 86_400 {
            let hours = Int(interval / 3600)
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        }
        return datedLabel(date)
    }

    public static func datedLabel(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: date)
    }

    public static func invoiceAmountUSD(_ amountDue: String) -> String {
        let trimmed = amountDue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "—" }
        let numeric = trimmed.replacingOccurrences(of: "[^0-9.\\-]", with: "", options: .regularExpression)
        guard let value = Double(numeric) else { return trimmed }
        return VendorSpend.formatUSD(value)
    }

    public static func billingPlanLabel(_ plan: String) -> String {
        let trimmed = plan.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "—" }
        return trimmed.replacingOccurrences(of: "_", with: " ").capitalized
    }

    public static func invoiceStatusLabel(_ status: String) -> String {
        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "—" }
        return trimmed.replacingOccurrences(of: "_", with: " ").capitalized
    }

    public static func compactCount(_ value: Int) -> String {
        if abs(value) >= 10_000 {
            return String(format: "%.1fk", Double(value) / 1000)
        }
        return "\(value)"
    }
}

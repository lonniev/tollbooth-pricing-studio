import Foundation

/// Compact labels for the Patron Active Grants pane.
public enum ActiveGrantsPresentation {
    public static func shortNpub(_ npub: String) -> String {
        let trimmed = npub.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 20 else { return trimmed }
        return "\(trimmed.prefix(12))…\(trimmed.suffix(6))"
    }

    public static func holderTitle(_ grant: HolderGrant) -> String {
        let label = grant.clientLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !label.isEmpty { return label }
        if let origin = grant.origin?.trimmingCharacters(in: .whitespacesAndNewlines), !origin.isEmpty {
            return origin
        }
        return shortNpub(grant.holderId)
    }

    public static func shortUserAgent(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= 42 { return trimmed }
        return String(trimmed.prefix(40)) + "…"
    }

    public static func peerTitle(npub: String, friendlyName: String?) -> String {
        if let friendlyName {
            let trimmed = friendlyName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return shortNpub(npub)
    }

    /// Compact `Granted` / `Expires` stamp. Missing or non-positive epochs
    /// (including the pre-0.146.0 `granted_at = 0` backfill) are unknown and
    /// omitted. Expiry status is appended only for expiration captions.
    public static func epochCaption(_ epoch: Int?, prefix: String, now: Date = Date()) -> String? {
        guard let epoch, epoch > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(epoch))
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy, HH:mm"
        let stamp = formatter.string(from: date)
        if prefix == "Expires", date < now {
            return "\(prefix) \(stamp) · expired"
        }
        return "\(prefix) \(stamp)"
    }

    public static func grantCountLabel(holders: Int, peers: Int) -> String {
        let total = holders + peers
        if total == 0 { return "0" }
        var parts: [String] = []
        if holders > 0 { parts.append("\(holders) proxy") }
        if peers > 0 { parts.append("\(peers) peer") }
        return parts.joined(separator: " · ")
    }

    public static func selectedCountLabel(_ count: Int) -> String {
        count == 1 ? "1 selected" : "\(count) selected"
    }

    public static func revokeFeedback(revokedCount: Int, failedOperators: Int) -> String {
        if revokedCount == 0 && failedOperators > 0 {
            return revokeFailedSummary(failedOperators)
        }
        let noun = revokedCount == 1 ? "grant" : "grants"
        if failedOperators == 0 {
            return "Revoked \(revokedCount) \(noun)"
        }
        return "Revoked \(revokedCount) \(noun); \(failedOperators) operator\(failedOperators == 1 ? "" : "s") failed"
    }

    public static func revokeFailedSummary(_ failedOperators: Int) -> String {
        failedOperators == 1 ? "Couldn't revoke grants" : "Couldn't revoke grants on \(failedOperators) operators"
    }
}

import Foundation

/// Copy and formatting for the compact Patron detail header.
public enum PatronDetailPresentation: Sendable {
    /// `Created: MM/dd yyyy HH:mm zzz` in the given time zone.
    public static func createdCaption(
        addedAt: Date,
        timeZone: TimeZone = .current,
        locale: Locale = Locale(identifier: "en_US_POSIX")
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM/dd yyyy HH:mm zzz"
        return "Created: \(formatter.string(from: addedAt))"
    }

    /// `npub` alone, or `npub (nip-05)` when the patron has a NIP-05 address.
    public static func identityLine(npub: String, nip05: String?) -> String {
        let trimmed = nip05?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return npub }
        return "\(npub) (\(trimmed))"
    }

    public static func nsecAccessibilityLabel(hasNsec: Bool) -> String {
        hasNsec ? "nsec stored in Keychain" : "No nsec stored in Keychain"
    }

    public static func nsecSymbolName(hasNsec: Bool) -> String {
        hasNsec ? "lock.shield.fill" : "lock.slash"
    }
}

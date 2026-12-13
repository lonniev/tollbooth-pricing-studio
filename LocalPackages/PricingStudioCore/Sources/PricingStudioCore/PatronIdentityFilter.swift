import Foundation

/// One npub/nsec pair read from the Keychain, before it is checked.
public struct PatronIdentityCandidate: Equatable, Sendable {
    public let npub: String
    public let nsec: String

    public init(npub: String, nsec: String) {
        self.npub = npub
        self.nsec = nsec
    }
}

/// A pair whose nsec derives the same public key the npub declares.
public struct VerifiedPatronIdentity: Equatable, Sendable {
    public let npub: String
    public let nsec: String
    public let publicKeyHex: String

    public init(npub: String, nsec: String, publicKeyHex: String) {
        self.npub = npub
        self.nsec = nsec
        self.publicKeyHex = publicKeyHex
    }
}

/// Identities safe to sign with, and how many stored pairs were not.
public struct PatronIdentitySelection: Equatable, Sendable {
    public let kept: [VerifiedPatronIdentity]
    public let skippedInvalidCount: Int

    public init(kept: [VerifiedPatronIdentity], skippedInvalidCount: Int) {
        self.kept = kept
        self.skippedInvalidCount = skippedInvalidCount
    }

    /// A diagnostic with no key material. Nil when nothing was skipped.
    public var diagnosticNote: String? {
        PatronIdentityFilter.diagnosticNote(skippedInvalidCount: skippedInvalidCount)
    }
}

/// Drops Keychain pairs whose secret does not belong to the declared npub.
///
/// A mismatched pair still parses. Signing with it puts the npub's hex on a
/// NIP-98 event the nsec cannot have signed, and Watchifier answers
/// `401 {"error":"bad signature"}` for every call that uses that key.
/// Derivation stays with the caller (`NostrKeyService`); this type only compares.
public enum PatronIdentityFilter {

    public static func select(
        _ candidates: [PatronIdentityCandidate],
        publicKeyHexFromNpub: (String) -> String?,
        publicKeyHexFromNsec: (String) -> String?
    ) -> PatronIdentitySelection {
        var kept: [VerifiedPatronIdentity] = []
        var skipped = 0
        for candidate in candidates {
            guard let declared = normalized(publicKeyHexFromNpub(candidate.npub)),
                  let derived = normalized(publicKeyHexFromNsec(candidate.nsec)),
                  declared == derived else {
                skipped += 1
                continue
            }
            kept.append(VerifiedPatronIdentity(
                npub: candidate.npub,
                nsec: candidate.nsec,
                publicKeyHex: derived
            ))
        }
        return PatronIdentitySelection(kept: kept, skippedInvalidCount: skipped)
    }

    /// Count only. The note never includes an npub or an nsec.
    public static func diagnosticNote(skippedInvalidCount: Int) -> String? {
        switch skippedInvalidCount {
        case ..<1:
            return nil
        case 1:
            return "Skipped 1 saved key whose secret does not match its public key."
        default:
            return "Skipped \(skippedInvalidCount) saved keys whose secrets do not match their public keys."
        }
    }

    private static func normalized(_ hex: String?) -> String? {
        guard let hex else { return nil }
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

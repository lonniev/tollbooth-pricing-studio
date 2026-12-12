import Foundation

/// Keychain groups the iPhone and the independent Watch share.
///
/// `$(AppIdentifierPrefix)` in the entitlements files is Team `JHPQNMW73Z`
/// plus a dot. The suffix matches `keychain-access-groups` in
/// `PricingStudio.entitlements` and `PricingStudioWatch.entitlements`.
public enum PatronKeychain {

    /// Group both apps may read. The iPhone writes the Patron nsec here.
    /// The Watch reads it from here and nowhere else.
    public static let sharedAccessGroup = "JHPQNMW73Z.com.tollbooth.dpyc.PricingStudio.shared"

    /// The iOS app's application-identifier group. Builds from before
    /// Keychain Sharing stored the Patron nsec here, with no access group
    /// set on the query, because this group was the default.
    public static let legacyIOSAccessGroup = "JHPQNMW73Z.com.tollbooth.dpyc.PricingStudio"
}

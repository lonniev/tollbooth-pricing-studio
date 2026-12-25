import Foundation

/// Why an Authority owner-read is happening. Automatic loads honor the
/// Authority's hourly snapshot cache; explicit user actions skip it.
public enum AuthorityReadKind: String, Sendable, Equatable {
    /// First paint, `.task` appear, and the topology vitals poll.
    case automatic
    /// The user tapped Refresh (or Retry) on a pane.
    case manual
    /// Secure Courier stored secrets, a per-row Set/Rotate landed, or
    /// credentials were forgotten — cached `configured: false` is stale.
    case credentialsChanged
}

/// Maps a read kind onto `network_vendor_spend`'s `force_refresh` flag.
/// `network_persistence_health` has no hourly cache and no such argument;
/// a credentials-changed reload still re-reads it live.
public enum AuthorityReadRefresh: Sendable {
    public static func forceRefresh(for kind: AuthorityReadKind) -> Bool {
        switch kind {
        case .automatic:
            return false
        case .manual, .credentialsChanged:
            return true
        }
    }
}

/// Session flag so a courier delivery that lands while Network Topology is
/// off-screen still force-refreshes vendor spend the next time the canvas
/// polls. Views also listen for ``notification`` to reload immediately.
@MainActor
public final class AuthorityReadInvalidation {
    public static let shared = AuthorityReadInvalidation()
    public static let notification = Notification.Name("dpyc.authorityCredentialsChanged")

    public private(set) var epoch = 0
    private var pendingForceVendorRefresh = false

    public init() {}

    public func noteCredentialsChanged() {
        epoch += 1
        pendingForceVendorRefresh = true
        NotificationCenter.default.post(name: Self.notification, object: nil)
    }

    /// True once after ``noteCredentialsChanged()``. The topology poll uses
    /// this so the first automatic load after a delivery still skips the
    /// Authority's one-hour vendor-spend cache.
    public func consumePendingForceVendorRefresh() -> Bool {
        let pending = pendingForceVendorRefresh
        pendingForceVendorRefresh = false
        return pending
    }

    /// Drop a pending force without reading vendor spend — used when a
    /// visible canvas already force-refreshed in response to the same event.
    public func clearPendingForceVendorRefresh() {
        pendingForceVendorRefresh = false
    }
}

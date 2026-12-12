import Foundation

/// What may interrupt the person, for Nostr traffic and Allow Access.
///
/// Two switches, deliberately separate:
///
/// - A global mode, stored under the same `dm.notificationMode` key the app
///   has always used. Existing `off`, `deduplicated`, and `all_relays` values
///   keep their meaning. `approvals_only` is the mode that posts Allow Access
///   and stays quiet for ordinary DMs.
/// - A per-identity mute, keyed by npub. Muting silences that identity's
///   ordinary DM banners and drops it from the app-icon badge. It does not
///   silence Allow Access. Global Off is what silences everything, approvals
///   included.
///
/// Muting never touches background sync or the in-app unread envelope. The
/// conversation is still there when the app opens; it just doesn't interrupt.
public enum NostrNotificationPreferences {

    // MARK: - Global mode

    /// UserDefaults key. Do not rename: installed copies already store a mode
    /// here, and an unknown or missing value means deduplicated.
    public static let modeDefaultsKey = "dm.notificationMode"

    public enum Mode: String, CaseIterable, Sendable, Equatable {
        case off = "off"
        case deduplicated = "deduplicated"
        case allRelays = "all_relays"
        case approvalsOnly = "approvals_only"

        public var label: String {
            switch self {
            case .off: "Off"
            case .deduplicated: "Deduplicated"
            case .allRelays: "All Relays"
            case .approvalsOnly: "Approvals Only"
            }
        }

        public var description: String {
            switch self {
            case .off: "Silence every banner, including Allow Access."
            case .deduplicated: "One banner per message. Recommended."
            case .allRelays: "A banner for every relay delivery."
            case .approvalsOnly: "Allow Access only. Ordinary DMs stay quiet."
            }
        }
    }

    /// Which kind of banner a posting path is about to raise.
    public enum BannerKind: Sendable, Equatable {
        /// Ordinary DM traffic, including a courier text copy's count banner.
        case traffic
        /// The actionable Allow Access banner.
        case approval
    }

    /// How a batch of event ids is narrowed before any banner is built.
    /// Approvals Only still deduplicates: the approval has to be found in the
    /// fresh set, and a replay must not raise it twice.
    public enum ArrivalDedup: Sendable, Equatable {
        case suppressAll
        case everyDelivery
        case once
    }

    public static func mode(in defaults: UserDefaults = .standard) -> Mode {
        guard let raw = defaults.string(forKey: modeDefaultsKey),
              let mode = Mode(rawValue: raw) else {
            return .deduplicated
        }
        return mode
    }

    public static func setMode(_ mode: Mode, in defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: modeDefaultsKey)
    }

    public static func arrivalDedup(for mode: Mode) -> ArrivalDedup {
        switch mode {
        case .off: return .suppressAll
        case .allRelays: return .everyDelivery
        case .deduplicated, .approvalsOnly: return .once
        }
    }

    /// Whether this banner should be posted.
    ///
    /// Global Off silences traffic and approvals. Approvals Only posts
    /// approvals and suppresses traffic. A per-identity mute suppresses
    /// traffic only — Allow Access still posts, in every mode except Off.
    ///
    /// `approvalsOnWatch` is the iPhone/iPad switch that hands Allow Access
    /// to the independent watchOS app. When it is true, this device does not
    /// post Allow Access banners. Ordinary DM banners keep the mode and mute
    /// rules. The default is false, so existing callers are unchanged.
    public static func shouldPostBanner(
        _ kind: BannerKind,
        mode: Mode,
        actorMuted: Bool,
        approvalsOnWatch: Bool = false
    ) -> Bool {
        if kind == .approval, approvalsOnWatch {
            return false
        }
        switch mode {
        case .off:
            return false
        case .approvalsOnly:
            return kind == .approval
        case .deduplicated, .allRelays:
            switch kind {
            case .approval: return true
            case .traffic: return !actorMuted
            }
        }
    }

    // MARK: - Per-identity mute

    private static let mutedKey = "notifications.mutedNpubs"

    /// The set of npubs the user has silenced for ordinary DM banners.
    /// Stored as an array (UserDefaults has no native Set), read back as a
    /// Set for O(1) membership tests.
    private static func mutedSet(in defaults: UserDefaults) -> Set<String> {
        let stored = defaults.array(forKey: mutedKey) as? [String] ?? []
        return Set(stored)
    }

    private static func store(_ set: Set<String>, in defaults: UserDefaults) {
        defaults.set(Array(set), forKey: mutedKey)
    }

    /// True when this npub should still post ordinary DM banners and
    /// contribute to the app-icon badge. Allow Access is not gated here.
    public static func isEnabled(npub: String, defaults: UserDefaults = .standard) -> Bool {
        !mutedSet(in: defaults).contains(npub)
    }

    public static func isMuted(npub: String, defaults: UserDefaults = .standard) -> Bool {
        mutedSet(in: defaults).contains(npub)
    }

    /// Enable (`true`) or silence (`false`) ordinary DM banners for one npub.
    public static func setEnabled(
        _ enabled: Bool,
        npub: String,
        defaults: UserDefaults = .standard
    ) {
        var set = mutedSet(in: defaults)
        if enabled {
            set.remove(npub)
        } else {
            set.insert(npub)
        }
        store(set, in: defaults)
    }
}

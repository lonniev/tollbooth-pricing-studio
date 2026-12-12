import Foundation

/// How one of the user's devices wakes another so it can drain relays.
///
/// The wake is silent on purpose. A visible alert — the old
/// "🔒 Secure Courier message" padlock, with the default sound — mirrors to
/// the Apple Watch beside the Allow Access banner the drain posts locally.
/// Dismissing that first banner often takes the second with it. A
/// content-available push carries no alert, no sound, and no record fields;
/// the drain's own notification is the only one the person sees.
public enum SilentPeerWake: Sendable {

    /// No banner text. Nil is the absence of an alert, not an empty one.
    public static let alertBody: String? = nil

    /// No sound. A sound is a second tap on the wrist for a push that is
    /// only there to wake the phone.
    public static let soundName: String? = nil

    /// The push exists to give iOS a background execution slot.
    public static let contentAvailable = true

    /// Mutable content invites a notification-service extension to display
    /// something. There is no extension, and nothing here should be shown.
    public static let mutableContent = false

    /// Record fields the wake must not carry. The draining device reads the
    /// relays itself; a payload that names an npub is how the old alert
    /// looked like a message.
    public static let desiredKeys: [String] = []
}

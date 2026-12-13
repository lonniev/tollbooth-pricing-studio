import Foundation

/// Which screen the Watch shows for Grant Proxy.
///
/// One pending request is the decision itself. The queue exists only when
/// two or more are waiting. A grant or a decline holds the confirmation
/// before All Clear, so a refresh that returns an empty queue cannot skip it.
public enum WatchRootScreen: Equatable, Sendable {
    case loading
    case pairing
    case decision
    case queue
    case confirmation
    case notice
    case allClear
}

public enum WatchRootRouting {

    /// `faceNotice` and `outcomeNote` are the strings already on the center.
    /// An empty notice is treated as none. A pending request wins over a
    /// confirmation: the wrist still has something to decide.
    ///
    /// All Clear requires `hasCompletedRefresh`. Identities can be loaded
    /// (a registration finished) while the first `GET /pending` is still
    /// out. That used to take the All Clear branch for several seconds
    /// after a notification tap.
    public static func screen(
        pairingNeeded: Bool,
        hasLoadedIdentities: Bool,
        hasCompletedRefresh: Bool,
        itemCount: Int,
        outcomeNote: String?,
        faceNotice: String?
    ) -> WatchRootScreen {
        if pairingNeeded { return .pairing }
        if itemCount >= 2 { return .queue }
        if itemCount == 1 { return .decision }
        if let outcomeNote, WatchAllowAccessFace.isDecision(outcomeNote) {
            return .confirmation
        }
        let notice = faceNotice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !notice.isEmpty { return .notice }
        if !hasCompletedRefresh || !hasLoadedIdentities {
            return .loading
        }
        return .allClear
    }
}

/// How long a Grant or Decline sentence stays on the face.
///
/// `refresh()` runs when the app becomes active and when a wake arrives.
/// Those calls share one in-flight poll, so a burst of them cannot clear
/// this hold early or hammer Watchifier. Without the hold, a refresh would
/// clear `outcomeNote` in the same turn as the tap and the wrist would
/// jump straight to All Clear.
public struct WatchOutcomeHold: Equatable, Sendable {
    /// Long enough to read one sentence on a watch, short enough that All
    /// Clear is the resting face. Kept inside the 2–3 second window.
    public static let visibleFor: TimeInterval = 3

    public let text: String
    public let until: Date

    public init(text: String, now: Date, visibleFor: TimeInterval = WatchOutcomeHold.visibleFor) {
        self.text = text
        self.until = now.addingTimeInterval(visibleFor)
    }

    /// The note a refresh may leave on the face. Nil once `until` has passed,
    /// so All Clear can take the screen. A refresh that returns during the
    /// hold keeps `text`.
    public static func retainedNote(_ hold: WatchOutcomeHold?, now: Date) -> String? {
        guard let hold, now < hold.until else { return nil }
        return hold.text
    }
}

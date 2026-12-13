import Foundation

/// What Grant Proxy should do with the sentence already on the face.
public enum WatchFaceUpdate: Equatable, Sendable {
    /// A cancelled poll, or a poll that learned nothing. Leave the sentence.
    case unchanged
    /// The bridge answered, or a loaded grant must stay. Drop the outage.
    case clear
    /// Show this plain sentence. The raw Watchifier text is not in it.
    case show(String)
}

/// Whether the Watch should schedule another try.
public enum WatchFollowUp: Equatable, Sendable {
    /// The bridge answered, or there is nothing to retry.
    case recovered
    /// A transport blip, or a poll that was cancelled before it could answer.
    case retryTransport
    /// Sign-in, decoding, or another failure retrying will not fix.
    case terminal
}

/// Decides the Grant Proxy sentence after a poll or a registration.
///
/// A transport error is an outage only when every key failed and the wrist
/// has nothing loaded. One key's blip must not cover another key's grant,
/// and it must not cover a grant that is already on screen. Cancellation
/// never produces a sentence: the caller leaves those out of `failed`.
public enum WatchPollPresentation {

    /// A poll that heard back from no key must not replace grants already on
    /// the wrist. Nil means keep the loaded items. An empty array means a
    /// key answered and the queue is empty.
    public static func replacementItems<Item>(
        successfulKeyCount: Int,
        merged: [Item]
    ) -> [Item]? {
        guard successfulKeyCount > 0 else { return nil }
        return merged
    }

    public static func faceUpdate(
        failed: [WatchKeyFault],
        successfulKeyCount: Int,
        loadedItemCount: Int
    ) -> WatchFaceUpdate {
        if failed.isEmpty {
            if successfulKeyCount > 0 { return .clear }
            return .unchanged
        }
        let transientOnly = failed.allSatisfy { $0.kind == .transient }
        if transientOnly {
            if successfulKeyCount > 0 || loadedItemCount > 0 { return .clear }
            let sentence = WatchAllowAccessFace.message(forTechnical: failed.map(\.message))
            return .show(sentence)
        }
        return .show(WatchAllowAccessFace.message(forTechnical: failed.map(\.message)))
    }

    public static func followUp(
        successfulKeyCount: Int,
        failed: [WatchKeyFault],
        cancelledCount: Int
    ) -> WatchFollowUp {
        if successfulKeyCount > 0 { return .recovered }
        let hasTerminal = failed.contains { $0.kind == .terminal }
        let hasTransient = failed.contains { $0.kind == .transient }
        if hasTransient || (cancelledCount > 0 && !hasTerminal) {
            return .retryTransport
        }
        if hasTerminal { return .terminal }
        return .recovered
    }
}

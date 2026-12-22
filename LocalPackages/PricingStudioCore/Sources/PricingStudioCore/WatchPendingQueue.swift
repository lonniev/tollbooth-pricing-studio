import Foundation

/// Every still-pending Allow Access wrap the Watch has loaded.
///
/// A Watchifier push names one wrap, and `WatchPendingFocus` remembers that
/// name so the tap can open it. The queue is the rest of `GET /pending`.
/// A later push does not drop an earlier wrap. Grant or Decline of one wrap
/// leaves every other wrap that is still pending. All Clear is only an empty
/// queue after those decisions.
public enum WatchPendingQueue {

    /// One loaded wrap. The Watch maps this onto its decrypted row; tests
    /// use the ids alone.
    public struct Entry: Equatable, Sendable {
        public let eventId: String
        public let ownerNpub: String

        public init(eventId: String, ownerNpub: String) {
            self.eventId = eventId
            self.ownerNpub = ownerNpub
        }
    }

    /// Union by event id. Incoming replaces the same id. Resolved ids drop.
    /// Existing order is kept, then wraps that were not already loaded.
    public static func merging<Item>(
        existing: [Item],
        incoming: [Item],
        eventId: (Item) -> String,
        hiding resolved: WatchResolvedEvents = WatchResolvedEvents(),
        now: Date = Date()
    ) -> [Item] {
        var next: [Item] = []
        var indexById: [String: Int] = [:]
        for item in existing + incoming {
            let id = canonical(eventId(item))
            guard !id.isEmpty, !resolved.contains(id, now: now) else { continue }
            if let index = indexById[id] {
                next[index] = item
            } else {
                indexById[id] = next.count
                next.append(item)
            }
        }
        return next
    }

    /// Drop the wrap that was granted or declined. Every other wrap stays.
    public static func removing<Item>(
        _ eventId: String,
        from queue: [Item],
        id: (Item) -> String
    ) -> [Item] {
        let target = canonical(eventId)
        guard !target.isEmpty else { return queue }
        return queue.filter { canonical(id($0)) != target }
    }

    /// A poll that fetched `fetchedOwners` replaces those owners' rows.
    /// Rows whose owner was not in this pass stay, unless that id is resolved.
    /// A resume that skipped the recipient must not drop the recipient's
    /// earlier wraps.
    public static func applyingPoll<Item>(
        existing: [Item],
        fetchedOwners: Set<String>,
        incoming: [Item],
        ownerNpub: (Item) -> String,
        eventId: (Item) -> String,
        hiding resolved: WatchResolvedEvents = WatchResolvedEvents(),
        now: Date = Date()
    ) -> [Item] {
        let kept = existing.filter { item in
            let owner = ownerNpub(item)
            guard !fetchedOwners.contains(owner) else { return false }
            let id = canonical(eventId(item))
            return !id.isEmpty && !resolved.contains(id, now: now)
        }
        return merging(
            existing: kept,
            incoming: incoming,
            eventId: eventId,
            hiding: resolved,
            now: now
        )
    }

    /// The wraps a focused `GET /pending` returned, including ones the push
    /// did not name. Filtering to the named id is what hid the earlier request.
    public static func keepingEveryPending<Item>(
        _ incoming: [Item],
        hiding resolved: WatchResolvedEvents = WatchResolvedEvents(),
        now: Date = Date(),
        eventId: (Item) -> String
    ) -> [Item] {
        merging(existing: [], incoming: incoming, eventId: eventId, hiding: resolved, now: now)
    }

    private static func canonical(_ eventId: String) -> String {
        eventId.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

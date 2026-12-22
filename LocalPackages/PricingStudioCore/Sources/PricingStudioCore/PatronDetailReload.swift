import Foundation

/// Identity and cache rules for the Patron detail pane.
///
/// The compact header reads the selected `Patron` on every render, so it
/// updates as soon as the sidebar selection changes. The panes underneath
/// keep their own state: invoice history is stored per cashier npub, NWC
/// rows live in view `@State`, and a slow load for the previous patron can
/// finish after the selection has already moved. These helpers say when
/// that leftover data is still safe to show.
public enum PatronDetailReload: Sendable {
    /// SwiftUI view identity for the Patron detail canvas and its tabs.
    public static func viewIdentity(patronNpub: String) -> String {
        patronNpub
    }

    /// True when the detail pane must drop the previous patron's data
    /// and load `nextNpub`.
    public static func selectionChanged(from previousNpub: String?, to nextNpub: String?) -> Bool {
        previousNpub != nextNpub
    }

    /// Invoice history keyed by cashier is only safe to show for the
    /// patron it was fetched for.
    public static func canShowInvoiceHistory(loadedFor: String?, viewing: String) -> Bool {
        loadedFor == viewing
    }

    /// NWC rows cached in the pane are only safe to show for the patron
    /// they were loaded for.
    public static func canShowNWCEntries(loadedFor: String?, viewing: String) -> Bool {
        loadedFor == viewing
    }
}

/// Generation token so a slow load for the previous patron cannot overwrite
/// the newly selected patron's account data.
public struct PatronAccountLoadGate: Equatable, Sendable {
    public private(set) var npub: String?
    public private(set) var generation: Int = 0

    public init() {}

    /// Show `npub`. Increments the generation only when the actor changes,
    /// so a pull-to-refresh of the same patron does not cancel itself.
    /// Passing `nil` clears the pane.
    @discardableResult
    public mutating func activate(npub: String?) -> Int {
        if self.npub != npub {
            self.npub = npub
            generation += 1
        }
        return generation
    }

    public func accepts(npub: String, generation: Int) -> Bool {
        self.npub == npub && self.generation == generation
    }
}

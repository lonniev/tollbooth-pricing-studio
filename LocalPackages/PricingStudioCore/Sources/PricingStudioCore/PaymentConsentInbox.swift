import Foundation

/// One decrypted DM as the consent drain sees it.
public struct PaymentConsentSighting: Equatable, Sendable {
    public var eventId: String
    public var createdAt: Int
    public var isConsent: Bool

    public init(eventId: String, createdAt: Int, isConsent: Bool) {
        self.eventId = eventId
        self.createdAt = createdAt
        self.isConsent = isConsent
    }
}

/// Durable record of Watch consent gift-wrap event IDs already executed.
///
/// `request_id` ledgering stops a second `pay_invoice`. This store stops the
/// same wrap from being handled again after a relay replay, and it is the
/// reason a consent can still run after the DM watermark has moved past it.
public struct PaymentConsentEventStore: Equatable, Sendable {
    public static let maxCount = 500

    public private(set) var ids: [String]

    public init(ids: [String] = []) {
        self.ids = ids
    }

    public func contains(_ eventId: String) -> Bool {
        let id = eventId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return false }
        return ids.contains(id)
    }

    public mutating func markProcessed(_ eventId: String) {
        let id = eventId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !ids.contains(id) else { return }
        ids.append(id)
        if ids.count > Self.maxCount {
            ids.removeFirst(ids.count - Self.maxCount)
        }
    }
}

/// Selects Watch consents the iPhone still owes a payment or a signed reply,
/// and keeps the DM watermark from jumping over one that has not run.
public enum PaymentConsentInbox: Sendable {

    /// Consents whose wrap ID is not yet processed. Timestamp vs watermark is
    /// ignored: a newer non-consent DM must not hide an older consent.
    public static func pending(
        sightings: [PaymentConsentSighting],
        processed: PaymentConsentEventStore
    ) -> [PaymentConsentSighting] {
        var seen = Set<String>()
        var pending: [PaymentConsentSighting] = []
        for sighting in sightings where sighting.isConsent {
            let id = sighting.eventId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !processed.contains(id), seen.insert(id).inserted else { continue }
            pending.append(sighting)
        }
        return pending
    }

    /// Next watermark after a drain.
    ///
    /// Advances to the newest sighting, then holds strictly before the oldest
    /// consent that is still unprocessed so a later poll whose `since` filter
    /// is the watermark cannot skip that wrap. Never moves backwards.
    public static func watermark(
        current: Int,
        sightings: [PaymentConsentSighting],
        processed: PaymentConsentEventStore
    ) -> Int {
        let newest = sightings.map(\.createdAt).max() ?? current
        var next = max(current, newest)
        if let oldestPending = pending(sightings: sightings, processed: processed)
            .map(\.createdAt)
            .min() {
            next = min(next, oldestPending - 1)
        }
        return max(current, next)
    }
}

/// Background drain plan: which consents to execute, and where the watermark
/// may sit after they have been attempted.
public struct PaymentConsentDrainPlan: Equatable, Sendable {
    public var pending: [PaymentConsentSighting]
    public var watermarkAfterSuccess: Int

    public init(pending: [PaymentConsentSighting], watermarkAfterSuccess: Int) {
        self.pending = pending
        self.watermarkAfterSuccess = watermarkAfterSuccess
    }
}

public enum PaymentConsentBackgroundDrain: Sendable {
    /// Plan one drain. Pending consents include wraps at or behind `watermark`.
    public static func plan(
        sightings: [PaymentConsentSighting],
        watermark: Int,
        processed: PaymentConsentEventStore
    ) -> PaymentConsentDrainPlan {
        let pending = PaymentConsentInbox.pending(sightings: sightings, processed: processed)
        var after = processed
        for consent in pending {
            after.markProcessed(consent.eventId)
        }
        let next = PaymentConsentInbox.watermark(
            current: watermark,
            sightings: sightings,
            processed: after
        )
        return PaymentConsentDrainPlan(pending: pending, watermarkAfterSuccess: next)
    }
}

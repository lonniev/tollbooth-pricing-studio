import DPYCAuthKit
import Foundation

/// One `payment_approval_response` the patron device is about to gift-wrap.
public struct PaymentApprovalPublishedResponse: Equatable, Sendable {
    public var requestId: String
    public var decision: PaymentApproval.Decision
    public var paymentHash: String
    public var preimage: String
    public var paidAt: Int
    public var error: String?
    public var operatorPubkeyHex: String
    public var rumorId: String
    public var content: String

    public init(
        requestId: String,
        decision: PaymentApproval.Decision,
        paymentHash: String,
        preimage: String = "",
        paidAt: Int = 0,
        error: String? = nil,
        operatorPubkeyHex: String,
        rumorId: String,
        content: String
    ) {
        self.requestId = requestId
        self.decision = decision
        self.paymentHash = paymentHash
        self.preimage = preimage
        self.paidAt = paidAt
        self.error = error
        self.operatorPubkeyHex = operatorPubkeyHex
        self.rumorId = rumorId
        self.content = content
    }
}

/// Gift-wraps and publishes a signed payment response. The app supplies the
/// patron key; tests record the payload.
public protocol PaymentApprovalResponding: Sendable {
    func publish(_ response: PaymentApprovalPublishedResponse) async
}

/// Records every response the processor asked to publish.
public actor RecordingPaymentApprovalPublisher: PaymentApprovalResponding {
    public private(set) var published: [PaymentApprovalPublishedResponse] = []

    public init() {}

    public func publish(_ response: PaymentApprovalPublishedResponse) async {
        published.append(response)
    }
}

public enum PaymentApprovalConsentResult: Equatable, Sendable {
    case ignored
    case alreadyHandled
    case settled
    case retryLater
}

/// Executes a patron-signed Watch consent on iPhone or iPad.
///
/// Missing or unparseable NWC publishes `decision: failed` instead of
/// returning silently. Event IDs and `request_id`s already handled are not
/// paid again.
public struct PaymentApprovalConsentProcessor: Sendable {
    public var ledger: PaymentApprovalLedger
    public var processedEvents: PaymentConsentEventStore

    private let store: any NWCStore
    private let client: NWCClient
    private let publisher: any PaymentApprovalResponding

    public init(
        store: any NWCStore,
        client: NWCClient,
        publisher: any PaymentApprovalResponding,
        ledger: PaymentApprovalLedger = PaymentApprovalLedger(),
        processedEvents: PaymentConsentEventStore = PaymentConsentEventStore()
    ) {
        self.store = store
        self.client = client
        self.publisher = publisher
        self.ledger = ledger
        self.processedEvents = processedEvents
    }

    /// Drain every pending consent in `dms`. Used by the background wake path.
    public mutating func drain(
        dms: [DecryptedDM],
        patronNpub: String,
        patronPubkeyHex: String,
        now: Date = Date()
    ) async {
        let sightings = dms.map { dm in
            PaymentConsentSighting(
                eventId: dm.rawEventId,
                createdAt: Int(dm.createdAt.timeIntervalSince1970),
                isConsent: PaymentApproval.isConsentTraffic(content: dm.content, tags: dm.tags)
            )
        }
        let pendingIds = Set(
            PaymentConsentInbox.pending(sightings: sightings, processed: processedEvents)
                .map(\.eventId)
        )
        for dm in dms where pendingIds.contains(dm.rawEventId) {
            _ = await process(
                dm: dm,
                patronNpub: patronNpub,
                patronPubkeyHex: patronPubkeyHex,
                now: now
            )
        }
    }

    public mutating func process(
        dm: DecryptedDM,
        patronNpub: String,
        patronPubkeyHex: String,
        now: Date = Date()
    ) async -> PaymentApprovalConsentResult {
        guard PaymentApproval.isConsentTraffic(content: dm.content, tags: dm.tags) else {
            return .ignored
        }
        if processedEvents.contains(dm.rawEventId) {
            return .alreadyHandled
        }
        guard let consent = PaymentApproval.verifiedConsent(
            content: dm.content,
            tags: dm.tags,
            sealPubkeyHex: dm.senderPubkeyHex,
            patronPubkeyHex: patronPubkeyHex
        ) else {
            processedEvents.markProcessed(dm.rawEventId)
            return .ignored
        }
        if ledger.isBlocked(consent.requestId) {
            processedEvents.markProcessed(dm.rawEventId)
            return .alreadyHandled
        }
        if consent.isExpired(now: now) {
            await publish(
                consent: consent,
                decision: .expired,
                error: "expired",
                rumorId: dm.messageId
            )
            ledger.settle(consent.requestId)
            processedEvents.markProcessed(dm.rawEventId)
            return .settled
        }

        guard ledger.begin(consent.requestId) else {
            processedEvents.markProcessed(dm.rawEventId)
            return .alreadyHandled
        }

        let resolution = PaymentApprovalWallet.resolve(
            store: store,
            patronNpub: patronNpub,
            walletId: nil
        )
        switch resolution {
        case .missing, .unparseable:
            let error = PaymentApprovalWallet.error(for: resolution) ?? PaymentApprovalWallet.missingError
            ledger.settle(consent.requestId)
            processedEvents.markProcessed(dm.rawEventId)
            await publish(
                consent: consent,
                decision: .failed,
                error: error,
                rumorId: dm.messageId
            )
            return .settled
        case .ready(_, let connection):
            do {
                let paid = try await client.payInvoice(
                    bolt11: consent.bolt11,
                    paymentHash: consent.paymentHash,
                    connection: connection
                )
                guard PaymentApproval.preimageMatches(
                    preimage: paid.preimage,
                    paymentHash: consent.paymentHash
                ) else {
                    ledger.settle(consent.requestId)
                    processedEvents.markProcessed(dm.rawEventId)
                    await publish(
                        consent: consent,
                        decision: .failed,
                        error: "preimage mismatch",
                        rumorId: dm.messageId
                    )
                    return .settled
                }
                ledger.settle(consent.requestId)
                processedEvents.markProcessed(dm.rawEventId)
                await publish(
                    consent: consent,
                    decision: .approved,
                    preimage: paid.preimage,
                    paidAt: Int(now.timeIntervalSince1970),
                    rumorId: dm.messageId
                )
                return .settled
            } catch {
                ledger.abandon(consent.requestId)
                let message = (error as? NWCFailure)?.errorDescription ?? error.localizedDescription
                await publish(
                    consent: consent,
                    decision: .failed,
                    error: message,
                    rumorId: dm.messageId
                )
                return .retryLater
            }
        }
    }

    private func publish(
        consent: PaymentApproval.Consent,
        decision: PaymentApproval.Decision,
        preimage: String = "",
        paidAt: Int = 0,
        error: String? = nil,
        rumorId: String
    ) async {
        let content = PaymentApproval.encodeResponse(
            requestId: consent.requestId,
            decision: decision,
            preimage: preimage,
            paymentHash: consent.paymentHash,
            paidAt: paidAt,
            error: error
        )
        await publisher.publish(
            PaymentApprovalPublishedResponse(
                requestId: consent.requestId,
                decision: decision,
                paymentHash: consent.paymentHash,
                preimage: preimage,
                paidAt: paidAt,
                error: error,
                operatorPubkeyHex: consent.operatorPubkeyHex,
                rumorId: rumorId,
                content: content
            )
        )
    }
}

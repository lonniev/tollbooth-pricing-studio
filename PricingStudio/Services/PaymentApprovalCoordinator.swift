import DPYCAuthKit
import Foundation
import PricingStudioCore

/// Executes Agentic Pay approvals on iPhone and iPad.
///
/// Chat Approve pays through NWC, then gift-wraps `payment_approval_response`
/// to the Agentic Pay operator. A Watch consent self-DM is verified (seal
/// pubkey MUST equal the patron), then paid the same way. The Watch never
/// holds NWC secrets.
@MainActor
final class PaymentApprovalCoordinator {
    static let shared = PaymentApprovalCoordinator()

    private let store: any NWCStore
    private let client: NWCClient
    private let dmService = NostrDMService()
    private var ledger: PaymentApprovalLedger
    private var processedConsentEvents: PaymentConsentEventStore
    private let ledgerKey = "paymentApproval.ledger"
    private let consentEventsKey = "paymentApproval.processedConsentEventIds"

    private init(
        store: any NWCStore = NWCKeychainStore(),
        client: NWCClient = NWCClient(makeTransport: { NWCStarscreamTransport() })
    ) {
        self.store = store
        self.client = client
        self.ledger = Self.loadLedger(key: "paymentApproval.ledger")
        self.processedConsentEvents = Self.loadConsentEvents(key: "paymentApproval.processedConsentEventIds")
    }

    func wallets(patronNpub: String) -> [NWCEntry] {
        (try? store.list(patronNpub: patronNpub)) ?? []
    }

    func preferredWallet(patronNpub: String) -> NWCEntry? {
        PaymentApprovalWallet.preferredEntry(in: wallets(patronNpub: patronNpub))
    }

    func ledgerStatus(requestId: String) -> PaymentApprovalLedger.Status? {
        ledger.status(of: requestId)
    }

    func processedConsentEventIds() -> Set<String> {
        Set(processedConsentEvents.ids)
    }

    /// Chat Approve. Dry-run replies without paying.
    func approve(
        request: PaymentApproval.Request,
        patronNpub: String,
        privateKeyHex: String,
        publicKeyHex: String,
        operatorPubkeyHex: String,
        rumorId: String,
        walletId: String?
    ) async -> String {
        if request.isExpired() {
            await sendResponse(
                request: request,
                decision: .expired,
                error: "expired",
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex,
                operatorPubkeyHex: operatorPubkeyHex,
                rumorId: rumorId
            )
            ledger.settle(request.requestId)
            persist()
            return "Expired"
        }
        if request.dryRun {
            await sendResponse(
                request: request,
                decision: .approved,
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex,
                operatorPubkeyHex: operatorPubkeyHex,
                rumorId: rumorId
            )
            ledger.settle(request.requestId)
            persist()
            return "Approved"
        }
        return await payAndRespond(
            requestId: request.requestId,
            bolt11: request.bolt11,
            paymentHash: request.paymentHash,
            expiresAt: request.expiresAt,
            patronNpub: patronNpub,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: operatorPubkeyHex,
            rumorId: rumorId,
            walletId: walletId
        )
    }

    func deny(
        request: PaymentApproval.Request,
        privateKeyHex: String,
        publicKeyHex: String,
        operatorPubkeyHex: String,
        rumorId: String
    ) async -> String {
        let decision: PaymentApproval.Decision = request.isExpired() ? .expired : .denied
        await sendResponse(
            request: request,
            decision: decision,
            error: decision == .expired ? "expired" : nil,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: operatorPubkeyHex,
            rumorId: rumorId
        )
        ledger.settle(request.requestId)
        persist()
        return decision == .expired ? "Expired" : "Denied"
    }

    /// Incoming Watch consent. Seal pubkey MUST equal the patron.
    func handleIncomingConsent(
        dm: DecryptedDM,
        patronNpub: String,
        privateKeyHex: String,
        publicKeyHex: String
    ) async {
        let publisher = PaymentApprovalCoordinatorPublisher(
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            dmService: dmService
        )
        var processor = PaymentApprovalConsentProcessor(
            store: store,
            client: client,
            publisher: publisher,
            ledger: ledger,
            processedEvents: processedConsentEvents
        )
        let result = await processor.process(
            dm: dm,
            patronNpub: patronNpub,
            patronPubkeyHex: publicKeyHex
        )
        ledger = processor.ledger
        processedConsentEvents = processor.processedEvents
        persist()
        if result == .ignored {
            TrafficLogger.shared.log(
                .error,
                label: "Payment consent",
                detail: "rejected or not a consent",
                npub: patronNpub
            )
        }
    }

    /// Drain pending Watch consents and wait until each payment or signed
    /// reply finishes. Background wakes must not return before this.
    func drainConsents(
        dms: [DecryptedDM],
        patronNpub: String,
        privateKeyHex: String,
        publicKeyHex: String
    ) async {
        for dm in dms where PaymentApproval.isConsentTraffic(content: dm.content, tags: dm.tags) {
            await handleIncomingConsent(
                dm: dm,
                patronNpub: patronNpub,
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex
            )
        }
    }

    private func payAndRespond(
        requestId: String,
        bolt11: String,
        paymentHash: String,
        expiresAt: Int,
        patronNpub: String,
        privateKeyHex: String,
        publicKeyHex: String,
        operatorPubkeyHex: String,
        rumorId: String,
        walletId: String?
    ) async -> String {
        if expiresAt > 0, expiresAt <= Int(Date().timeIntervalSince1970) {
            await sendRawResponse(
                requestId: requestId,
                decision: .expired,
                paymentHash: paymentHash,
                error: "expired",
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex,
                operatorPubkeyHex: operatorPubkeyHex,
                rumorId: rumorId
            )
            ledger.settle(requestId)
            persist()
            return "Expired"
        }
        guard ledger.begin(requestId) else { return "Already handled" }

        let resolution = PaymentApprovalWallet.resolve(
            store: store,
            patronNpub: patronNpub,
            walletId: walletId
        )
        switch resolution {
        case .missing, .unparseable:
            let error = PaymentApprovalWallet.error(for: resolution) ?? PaymentApprovalWallet.missingError
            ledger.settle(requestId)
            persist()
            await sendRawResponse(
                requestId: requestId,
                decision: .failed,
                paymentHash: paymentHash,
                error: error,
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex,
                operatorPubkeyHex: operatorPubkeyHex,
                rumorId: rumorId
            )
            return resolution == .unparseable ? "NWC connection could not be read" : "Add an NWC wallet"
        case .ready(_, let connection):
            do {
                let paid = try await client.payInvoice(
                    bolt11: bolt11,
                    paymentHash: paymentHash,
                    connection: connection
                )
                guard PaymentApproval.preimageMatches(preimage: paid.preimage, paymentHash: paymentHash) else {
                    ledger.settle(requestId)
                    persist()
                    await sendRawResponse(
                        requestId: requestId,
                        decision: .failed,
                        paymentHash: paymentHash,
                        error: "preimage mismatch",
                        privateKeyHex: privateKeyHex,
                        publicKeyHex: publicKeyHex,
                        operatorPubkeyHex: operatorPubkeyHex,
                        rumorId: rumorId
                    )
                    return "Payment proof did not match"
                }
                ledger.settle(requestId)
                persist()
                await sendRawResponse(
                    requestId: requestId,
                    decision: .approved,
                    preimage: paid.preimage,
                    paymentHash: paymentHash,
                    paidAt: Int(Date().timeIntervalSince1970),
                    privateKeyHex: privateKeyHex,
                    publicKeyHex: publicKeyHex,
                    operatorPubkeyHex: operatorPubkeyHex,
                    rumorId: rumorId
                )
                return "Paid"
            } catch {
                ledger.abandon(requestId)
                persist()
                let message = NWCLogRedaction.redact(
                    (error as? NWCFailure)?.errorDescription ?? error.localizedDescription
                )
                await sendRawResponse(
                    requestId: requestId,
                    decision: .failed,
                    paymentHash: paymentHash,
                    error: message,
                    privateKeyHex: privateKeyHex,
                    publicKeyHex: publicKeyHex,
                    operatorPubkeyHex: operatorPubkeyHex,
                    rumorId: rumorId
                )
                return message
            }
        }
    }

    private func sendResponse(
        request: PaymentApproval.Request,
        decision: PaymentApproval.Decision,
        preimage: String = "",
        paidAt: Int = 0,
        error: String? = nil,
        privateKeyHex: String,
        publicKeyHex: String,
        operatorPubkeyHex: String,
        rumorId: String
    ) async {
        await sendRawResponse(
            requestId: request.requestId,
            decision: decision,
            preimage: preimage,
            paymentHash: request.dryRun ? "" : request.paymentHash,
            paidAt: paidAt,
            error: error,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: operatorPubkeyHex,
            rumorId: rumorId
        )
    }

    private func sendRawResponse(
        requestId: String,
        decision: PaymentApproval.Decision,
        preimage: String = "",
        paymentHash: String,
        paidAt: Int = 0,
        error: String? = nil,
        privateKeyHex: String,
        publicKeyHex: String,
        operatorPubkeyHex: String,
        rumorId: String
    ) async {
        let publisher = PaymentApprovalCoordinatorPublisher(
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            dmService: dmService
        )
        let content = PaymentApproval.encodeResponse(
            requestId: requestId,
            decision: decision,
            preimage: preimage,
            paymentHash: paymentHash,
            paidAt: paidAt,
            error: error
        )
        await publisher.publish(
            PaymentApprovalPublishedResponse(
                requestId: requestId,
                decision: decision,
                paymentHash: paymentHash,
                preimage: preimage,
                paidAt: paidAt,
                error: error,
                operatorPubkeyHex: operatorPubkeyHex,
                rumorId: rumorId,
                content: content
            )
        )
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(ledger.records) {
            UserDefaults.standard.set(data, forKey: ledgerKey)
        }
        UserDefaults.standard.set(processedConsentEvents.ids, forKey: consentEventsKey)
    }

    private static func loadLedger(key: String) -> PaymentApprovalLedger {
        guard let data = UserDefaults.standard.data(forKey: key),
              let records = try? JSONDecoder().decode(
                [String: PaymentApprovalLedger.Status].self,
                from: data
              ) else {
            return PaymentApprovalLedger()
        }
        return PaymentApprovalLedger(records: records)
    }

    private static func loadConsentEvents(key: String) -> PaymentConsentEventStore {
        let ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        return PaymentConsentEventStore(ids: ids)
    }
}

/// Gift-wraps a payment response with the patron key and publishes it.
private struct PaymentApprovalCoordinatorPublisher: PaymentApprovalResponding {
    let privateKeyHex: String
    let publicKeyHex: String
    let dmService: NostrDMService

    func publish(_ response: PaymentApprovalPublishedResponse) async {
        do {
            try await dmService.sendDM(
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex,
                recipientPubkeyHex: response.operatorPubkeyHex,
                message: response.content,
                extraTags: PaymentApproval.replyTags(
                    requestId: response.requestId,
                    rumorId: response.rumorId
                )
            )
        } catch {
            await MainActor.run {
                TrafficLogger.shared.log(
                    .error,
                    label: "Payment reply",
                    detail: NWCLogRedaction.redact(error.localizedDescription)
                )
            }
        }
    }
}

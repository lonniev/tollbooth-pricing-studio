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
    private let ledgerKey = "paymentApproval.ledger"

    private init(
        store: any NWCStore = NWCKeychainStore(),
        client: NWCClient = NWCClient(makeTransport: { NWCStarscreamTransport() })
    ) {
        self.store = store
        self.client = client
        self.ledger = Self.loadLedger(key: "paymentApproval.ledger")
    }

    func wallets(patronNpub: String) -> [NWCEntry] {
        (try? store.list(patronNpub: patronNpub)) ?? []
    }

    func preferredWallet(patronNpub: String) -> NWCEntry? {
        let entries = wallets(patronNpub: patronNpub)
        return entries.first(where: { $0.payInvoiceAllowed != false }) ?? entries.first
    }

    func ledgerStatus(requestId: String) -> PaymentApprovalLedger.Status? {
        ledger.status(of: requestId)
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
        guard PaymentApproval.isConsentTraffic(content: dm.content, tags: dm.tags) else { return }
        guard let consent = PaymentApproval.verifiedConsent(
            content: dm.content,
            tags: dm.tags,
            sealPubkeyHex: dm.senderPubkeyHex,
            patronPubkeyHex: publicKeyHex
        ) else {
            TrafficLogger.shared.log(
                .error,
                label: "Payment consent",
                detail: "rejected: seal is not this patron",
                npub: patronNpub
            )
            return
        }
        if ledger.isBlocked(consent.requestId) { return }
        if consent.isExpired() {
            await sendConsentFailure(
                consent: consent,
                decision: .expired,
                error: "expired",
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex
            )
            ledger.settle(consent.requestId)
            persist()
            return
        }
        _ = await payAndRespond(
            requestId: consent.requestId,
            bolt11: consent.bolt11,
            paymentHash: consent.paymentHash,
            expiresAt: consent.expiresAt,
            patronNpub: patronNpub,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: consent.operatorPubkeyHex,
            rumorId: dm.messageId,
            walletId: preferredWallet(patronNpub: patronNpub)?.id
        )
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

        let wallets = wallets(patronNpub: patronNpub)
        guard !wallets.isEmpty else {
            ledger.abandon(requestId)
            persist()
            return "Add an NWC wallet"
        }
        let chosenId = walletId ?? preferredWallet(patronNpub: patronNpub)?.id
        guard let chosenId,
              let record = try? store.record(patronNpub: patronNpub, entryId: chosenId),
              let connection = try? NWCConnectionURIParser.parse(record.connectionURI) else {
            ledger.abandon(requestId)
            persist()
            return "Add an NWC wallet"
        }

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

    private func sendConsentFailure(
        consent: PaymentApproval.Consent,
        decision: PaymentApproval.Decision,
        error: String,
        privateKeyHex: String,
        publicKeyHex: String
    ) async {
        await sendRawResponse(
            requestId: consent.requestId,
            decision: decision,
            paymentHash: consent.paymentHash,
            error: error,
            privateKeyHex: privateKeyHex,
            publicKeyHex: publicKeyHex,
            operatorPubkeyHex: consent.operatorPubkeyHex,
            rumorId: ""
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
        let content = PaymentApproval.encodeResponse(
            requestId: requestId,
            decision: decision,
            preimage: preimage,
            paymentHash: paymentHash,
            paidAt: paidAt,
            error: error
        )
        do {
            try await dmService.sendDM(
                privateKeyHex: privateKeyHex,
                publicKeyHex: publicKeyHex,
                recipientPubkeyHex: operatorPubkeyHex,
                message: content,
                extraTags: PaymentApproval.replyTags(requestId: requestId, rumorId: rumorId)
            )
        } catch {
            TrafficLogger.shared.log(
                .error,
                label: "Payment reply",
                detail: NWCLogRedaction.redact(error.localizedDescription)
            )
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(ledger.records) {
            UserDefaults.standard.set(data, forKey: ledgerKey)
        }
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
}

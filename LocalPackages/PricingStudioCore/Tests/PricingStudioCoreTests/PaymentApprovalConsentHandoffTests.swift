import CryptoKit
import DPYCAuthKit
import XCTest
@testable import PricingStudioCore

/// Watch Approve publishes a consent self-DM. iPhone/iPad must execute it,
/// answer Agentic Pay when NWC cannot run, and never skip or double-pay.
final class PaymentApprovalConsentHandoffTests: XCTestCase {

    private let requestId = "8f2c1a0e-6b34-4d91-9c2a-1f0e7b6a5d44"
    private let operatorHex = String(repeating: "11", count: 32)
    private let patronNpub = "npub1consenthandof"
    private let preimage = String(repeating: "11", count: 32)

    private var paymentHash: String {
        SHA256.hash(data: Data(repeating: 0x11, count: 32))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    func testMissingNWCPublishesSignedFailedResponse() async throws {
        let publisher = RecordingPaymentApprovalPublisher()
        var processor = makeProcessor(store: InMemoryNWCStore(), publisher: publisher)
        let dm = try consentDM(eventId: "consent-missing")

        let result = await processor.process(
            dm: dm,
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )

        XCTAssertEqual(result, .settled)
        let published = await publisher.published
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published[0].decision, .failed)
        XCTAssertEqual(published[0].error, PaymentApprovalWallet.missingError)
        XCTAssertEqual(published[0].requestId, requestId)
        let object = try XCTUnwrap(PaymentApproval.extractJSONObject(from: published[0].content))
        XCTAssertEqual(object["kind"] as? String, "payment_approval_response")
        XCTAssertEqual(object["decision"] as? String, "failed")
        XCTAssertEqual(object["error"] as? String, PaymentApprovalWallet.missingError)
        XCTAssertEqual(processor.ledger.status(of: requestId), .settled)
        XCTAssertTrue(processor.processedEvents.contains("consent-missing"))
    }

    func testUnparseableNWCPublishesSignedFailedResponse() async throws {
        let store = InMemoryNWCStore()
        try store.save(
            entry: NWCEntry(id: "wallet-1", patronNpub: patronNpub, name: "Broken"),
            connectionURI: "not-a-wallet-uri"
        )
        let publisher = RecordingPaymentApprovalPublisher()
        var processor = makeProcessor(store: store, publisher: publisher)
        let dm = try consentDM(eventId: "consent-unparseable")

        let result = await processor.process(
            dm: dm,
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )

        XCTAssertEqual(result, .settled)
        let published = await publisher.published
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published[0].decision, .failed)
        XCTAssertEqual(published[0].error, PaymentApprovalWallet.unparseableError)
        XCTAssertEqual(processor.ledger.status(of: requestId), .settled)
    }

    func testConsentBehindWatermarkIsStillPending() {
        let consent = PaymentConsentSighting(eventId: "consent-1", createdAt: 150, isConsent: true)
        let newerChat = PaymentConsentSighting(eventId: "chat-1", createdAt: 200, isConsent: false)
        let processed = PaymentConsentEventStore()

        let pending = PaymentConsentInbox.pending(
            sightings: [consent, newerChat],
            processed: processed
        )
        XCTAssertEqual(pending.map(\.eventId), ["consent-1"])

        let held = PaymentConsentInbox.watermark(
            current: 100,
            sightings: [consent, newerChat],
            processed: processed
        )
        XCTAssertEqual(held, 149, "watermark must not jump over an unprocessed consent")
    }

    func testProcessedConsentIsNotSelectedAgainAndIsNeverDoublePaid() async throws {
        let store = InMemoryNWCStore()
        try store.save(
            entry: NWCEntry(id: "wallet-1", patronNpub: patronNpub, name: "Main", payInvoiceAllowed: true),
            connectionURI: try NWCFixtures.uri()
        )
        let relay = MockNWCRelay(mode: .paying(encryption: "nip44_v2", preimage: preimage, refuse: false))
        let publisher = RecordingPaymentApprovalPublisher()
        var processor = makeProcessor(
            store: store,
            publisher: publisher,
            client: makeClient(relay)
        )
        let dm = try consentDM(eventId: "consent-pay")

        let first = await processor.process(
            dm: dm,
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )
        let second = await processor.process(
            dm: dm,
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )

        XCTAssertEqual(first, .settled)
        XCTAssertEqual(second, .alreadyHandled)
        let published = await publisher.published
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published[0].decision, .approved)
        XCTAssertEqual(processor.ledger.status(of: requestId), .settled)

        var processed = processor.processedEvents
        processed.markProcessed("consent-pay")
        let pending = PaymentConsentInbox.pending(
            sightings: [
                PaymentConsentSighting(eventId: "consent-pay", createdAt: 150, isConsent: true),
                PaymentConsentSighting(eventId: "chat-2", createdAt: 220, isConsent: false),
            ],
            processed: processed
        )
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(
            PaymentConsentInbox.watermark(
                current: 100,
                sightings: [
                    PaymentConsentSighting(eventId: "consent-pay", createdAt: 150, isConsent: true),
                    PaymentConsentSighting(eventId: "chat-2", createdAt: 220, isConsent: false),
                ],
                processed: processed
            ),
            220
        )
    }

    func testSameRequestIdFromASecondWrapIsNotPaidTwice() async throws {
        let publisher = RecordingPaymentApprovalPublisher()
        var processor = makeProcessor(store: InMemoryNWCStore(), publisher: publisher)
        let first = try consentDM(eventId: "wrap-a")
        let second = try consentDM(eventId: "wrap-b")

        _ = await processor.process(
            dm: first,
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )
        let replay = await processor.process(
            dm: second,
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )

        XCTAssertEqual(replay, .alreadyHandled)
        let published = await publisher.published
        XCTAssertEqual(published.count, 1)
        XCTAssertTrue(processor.processedEvents.contains("wrap-a"))
        XCTAssertTrue(processor.processedEvents.contains("wrap-b"))
    }

    func testBackgroundDrainExecutesPendingConsentBehindWatermark() async throws {
        let publisher = RecordingPaymentApprovalPublisher()
        var processor = makeProcessor(store: InMemoryNWCStore(), publisher: publisher)
        let consent = try consentDM(eventId: "consent-drain", createdAt: 150)
        let chat = DecryptedDM(
            rawEventId: "chat-drain",
            senderPubkeyHex: String(repeating: "ab", count: 32),
            recipientPubkeyHex: try patronPubkey(),
            content: "hello",
            createdAt: Date(timeIntervalSince1970: 200),
            encryption: .nip44,
            isFromMe: false
        )

        let plan = PaymentConsentBackgroundDrain.plan(
            sightings: [
                PaymentConsentSighting(eventId: consent.rawEventId, createdAt: 150, isConsent: true),
                PaymentConsentSighting(eventId: chat.rawEventId, createdAt: 200, isConsent: false),
            ],
            watermark: 180,
            processed: processor.processedEvents
        )
        XCTAssertEqual(plan.pending.map(\.eventId), ["consent-drain"])

        await processor.drain(
            dms: [consent, chat],
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )

        let published = await publisher.published
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published[0].decision, .failed)
        XCTAssertEqual(published[0].requestId, requestId)
        XCTAssertTrue(processor.processedEvents.contains("consent-drain"))

        await processor.drain(
            dms: [consent, chat],
            patronNpub: patronNpub,
            patronPubkeyHex: try patronPubkey()
        )
        let afterReplay = await publisher.published
        XCTAssertEqual(afterReplay.count, 1, "a drained consent must not publish twice")
        XCTAssertEqual(plan.watermarkAfterSuccess, 200)
    }

    func testWalletResolveMissingAndUnparseable() throws {
        let empty = InMemoryNWCStore()
        XCTAssertEqual(
            PaymentApprovalWallet.resolve(store: empty, patronNpub: patronNpub, walletId: nil),
            .missing
        )

        let store = InMemoryNWCStore()
        try store.save(
            entry: NWCEntry(id: "wallet-1", patronNpub: patronNpub, name: "Broken"),
            connectionURI: "nostr+walletconnect://dead"
        )
        XCTAssertEqual(
            PaymentApprovalWallet.resolve(store: store, patronNpub: patronNpub, walletId: "wallet-1"),
            .unparseable
        )
    }

    // MARK: - Fixtures

    private func makeProcessor(
        store: InMemoryNWCStore,
        publisher: RecordingPaymentApprovalPublisher,
        client: NWCClient? = nil
    ) -> PaymentApprovalConsentProcessor {
        PaymentApprovalConsentProcessor(
            store: store,
            client: client ?? NWCClient(makeTransport: { UnreachableNWCTransport() }),
            publisher: publisher
        )
    }

    private func consentDM(eventId: String, createdAt: Int = 150) throws -> DecryptedDM {
        let request = PaymentApproval.Request(
            requestId: requestId,
            dryRun: false,
            bolt11: "lnbc250n1pjqexample",
            paymentHash: paymentHash,
            amountSats: 250,
            description: "Coffee",
            payeePubkey: "02aa",
            expiresAt: 1_900_000_000,
            originMcp: "goodearth.tollbooth-dpyc.com",
            agentNote: "lunch",
            createdAt: createdAt
        )
        let consent = PaymentApproval.consent(from: request, operatorPubkeyHex: operatorHex)
        let pub = try patronPubkey()
        return DecryptedDM(
            rawEventId: eventId,
            senderPubkeyHex: pub,
            recipientPubkeyHex: pub,
            content: PaymentApproval.encodeConsent(consent),
            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
            encryption: .nip44,
            isFromMe: true,
            tags: PaymentApproval.consentTags(requestId: requestId),
            messageId: "rumor-\(eventId)"
        )
    }

    private func patronPubkey() throws -> String {
        try NostrKeyService.publicKeyHexFromPrivateKeyHex(String(repeating: "22", count: 32))
    }
}

/// Transport that never connects. Missing-wallet tests must not reach NWC.
private struct UnreachableNWCTransport: NWCRelayTransport {
    func connect(to relay: URL, timeout: TimeInterval) async throws {
        throw NWCTransportError.timeout
    }

    func send(_ text: String) async throws {}

    func receive(timeout: TimeInterval) async throws -> String? { nil }

    func disconnect() async {}
}

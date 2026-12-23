import CryptoKit
import DPYCAuthKit
import XCTest
@testable import PricingStudioCore

final class PaymentApprovalTests: XCTestCase {

    private let requestId = "8f2c1a0e-6b34-4d91-9c2a-1f0e7b6a5d44"
    private let paymentHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let operatorHex = String(repeating: "11", count: 32)

    private func requestJSON(
        dryRun: Bool = false,
        extraGreeting: Bool = false
    ) -> String {
        let body = """
        {"kind":"payment_approval","version":1,"request_id":"\(requestId)","dry_run":\(dryRun),"bolt11":"\(dryRun ? "" : "lnbc250n1pjqexample")","payment_hash":"\(dryRun ? "" : paymentHash)","amount_sats":\(dryRun ? 0 : 250),"description":"Coffee","payee_pubkey":"02aa","expires_at":1797905183,"origin_mcp":"goodearth.tollbooth-dpyc.com","agent_note":"lunch","created_at":1797901583}
        """
        if extraGreeting {
            return "Agentic Pay asks you to approve 250 sats.\n\n\(body)"
        }
        return body
    }

    func testParsesPureJSON() throws {
        let request = try XCTUnwrap(PaymentApproval.parseRequest(content: requestJSON()))
        XCTAssertEqual(request.requestId, requestId)
        XCTAssertEqual(request.amountSats, 250)
        XCTAssertEqual(request.originMcp, "goodearth.tollbooth-dpyc.com")
        XCTAssertFalse(request.dryRun)
        XCTAssertEqual(request.paymentHash, paymentHash)
    }

    func testExtractsGreetingPlusJSON() throws {
        let request = try XCTUnwrap(
            PaymentApproval.parseRequest(
                content: requestJSON(extraGreeting: true),
                tags: [["kind", "payment_approval"], ["request_id", requestId]]
            )
        )
        XCTAssertEqual(request.description, "Coffee")
        XCTAssertEqual(request.agentNote, "lunch")
    }

    func testDryRunDoesNotRequireInvoice() throws {
        let request = try XCTUnwrap(PaymentApproval.parseRequest(content: requestJSON(dryRun: true)))
        XCTAssertTrue(request.dryRun)
        XCTAssertEqual(request.amountSats, 0)
        XCTAssertTrue(request.bolt11.isEmpty)
        XCTAssertTrue(request.paymentHash.isEmpty)
    }

    func testCourierFormParsingIsUnchanged() throws {
        XCTAssertNil(CourierPayload.parse(tags: [["kind", "payment_approval"]], requestId: requestId))
        XCTAssertTrue(
            CourierPayload.isCourierTraffic(
                content: requestJSON(extraGreeting: true),
                tags: [["kind", "payment_approval"], ["request_id", requestId]]
            )
        )
        XCTAssertFalse(CourierPayload.isCourierTraffic(content: "see you at 5", tags: []))
    }

    func testResponseEncoding() throws {
        let encoded = PaymentApproval.encodeResponse(
            requestId: requestId,
            decision: .approved,
            preimage: String(repeating: "bb", count: 32),
            paymentHash: paymentHash,
            paidAt: 1797901600
        )
        let object = try XCTUnwrap(PaymentApproval.extractJSONObject(from: encoded))
        XCTAssertEqual(object["kind"] as? String, "payment_approval_response")
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual(object["decision"] as? String, "approved")
        XCTAssertEqual(object["request_id"] as? String, requestId)
        XCTAssertEqual(object["paid_at"] as? Int, 1797901600)
    }

    func testDeniedResponseHasEmptyPreimage() throws {
        let encoded = PaymentApproval.encodeResponse(requestId: requestId, decision: .denied)
        let object = try XCTUnwrap(PaymentApproval.extractJSONObject(from: encoded))
        XCTAssertEqual(object["decision"] as? String, "denied")
        XCTAssertEqual(object["preimage"] as? String, "")
        XCTAssertEqual(object["paid_at"] as? Int, 0)
    }

    func testPreimageHashValidation() {
        let preimage = String(repeating: "11", count: 32)
        let digest = SHA256.hash(data: Data(repeating: 0x11, count: 32))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(PaymentApproval.preimageMatches(preimage: preimage, paymentHash: hash))
        XCTAssertFalse(PaymentApproval.preimageMatches(preimage: preimage, paymentHash: paymentHash))
        XCTAssertFalse(PaymentApproval.preimageMatches(preimage: "zz", paymentHash: hash))
    }

    func testWatchClassificationPaymentVsGrantProxyVsInvalid() throws {
        let payment = PaymentApproval.classifyWatch(
            content: requestJSON(extraGreeting: true),
            tags: [["kind", "payment_approval"], ["request_id", requestId]],
            requestId: requestId
        )
        guard case .payment(let request) = payment else {
            return XCTFail("expected payment classification")
        }
        XCTAssertEqual(request.requestId, requestId)

        let form = try CourierFixtures.text("approval")
        let grant = PaymentApproval.classifyWatch(
            content: "May I act as you?",
            tags: [["form", form]],
            requestId: String(repeating: "c", count: 64)
        )
        XCTAssertEqual(grant, .grantProxy)

        let invalid = PaymentApproval.classifyWatch(
            content: "hello",
            tags: [["p", "aa"]],
            requestId: "nope"
        )
        XCTAssertEqual(invalid, .invalid)
    }

    func testPaymentKindWithoutJSONIsInvalidNotGrantProxy() {
        let classified = PaymentApproval.classifyWatch(
            content: "not json",
            tags: [["kind", "payment_approval"], ["request_id", requestId]],
            requestId: requestId
        )
        XCTAssertEqual(classified, .invalid)
    }

    func testConsentRoundTripAndSelfSigner() throws {
        let request = try XCTUnwrap(PaymentApproval.parseRequest(content: requestJSON()))
        let consent = PaymentApproval.consent(from: request, operatorPubkeyHex: operatorHex)
        let encoded = PaymentApproval.encodeConsent(consent)
        let parsed = try XCTUnwrap(PaymentApproval.parseConsent(content: encoded))
        XCTAssertEqual(parsed.requestId, requestId)
        XCTAssertEqual(parsed.operatorPubkeyHex, operatorHex)
        XCTAssertEqual(parsed.bolt11, request.bolt11)

        let patronPriv = String(repeating: "22", count: 32)
        let patronPub = try NostrKeyService.publicKeyHexFromPrivateKeyHex(patronPriv)
        let otherPriv = String(repeating: "33", count: 32)
        let otherPub = try NostrKeyService.publicKeyHexFromPrivateKeyHex(otherPriv)

        XCTAssertNotNil(
            PaymentApproval.verifiedConsent(
                content: encoded,
                sealPubkeyHex: patronPub,
                patronPubkeyHex: patronPub
            )
        )
        XCTAssertNil(
            PaymentApproval.verifiedConsent(
                content: encoded,
                sealPubkeyHex: otherPub,
                patronPubkeyHex: patronPub
            )
        )

        let wrap = try GiftWrap.wrapDM(
            message: encoded,
            senderPrivKeyHex: patronPriv,
            senderPubKeyHex: patronPub,
            recipientPubKeyHex: patronPub,
            extraTags: PaymentApproval.consentTags(requestId: requestId)
        )
        let unwrapped = try GiftWrap.unwrap(wrap, recipientPrivateKeyHex: patronPriv)
        XCTAssertEqual(unwrapped.sealPubkey, patronPub)
        XCTAssertNotNil(
            PaymentApproval.verifiedConsent(
                content: unwrapped.rumor.content,
                tags: unwrapped.rumor.tags,
                sealPubkeyHex: unwrapped.sealPubkey,
                patronPubkeyHex: patronPub
            )
        )

        let impostor = try GiftWrap.wrapDM(
            message: encoded,
            senderPrivKeyHex: otherPriv,
            senderPubKeyHex: otherPub,
            recipientPubKeyHex: patronPub,
            extraTags: PaymentApproval.consentTags(requestId: requestId)
        )
        let stolen = try GiftWrap.unwrap(impostor, recipientPrivateKeyHex: patronPriv)
        XCTAssertNil(
            PaymentApproval.verifiedConsent(
                content: stolen.rumor.content,
                tags: stolen.rumor.tags,
                sealPubkeyHex: stolen.sealPubkey,
                patronPubkeyHex: patronPub
            )
        )
    }

    func testRequestIdDedup() {
        var ledger = PaymentApprovalLedger()
        XCTAssertTrue(ledger.begin(requestId))
        XCTAssertTrue(ledger.isBlocked(requestId))
        XCTAssertFalse(ledger.begin(requestId))
        ledger.settle(requestId)
        XCTAssertEqual(ledger.status(of: requestId), .settled)
        XCTAssertFalse(ledger.begin(requestId))

        var retry = PaymentApprovalLedger()
        XCTAssertTrue(retry.begin("other"))
        retry.abandon("other")
        XCTAssertTrue(retry.begin("other"))
    }

    func testChatPreviewHidesBolt11() {
        let preview = PaymentApproval.chatPreview(
            content: requestJSON(extraGreeting: true),
            tags: [["kind", "payment_approval"]]
        )
        XCTAssertEqual(preview, "Payment approval")
        XCTAssertFalse(preview?.contains("lnbc") ?? true)
    }
}

final class NWCPayInvoiceTests: XCTestCase {
    private let preimage = String(repeating: "11", count: 32)

    private var paymentHash: String {
        SHA256.hash(data: Data(repeating: 0x11, count: 32))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    func testPayInvoiceSuccess() async throws {
        let relay = MockNWCRelay(mode: .paying(encryption: "nip44_v2", preimage: preimage, refuse: false))
        let paid = try await makeClient(relay).payInvoice(
            bolt11: "lnbc250n1pjqexample",
            paymentHash: paymentHash,
            connection: try NWCConnectionURIParser.parse(NWCFixtures.uri())
        )
        XCTAssertEqual(paid.preimage, preimage)
    }

    func testPayInvoiceWalletError() async throws {
        let relay = MockNWCRelay(mode: .paying(encryption: "nip04", preimage: preimage, refuse: true))
        do {
            _ = try await makeClient(relay).payInvoice(
                bolt11: "lnbc250n1pjqexample",
                paymentHash: paymentHash,
                connection: try NWCConnectionURIParser.parse(NWCFixtures.uri())
            )
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .walletRefused)
        }
    }

    func testPayInvoiceMismatchedPreimage() async throws {
        let relay = MockNWCRelay(mode: .paying(
            encryption: "nip04",
            preimage: String(repeating: "22", count: 32),
            refuse: false
        ))
        do {
            _ = try await makeClient(relay).payInvoice(
                bolt11: "lnbc250n1pjqexample",
                paymentHash: paymentHash,
                connection: try NWCConnectionURIParser.parse(NWCFixtures.uri())
            )
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? NWCFailure, .preimageMismatch)
        }
    }
}

import XCTest
@testable import PricingStudioCore

/// Pins resume-to-ready for an already-open credential channel.
///
/// On tollbooth-dpyc 0.140.0 a second `request_credential_channel` is
/// `courier_channel_busy` and does not return the open phrase. Begin and
/// Retry must recover the phrase from the form DM the mailbox already
/// received and land on the ready card — Open Messages / Collect Reply —
/// rather than draining the relay before a reply exists.
final class CourierChannelResumeTests: XCTestCase {

    private let nonce = "bold-hawk-42"
    private let relay = "wss://relay.example"
    private let service = "schwab-operator"
    private let mailbox = "npub1mailbox"
    private let endpoint = "https://operator.example/mcp"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func formMessage(
        service: String? = nil,
        nonce: String? = nil,
        createdAt: Date? = nil,
        isFromMe: Bool = false,
        kind: String = "credentials"
    ) throws -> CourierChannelResume.InboundMessage {
        let form = try CourierFixtures.text("credential_form") { root in
            if let service { root["x-service"] = service }
            if let nonce { CourierFixtures.set(&root, property: "nonce", "const", nonce) }
            root["x-courier-kind"] = kind
        }
        return CourierChannelResume.InboundMessage(
            isFromMe: isFromMe,
            content: "credential form",
            tags: [["p", "aa"], ["form", form]],
            createdAt: createdAt ?? now.addingTimeInterval(-60)
        )
    }

    private var credentialTwin: String {
        """
        Hi — operator needs credentials.
        --- Credential Payload ---
          app_key = @@@PASTE@@@
          nonce = @@@\(nonce)@@@
          rendezvous_relay = @@@\(relay)@@@
        """
    }

    private var approvalTwin: String {
        """
        Hi — verify you own this npub.
        --- Credential Payload ---
          confirm = @@@PASTE_YOUR_CONFIRM_HERE@@@
          cache_duration = @@@2h@@@
          nonce = @@@proof-phrase-1@@@
          rendezvous_relay = @@@wss://relay.example@@@
        """
    }

    // MARK: - Recover

    func testRecoversNonceAndRelayFromCredentialForm() throws {
        let recovered = CourierChannelResume.recoverOpenChannel(
            from: [try formMessage()],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        )
        XCTAssertEqual(recovered?.nonce, nonce)
        XCTAssertEqual(recovered?.rendezvousRelay, relay)
        XCTAssertEqual(recovered?.service, service)
    }

    func testIgnoresApprovalFormsAndOutboundCopies() throws {
        let approval = CourierChannelResume.InboundMessage(
            isFromMe: false,
            content: "approval",
            tags: [["form", try CourierFixtures.text("approval")]],
            createdAt: now.addingTimeInterval(-30)
        )
        let outbound = try formMessage(isFromMe: true)
        XCTAssertNil(CourierChannelResume.recoverOpenChannel(
            from: [approval, outbound],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        ))
    }

    func testIgnoresAFormForADifferentService() throws {
        XCTAssertNil(CourierChannelResume.recoverOpenChannel(
            from: [try formMessage(service: "other-operator")],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        ))
    }

    func testPrefersTheNewestMatchingForm() throws {
        let older = try formMessage(nonce: "older-phrase-1", createdAt: now.addingTimeInterval(-120))
        let newer = try formMessage(nonce: "newer-phrase-2", createdAt: now.addingTimeInterval(-10))
        let recovered = CourierChannelResume.recoverOpenChannel(
            from: [older, newer],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        )
        XCTAssertEqual(recovered?.nonce, "newer-phrase-2")
    }

    func testPrefersTheFormOverItsTextTwin() throws {
        let twin = CourierChannelResume.InboundMessage(
            isFromMe: false,
            content: credentialTwin,
            tags: [["p", "aa"]],
            createdAt: now.addingTimeInterval(-5)
        )
        let form = try formMessage(createdAt: now.addingTimeInterval(-50))
        let recovered = CourierChannelResume.recoverOpenChannel(
            from: [twin, form],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        )
        XCTAssertEqual(recovered?.nonce, nonce)
        XCTAssertEqual(recovered?.savedAt, form.createdAt)
    }

    func testRecoversFromACredentialTextTwinWhenNoFormArrived() {
        let twin = CourierChannelResume.InboundMessage(
            isFromMe: false,
            content: credentialTwin,
            tags: [["p", "aa"]],
            createdAt: now.addingTimeInterval(-20)
        )
        let recovered = CourierChannelResume.recoverOpenChannel(
            from: [twin],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        )
        XCTAssertEqual(recovered?.nonce, nonce)
        XCTAssertEqual(recovered?.rendezvousRelay, relay)
    }

    func testIgnoresAnApprovalTextTwin() {
        let twin = CourierChannelResume.InboundMessage(
            isFromMe: false,
            content: approvalTwin,
            tags: [["p", "aa"]],
            createdAt: now.addingTimeInterval(-20)
        )
        XCTAssertNil(CourierChannelResume.recoverOpenChannel(
            from: [twin],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        ))
    }

    func testIgnoresAFormOlderThanTheFreshnessWindow() throws {
        let stale = try formMessage(createdAt: now.addingTimeInterval(-CourierChannelResume.freshnessWindow - 1))
        XCTAssertNil(CourierChannelResume.recoverOpenChannel(
            from: [stale],
            service: service,
            mailboxNpub: mailbox,
            endpoint: endpoint,
            now: now
        ))
    }

    // MARK: - Retry

    func testRetryCollectsWhenAPhraseIsAlreadyHeld() {
        XCTAssertEqual(
            CourierChannelResume.retryStep(heldNonce: nonce, heldRelay: relay),
            .collect(nonce: nonce, rendezvousRelay: relay)
        )
    }

    func testRetryRequestsAChannelWhenNoPhraseIsHeld() {
        XCTAssertEqual(
            CourierChannelResume.retryStep(heldNonce: "", heldRelay: ""),
            .requestChannel
        )
        XCTAssertEqual(
            CourierChannelResume.retryStep(
                heldNonce: CourierChannelResume.placeholderNonce, heldRelay: ""
            ),
            .requestChannel
        )
    }

    func testPhraseForCollectionPrefersHeldThenMailboxThenStored() throws {
        let stored = CourierChannelResume.OpenChannel(
            nonce: "stored-phrase", rendezvousRelay: relay, service: service,
            mailboxNpub: mailbox, endpoint: endpoint, savedAt: now.addingTimeInterval(-30)
        )
        let recovered = try XCTUnwrap(CourierChannelResume.recoverOpenChannel(
            from: [try formMessage()],
            service: service, mailboxNpub: mailbox, endpoint: endpoint, now: now
        ))

        let held = CourierChannelResume.phraseForCollection(
            heldNonce: "held-phrase", heldRelay: relay, stored: stored, recovered: recovered,
            mailboxNpub: mailbox, service: service, endpoint: endpoint, now: now
        )
        XCTAssertEqual(held?.nonce, "held-phrase")

        let fromDM = CourierChannelResume.phraseForCollection(
            heldNonce: "", heldRelay: "", stored: stored, recovered: recovered,
            mailboxNpub: mailbox, service: service, endpoint: endpoint, now: now
        )
        XCTAssertEqual(fromDM?.nonce, nonce)

        let fromStore = CourierChannelResume.phraseForCollection(
            heldNonce: "", heldRelay: "", stored: stored, recovered: nil,
            mailboxNpub: mailbox, service: service, endpoint: endpoint, now: now
        )
        XCTAssertEqual(fromStore?.nonce, "stored-phrase")
    }

    func testStoredPhraseForAnotherMailboxIsIgnored() {
        let stored = CourierChannelResume.OpenChannel(
            nonce: "stored-phrase", rendezvousRelay: relay, service: service,
            mailboxNpub: "npub1other", endpoint: endpoint, savedAt: now
        )
        XCTAssertNil(CourierChannelResume.phraseForCollection(
            heldNonce: "", heldRelay: "", stored: stored, recovered: nil,
            mailboxNpub: mailbox, service: service, endpoint: endpoint, now: now
        ))
    }

    // MARK: - Busy + copy

    func testBusyIsRecognisedFromCodeOrOpenChannelProse() {
        XCTAssertTrue(CourierChannelResume.isChannelBusy(
            code: "courier_channel_busy", message: "anything"
        ))
        XCTAssertTrue(CourierChannelResume.isChannelBusy(
            code: nil,
            message: "A request for this npub is still open. Use the session phrase that request returned, or ask again in 3399s."
        ))
        XCTAssertFalse(CourierChannelResume.isChannelBusy(
            code: nil, message: "MCP connection failed: timeout"
        ))
    }

    func testBusyFailureIsNotLabelledUnreachable() {
        XCTAssertEqual(
            CourierChannelResume.failureHeadline(
                code: "courier_channel_busy",
                message: "A request for this npub is still open."
            ),
            "A credential channel is already open."
        )
        XCTAssertEqual(
            CourierChannelResume.failureHeadline(code: nil, message: "timeout"),
            "Couldn't reach the operator."
        )
    }

    // MARK: - Resume to ready

    func testBusyWithRecoveredPhraseResumesToReady() throws {
        let recovered = try XCTUnwrap(CourierChannelResume.recoverOpenChannel(
            from: [try formMessage()],
            service: service, mailboxNpub: mailbox, endpoint: endpoint, now: now
        ))
        XCTAssertEqual(
            CourierChannelResume.resumeAfterBusy(recovered: recovered),
            .ready(recovered)
        )
    }

    func testBusyWithoutPhraseDoesNotRequestANewChannel() {
        XCTAssertEqual(
            CourierChannelResume.resumeAfterBusy(recovered: nil),
            .missingPhrase
        )
        let placeholder = CourierChannelResume.OpenChannel(
            nonce: CourierChannelResume.placeholderNonce,
            rendezvousRelay: relay, service: service,
            mailboxNpub: mailbox, endpoint: endpoint, savedAt: now
        )
        XCTAssertEqual(
            CourierChannelResume.resumeAfterBusy(recovered: placeholder),
            .missingPhrase
        )
    }

    func testRetryResumesReadyWhenAPhraseIsRecovered() throws {
        let recovered = try XCTUnwrap(CourierChannelResume.recoverOpenChannel(
            from: [try formMessage()],
            service: service, mailboxNpub: mailbox, endpoint: endpoint, now: now
        ))
        XCTAssertEqual(
            CourierChannelResume.retryResume(recovered: recovered),
            .ready(recovered)
        )
    }

    func testRetryRequestsAChannelWhenNoPhraseIsRecovered() {
        XCTAssertEqual(
            CourierChannelResume.retryResume(recovered: nil),
            .requestChannel
        )
    }

    func testResumeReadyCopyTellsTheHumanToOpenMessagesOrCollect() {
        XCTAssertEqual(
            CourierChannelResume.resumeReadyTitle,
            "Channel Already Open"
        )
        XCTAssertEqual(
            CourierChannelResume.resumeReadyCopy,
            "A Secure Courier channel is already open. Reply to the DM in Messages, or tap Collect Reply if you already sent it."
        )
        XCTAssertTrue(CourierChannelResume.resumeReadyCopy.contains("Messages"))
        XCTAssertTrue(CourierChannelResume.resumeReadyCopy.contains("Collect Reply"))
    }

    func testBusyWithoutPhraseHintAsksToResumeTheOpenChannel() {
        let detail = CourierChannelResume.busyWithoutPhraseDetail(
            serverMessage: "A request for this npub is still open."
        )
        XCTAssertTrue(detail.contains("Open Messages"))
        XCTAssertTrue(detail.lowercased().contains("resume"))
    }

    // MARK: - Persistence

    func testStoreRoundTripExpiresAndStaysScopedToTheMailbox() {
        let defaults = UserDefaults(suiteName: "CourierChannelResumeTests-\(UUID().uuidString)")!
        let channel = CourierChannelResume.OpenChannel(
            nonce: nonce, rendezvousRelay: relay, service: service,
            mailboxNpub: mailbox, endpoint: endpoint, savedAt: now
        )
        CourierChannelResume.save(channel, defaults: defaults)
        XCTAssertEqual(
            CourierChannelResume.load(
                mailboxNpub: mailbox, service: service, endpoint: endpoint,
                now: now.addingTimeInterval(10), defaults: defaults
            ),
            channel
        )
        XCTAssertNil(CourierChannelResume.load(
            mailboxNpub: "npub1other", service: service, endpoint: endpoint,
            now: now, defaults: defaults
        ))
        XCTAssertNil(CourierChannelResume.load(
            mailboxNpub: mailbox, service: service, endpoint: endpoint,
            now: now.addingTimeInterval(CourierChannelResume.freshnessWindow + 1),
            defaults: defaults
        ))
        CourierChannelResume.clear(
            mailboxNpub: mailbox, service: service, endpoint: endpoint, defaults: defaults
        )
        XCTAssertNil(CourierChannelResume.load(
            mailboxNpub: mailbox, service: service, endpoint: endpoint,
            now: now, defaults: defaults
        ))
    }

    func testTwinRelayReadsTheBodysRelayLine() {
        XCTAssertEqual(CourierPayload.twinRendezvousRelay(content: credentialTwin), relay)
        XCTAssertNil(CourierPayload.twinRendezvousRelay(content: "rendezvous_relay = wss://relay.example"))
    }
}

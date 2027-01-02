import XCTest
@testable import PricingStudioCore

final class DMProtocolBadgeTests: XCTestCase {

    private let pin = URL(string: "wss://relay.tollbooth-dpyc.org")!
    private let other = URL(string: "wss://relay.example")!

    private func accept(_ relay: URL, _ accepted: Bool) -> DMProtocolDetermination.RelayAccept {
        .init(relay: relay, accepted: accepted)
    }

    // MARK: - Badge formatting

    func testBadgeLabelNIP17Only() {
        XCTAssertEqual(DMSendProtocols(nip17: true, nip04: false).badgeLabel, "nip17")
        XCTAssertEqual(
            DMProtocolDetermination.badgeLabel(displayedIsNIP17: true),
            "nip17"
        )
    }

    func testBadgeLabelNIP04Only() {
        XCTAssertEqual(DMSendProtocols(nip17: false, nip04: true).badgeLabel, "nip04")
        XCTAssertEqual(
            DMProtocolDetermination.badgeLabel(displayedIsNIP17: false),
            "nip04"
        )
    }

    func testBadgeLabelDualProtocol() {
        XCTAssertEqual(DMSendProtocols(nip17: true, nip04: true).badgeLabel, "nip17 + nip04")
        XCTAssertEqual(
            DMProtocolDetermination.badgeLabel(displayedIsNIP17: true, siblingIsNIP17: [false]),
            "nip17 + nip04"
        )
        XCTAssertEqual(
            DMProtocolDetermination.badgeLabel(displayedIsNIP17: false, siblingIsNIP17: [true]),
            "nip17 + nip04"
        )
    }

    func testBadgeLabelNeitherIsNil() {
        XCTAssertNil(DMSendProtocols(nip17: false, nip04: false).badgeLabel)
    }

    func testIncomingCipherMapsToProtocol() {
        XCTAssertEqual(DMSendProtocols.fromIncomingCipher(isNIP44: true).badgeLabel, "nip17")
        XCTAssertEqual(DMSendProtocols.fromIncomingCipher(isNIP44: false).badgeLabel, "nip04")
    }

    // MARK: - Protocol determination

    func testUnpinnedNIP17Only() {
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(other, true)],
            nip04Results: [accept(other, false)],
            pinnedRelay: nil
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: true, nip04: false))
        XCTAssertEqual(delivered.badgeLabel, "nip17")
    }

    func testUnpinnedNIP04Only() {
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(other, false)],
            nip04Results: [accept(other, true)],
            pinnedRelay: nil
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: false, nip04: true))
        XCTAssertEqual(delivered.badgeLabel, "nip04")
    }

    func testUnpinnedDualProtocol() {
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(other, true)],
            nip04Results: [accept(pin, true)],
            pinnedRelay: nil
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: true, nip04: true))
        XCTAssertEqual(delivered.badgeLabel, "nip17 + nip04")
    }

    func testPinnedReportsOnlyLegsThePinAccepted() {
        // Federation primary opens kind 1059 and restricts kind 4: NIP-17
        // lands on the pin, NIP-04 only lands elsewhere.
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(pin, true), accept(other, true)],
            nip04Results: [accept(pin, false), accept(other, true)],
            pinnedRelay: pin
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: true, nip04: false))
        XCTAssertEqual(delivered.badgeLabel, "nip17")
    }

    func testPinnedDualWhenBothLegsHitThePin() {
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(pin, true)],
            nip04Results: [accept(pin, true)],
            pinnedRelay: pin
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: true, nip04: true))
        XCTAssertEqual(delivered.badgeLabel, "nip17 + nip04")
    }

    func testPinnedNIP04OnlyWhenPinRejectedTheWrap() {
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(pin, false), accept(other, true)],
            nip04Results: [accept(pin, true)],
            pinnedRelay: pin
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: false, nip04: true))
        XCTAssertEqual(delivered.badgeLabel, "nip04")
    }

    func testPinMissFallsBackToAnyRelaySoTheKeptBubbleNamesWhatLeft() {
        let delivered = DMProtocolDetermination.delivered(
            nip17Results: [accept(pin, false), accept(other, true)],
            nip04Results: [accept(pin, false), accept(other, true)],
            pinnedRelay: pin
        )
        XCTAssertEqual(delivered, DMSendProtocols(nip17: true, nip04: true))
        XCTAssertEqual(delivered.badgeLabel, "nip17 + nip04")
    }

    // MARK: - Pin miss reason

    func testPinMissReasonNamesThePinnedRelaysOwnReasonPerLeg() {
        let reason = DMProtocolDetermination.pinMissReason(
            nip17Results: [
                .init(relay: other, accepted: true),
                .init(relay: pin, accepted: false, detail: "HTTP 403 \u{2014} upgrade rejected"),
            ],
            nip04Results: [
                .init(relay: pin, accepted: false),
                .init(relay: other, accepted: false, detail: "other relay's reason"),
            ],
            pinnedRelay: pin
        )
        XCTAssertEqual(reason, "NIP-17: HTTP 403 \u{2014} upgrade rejected; NIP-04: refused without a reason")
    }

    func testPinMissReasonIsNilWhenThePinTookALegOrWasNotTried() {
        XCTAssertNil(DMProtocolDetermination.pinMissReason(
            nip17Results: [.init(relay: pin, accepted: true)],
            nip04Results: [.init(relay: pin, accepted: false, detail: "blocked")],
            pinnedRelay: pin
        ))
        XCTAssertNil(DMProtocolDetermination.pinMissReason(
            nip17Results: [accept(other, true)], nip04Results: [], pinnedRelay: pin
        ))
    }
}

import DPYCAuthKit
import XCTest
@testable import PricingStudioCore

final class PatronIdentityFilterTests: XCTestCase {

    func testKeepsAMatchingPairAndRejectsAMismatch() throws {
        let valid = try NostrKeyService.generateKeyPair()
        let other = try NostrKeyService.generateKeyPair()
        let selection = PatronIdentityFilter.select(
            [
                PatronIdentityCandidate(npub: valid.npub, nsec: valid.nsec),
                PatronIdentityCandidate(npub: valid.npub, nsec: other.nsec),
            ],
            publicKeyHexFromNpub: { try? NostrKeyService.publicKeyHexFromNpub($0) },
            publicKeyHexFromNsec: Self.publicKeyHex(fromNsec:)
        )

        XCTAssertEqual(selection.kept.map(\.npub), [valid.npub])
        XCTAssertEqual(selection.kept.map(\.nsec), [valid.nsec])
        XCTAssertEqual(selection.skippedInvalidCount, 1)
        let expected = try NostrKeyService.publicKeyHexFromNpub(valid.npub)
        XCTAssertEqual(selection.kept.first?.publicKeyHex, expected.lowercased())
        XCTAssertEqual(
            selection.diagnosticNote,
            "Skipped 1 saved key whose secret does not match its public key."
        )
        let note = try XCTUnwrap(selection.diagnosticNote)
        XCTAssertFalse(note.contains(valid.nsec))
        XCTAssertFalse(note.contains(other.nsec))
        XCTAssertFalse(note.contains(valid.npub))
    }

    func testComparisonIsCaseInsensitiveAndDropsUndecodableKeys() {
        let selection = PatronIdentityFilter.select(
            [
                PatronIdentityCandidate(npub: "npub-a", nsec: "nsec-a"),
                PatronIdentityCandidate(npub: "npub-a", nsec: "nsec-other"),
                PatronIdentityCandidate(npub: "npub-c", nsec: "nsec-c"),
                PatronIdentityCandidate(npub: "not-an-npub", nsec: "not-an-nsec"),
            ],
            publicKeyHexFromNpub: { npub in
                switch npub {
                case "npub-a": return "AA"
                case "npub-c": return "CC"
                default: return nil
                }
            },
            publicKeyHexFromNsec: { nsec in
                switch nsec {
                case "nsec-a": return "aa"
                case "nsec-other": return "BB"
                case "nsec-c": return "cc"
                default: return nil
                }
            }
        )

        XCTAssertEqual(selection.kept.map(\.npub), ["npub-a", "npub-c"])
        XCTAssertEqual(selection.kept.map(\.publicKeyHex), ["aa", "cc"])
        XCTAssertEqual(selection.skippedInvalidCount, 2)
        XCTAssertEqual(
            selection.diagnosticNote,
            "Skipped 2 saved keys whose secrets do not match their public keys."
        )
        XCTAssertNil(PatronIdentityFilter.diagnosticNote(skippedInvalidCount: 0))
    }

    private static func publicKeyHex(fromNsec nsec: String) -> String? {
        guard let derivedNpub = try? NostrKeyService.npubFromNsec(nsec) else { return nil }
        return try? NostrKeyService.publicKeyHexFromNpub(derivedNpub)
    }
}

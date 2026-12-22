import XCTest
@testable import PricingStudioCore

final class PatronDetailPresentationTests: XCTestCase {

    func testCreatedCaptionUsesMonthDayYearTimeAndZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let addedAt = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 5, day: 17, hour: 11, minute: 4))
        )

        let caption = PatronDetailPresentation.createdCaption(
            addedAt: addedAt,
            timeZone: calendar.timeZone
        )

        XCTAssertEqual(caption, "Created: 05/17/2026 11:04 EDT")
    }

    func testCreatedCaptionUsesStandardTimeAbbreviationOutsideDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let addedAt = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 9, minute: 5))
        )

        let caption = PatronDetailPresentation.createdCaption(
            addedAt: addedAt,
            timeZone: calendar.timeZone
        )

        XCTAssertEqual(caption, "Created: 01/03/2026 09:05 EST")
    }

    func testIdentityLineOmitsParentheticalWhenNip05IsMissing() {
        let npub = "npub1d999638gqp8c594tek1xtxva0uvxdng80g3ycyqvldjd1457c7qcra64z"
        XCTAssertEqual(PatronDetailPresentation.identityLine(npub: npub, nip05: nil), npub)
        XCTAssertEqual(PatronDetailPresentation.identityLine(npub: npub, nip05: ""), npub)
        XCTAssertEqual(PatronDetailPresentation.identityLine(npub: npub, nip05: "   "), npub)
    }

    func testIdentityLineAppendsNip05InParentheses() {
        let npub = "npub1d999638gqp8c594tek1xtxva0uvxdng80g3ycyqvldjd1457c7qcra64z"
        XCTAssertEqual(
            PatronDetailPresentation.identityLine(
                npub: npub,
                nip05: "lonnie-patron@tollbooth-dpyc.org"
            ),
            "\(npub) (lonnie-patron@tollbooth-dpyc.org)"
        )
    }

    func testNsecStatusCopyAndSymbolsDistinguishStoredFromMissing() {
        XCTAssertEqual(
            PatronDetailPresentation.nsecAccessibilityLabel(hasNsec: true),
            "nsec stored in Keychain"
        )
        XCTAssertEqual(
            PatronDetailPresentation.nsecAccessibilityLabel(hasNsec: false),
            "No nsec stored in Keychain"
        )
        XCTAssertEqual(PatronDetailPresentation.nsecSymbolName(hasNsec: true), "lock.shield.fill")
        XCTAssertEqual(PatronDetailPresentation.nsecSymbolName(hasNsec: false), "lock.slash")
    }
}

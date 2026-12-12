import XCTest
@testable import PricingStudioCore

final class PatronKeychainTests: XCTestCase {

    func testSharedGroupMatchesTheEntitlementSuffix() {
        XCTAssertEqual(
            PatronKeychain.sharedAccessGroup,
            "JHPQNMW73Z.com.tollbooth.dpyc.PricingStudio.shared"
        )
        XCTAssertTrue(
            PatronKeychain.sharedAccessGroup.hasSuffix("com.tollbooth.dpyc.PricingStudio.shared")
        )
    }

    func testLegacyGroupIsTheIOSApplicationIdentifier() {
        XCTAssertEqual(
            PatronKeychain.legacyIOSAccessGroup,
            "JHPQNMW73Z.com.tollbooth.dpyc.PricingStudio"
        )
        XCTAssertNotEqual(PatronKeychain.legacyIOSAccessGroup, PatronKeychain.sharedAccessGroup)
    }
}

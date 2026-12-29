import XCTest
@testable import PricingStudioCore

/// Pins the Pricing tab diagnosis after the Oracle-adopted fix.
///
/// Pre-fix behaviour, recorded before this change:
/// - HomeData with Neon configured and BTCPay missing already mapped to
///   registered-but-needs-configuration when onboarding answered.
/// - Missing `neon_database_url` mapped to Not Registered even if the
///   Oracle would confirm adoption.
/// - A GitHub registry-cache miss plus a failed Oracle check mapped to
///   Not Registered. That check resolved the Oracle URL through the same
///   cache, so a newly adopted operator could miss both.
final class OperatorSetupDiagnosisTests: XCTestCase {

    /// Live HomeData onboarding (2026-12-29): Neon is configured; BTCPay
    /// host, API key, and store ID are missing. Field names are unchanged.
    private let homeDataMissing = [
        "btcpay_host",
        "btcpay_api_key",
        "btcpay_store_id",
    ]

    func testHomeDataBTCPayGapIsRegisteredNotConfigured() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: true,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: homeDataMissing,
                oracleRegistered: true
            ),
            .registeredNotConfigured
        )
    }

    /// Oracle adoption wins even when onboarding still lists Neon missing.
    func testOracleAdoptedNeverNotRegisteredWhenNeonMissing() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url", "btcpay_host"],
                oracleRegistered: true
            ),
            .registeredNotConfigured
        )
    }

    /// Quirk kept: Neon missing, Oracle silent or negative, no local
    /// Authority → still the seeking-adoption screen.
    func testMissingNeonWithoutOracleConfirmationStaysNotRegistered() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url"],
                oracleRegistered: false
            ),
            .notRegistered
        )
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url"],
                oracleRegistered: nil
            ),
            .notRegistered
        )
    }

    func testOracleMissWithoutLocalAuthorityIsNotRegistered() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: nil,
                missingFields: [],
                oracleRegistered: false
            ),
            .notRegistered
        )
    }

    func testOracleHitAfterOnboardingFailureProceeds() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: nil,
                missingFields: [],
                oracleRegistered: true
            ),
            .proceed
        )
    }

    func testNoAuthorityNoURLWithoutOracleIsNotRegistered() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: false,
                onboardingReady: nil,
                missingFields: [],
                oracleRegistered: false
            ),
            .notRegistered
        )
    }

    func testOracleAdoptedWithoutLocalURLProceeds() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: false,
                hasEndpoint: false,
                onboardingReady: nil,
                missingFields: [],
                oracleRegistered: true
            ),
            .proceed
        )
    }

    func testReadyOnboardingProceeds() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.outcome(
                hasLocalAuthority: true,
                hasEndpoint: true,
                onboardingReady: true,
                missingFields: [],
                oracleRegistered: true
            ),
            .proceed
        )
    }

    func testMissingSetupSummaryNamesBTCPayFields() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.missingSetupSummary(homeDataMissing),
            "Missing Btcpay Host, Btcpay API Key, and Btcpay Store ID."
        )
        XCTAssertFalse(
            OperatorSetupDiagnosis.missingSetupSummary(homeDataMissing)?
                .contains("btcpay_host") ?? true
        )
    }

    func testOracleLookupReadsBareMemberRole() {
        let text = """
        {"npub":"npub1example","role":"operator","status":"active"}
        """
        XCTAssertTrue(OracleMemberLookup.isRegisteredMember(responseText: text))
    }

    func testOracleLookupReadsWrappedMemberRole() {
        let text = """
        {"result":{"npub":"npub1example","role":"operator","status":"active"}}
        """
        XCTAssertTrue(OracleMemberLookup.isRegisteredMember(responseText: text))
    }

    func testOracleLookupRejectsNotFoundMessage() {
        XCTAssertFalse(
            OracleMemberLookup.isRegisteredMember(
                responseText: #"{"result":"Member not found"}"#
            )
        )
    }
}

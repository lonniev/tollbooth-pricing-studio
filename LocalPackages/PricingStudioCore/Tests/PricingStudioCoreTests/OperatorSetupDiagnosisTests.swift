import XCTest
@testable import PricingStudioCore

/// Pins the Pricing tab diagnosis that HomeData currently hits, then the
/// Oracle-adopted rule that replaces it.
final class OperatorSetupDiagnosisTests: XCTestCase {

    /// Live HomeData onboarding (2026-12-29): Neon is configured; BTCPay
    /// host, API key, and store ID are missing. Field names are unchanged.
    private let homeDataMissing = [
        "btcpay_host",
        "btcpay_api_key",
        "btcpay_store_id",
    ]

    // MARK: - Current behaviour (pre-fix)

    /// HomeData with a URL, Neon present, BTCPay missing: current onboarding
    /// path already chooses registered-but-needs-configuration.
    func testCurrentHomeDataBTCPayGapIsRegisteredNotConfigured() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.currentOutcome(
                hasLocalAuthority: true,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: homeDataMissing,
                registryCacheHit: true,
                oracleCheckSawRole: true
            ),
            .registeredNotConfigured
        )
    }

    /// Current rule: missing Neon is treated as unregistered even if a
    /// later Oracle lookup would succeed. This is the quirk HomeData does
    /// *not* hit today, because Neon is already configured.
    func testCurrentMissingNeonIsNotRegisteredEvenWhenOracleWouldConfirm() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.currentOutcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url", "btcpay_host"],
                registryCacheHit: false,
                oracleCheckSawRole: true
            ),
            .notRegistered
        )
    }

    /// Current Oracle fallback: a GitHub cache miss plus a failed Oracle
    /// check (the check itself resolves the Oracle URL through that cache)
    /// lands on Not Registered.
    func testCurrentCacheMissAndFailedOracleCheckIsNotRegistered() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.currentOutcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: nil,
                missingFields: [],
                registryCacheHit: false,
                oracleCheckSawRole: false
            ),
            .notRegistered
        )
    }

    /// Local operator with neither Authority nor URL skips the network and
    /// shows Not Registered.
    func testCurrentNoAuthorityNoURLIsNotRegistered() {
        XCTAssertEqual(
            OperatorSetupDiagnosis.currentOutcome(
                hasLocalAuthority: false,
                hasEndpoint: false,
                onboardingReady: nil,
                missingFields: [],
                registryCacheHit: false,
                oracleCheckSawRole: false
            ),
            .notRegistered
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

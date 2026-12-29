import XCTest
@testable import PricingStudio
import PricingStudioCore

/// Hosted pins for the Pricing tab diagnosis, alongside
/// `OnboardingGateLiftTests`. The same rules live in PricingStudioCore so
/// CI can run them without a simulator.
@MainActor
final class OperatorSetupDiagnosisTests: XCTestCase {

    private let homeDataMissing = [
        "btcpay_host",
        "btcpay_api_key",
        "btcpay_store_id",
    ]

    /// HomeData: Neon configured, BTCPay missing, Oracle lists it adopted.
    func testHomeDataBTCPayGapIsRegisteredNotConfigured() {
        XCTAssertEqual(
            PricingViewModel.setupOutcome(
                hasLocalAuthority: true,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: homeDataMissing,
                oracleRegistered: true
            ),
            .registeredNotConfigured
        )
    }

    /// Oracle-adopted operators never land on Not Registered, even if
    /// onboarding still reports Neon missing.
    func testOracleAdoptedNeverNotRegistered() {
        XCTAssertEqual(
            PricingViewModel.setupOutcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url"],
                oracleRegistered: true
            ),
            .registeredNotConfigured
        )
    }

    /// Quirk kept: Neon missing and Oracle has not confirmed adoption.
    func testMissingNeonWithoutOracleConfirmationStaysNotRegistered() {
        XCTAssertEqual(
            PricingViewModel.setupOutcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url"],
                oracleRegistered: false
            ),
            .notRegistered
        )
    }

    /// Gate lift still only applies to the configuration screen. HomeData
    /// must land there so Check can recover after credentials arrive.
    func testGateDoesNotLiftFromNotRegistered() {
        XCTAssertFalse(
            PricingViewModel.shouldLiftConfigurationGate(
                statusReady: true,
                screenState: .notRegistered
            )
        )
    }

    func testGateLiftsFromRegisteredNotConfiguredWhenReady() {
        XCTAssertTrue(
            PricingViewModel.shouldLiftConfigurationGate(
                statusReady: true,
                screenState: .registeredNotConfigured
            )
        )
    }
}

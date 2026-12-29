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

    /// Current HomeData onboarding: Neon configured, BTCPay missing.
    func testCurrentHomeDataBTCPayGapIsRegisteredNotConfigured() {
        XCTAssertEqual(
            PricingViewModel.setupOutcome(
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

    /// Current Neon-as-orphan rule, even if Oracle would confirm adoption.
    func testCurrentMissingNeonIsNotRegistered() {
        XCTAssertEqual(
            PricingViewModel.setupOutcome(
                hasLocalAuthority: false,
                hasEndpoint: true,
                onboardingReady: false,
                missingFields: ["neon_database_url"],
                registryCacheHit: false,
                oracleCheckSawRole: true
            ),
            .notRegistered
        )
    }

    /// Current cache-miss + failed Oracle check → Not Registered.
    func testCurrentCacheMissIsNotRegisteredWhenOracleCheckFails() {
        XCTAssertEqual(
            PricingViewModel.setupOutcome(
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

    /// Gate lift still only applies to the configuration screen, not
    /// Not Registered — HomeData must land on the former to recover.
    func testGateDoesNotLiftFromNotRegistered() {
        XCTAssertFalse(
            PricingViewModel.shouldLiftConfigurationGate(
                statusReady: true,
                screenState: .notRegistered
            )
        )
    }
}

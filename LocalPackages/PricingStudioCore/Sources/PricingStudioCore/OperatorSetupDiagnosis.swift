import Foundation

/// Pure rules for the Pricing tab's operator registration / setup diagnosis.
///
/// Host-free so CI can pin the screen state without a simulator. The app
/// maps `Outcome` onto `PricingViewModel.State`.
public enum OperatorSetupDiagnosis {

    /// Persistence field the SDK still reports from
    /// `get_operator_onboarding_status`. Neon is provisioned at adoption.
    public static let persistenceField = "neon_database_url"

    public enum Outcome: Equatable, Sendable {
        /// Seek adoption. Only for operators the Oracle does not list.
        case notRegistered
        /// Oracle (or a local Authority link / provisioned Neon) shows the
        /// operator is adopted, but setup is incomplete.
        case registeredNotConfigured
        /// Onboarding is ready, or the caller should continue the pricing fetch.
        case proceed
    }

    /// Current Pricing Studio rule, extracted so tests can pin it before the
    /// Oracle-adopted fix.
    ///
    /// Incomplete onboarding treats a missing `neon_database_url` as proof
    /// the operator is unregistered, even when the live Oracle already lists
    /// it as adopted. A GitHub registry-cache miss is treated as
    /// unregistered when the follow-up Oracle check also fails — and that
    /// check currently resolves the Oracle URL through the same cache, so a
    /// newly adopted operator can miss both.
    public static func currentOutcome(
        hasLocalAuthority: Bool,
        hasEndpoint: Bool,
        onboardingReady: Bool?,
        missingFields: [String],
        registryCacheHit: Bool,
        oracleCheckSawRole: Bool
    ) -> Outcome {
        if !hasLocalAuthority && !hasEndpoint {
            return .notRegistered
        }
        if let ready = onboardingReady, !ready {
            let missingPersistence = missingFields.contains(persistenceField)
            return missingPersistence ? .notRegistered : .registeredNotConfigured
        }
        if !registryCacheHit {
            return oracleCheckSawRole ? .registeredNotConfigured : .notRegistered
        }
        return .proceed
    }
}

/// Parse `lookup_member` text the way the Pricing tab's Oracle fallback does.
public enum OracleMemberLookup {
    /// True when the payload names a community `role`. Accepts a bare member
    /// object or a `{"result": { ... member ... }}` wrapper.
    public static func isRegisteredMember(responseText: String) -> Bool {
        guard let data = responseText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return false
        }
        if json["role"] != nil { return true }
        if let result = json["result"] as? [String: Any], result["role"] != nil {
            return true
        }
        return false
    }
}

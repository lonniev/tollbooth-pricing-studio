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
        /// Adopted, but setup is incomplete (credentials, persistence, …).
        case registeredNotConfigured
        /// Onboarding is ready, or the caller should continue the pricing fetch.
        case proceed
    }

    /// Decide the Pricing tab state.
    ///
    /// An operator the Oracle lists as adopted is never `notRegistered`.
    /// Incomplete setup — including missing BTCPay fields — is
    /// `registeredNotConfigured`. Neon remains the orphan signal only when
    /// the Oracle has not confirmed adoption and there is no local
    /// Authority link.
    public static func outcome(
        hasLocalAuthority: Bool,
        hasEndpoint: Bool,
        onboardingReady: Bool?,
        missingFields: [String],
        oracleRegistered: Bool?
    ) -> Outcome {
        if oracleRegistered == true {
            if onboardingReady == false {
                return .registeredNotConfigured
            }
            return .proceed
        }

        if onboardingReady == true {
            return .proceed
        }

        if onboardingReady == false {
            let missingPersistence = missingFields.contains(persistenceField)
            // Quirk kept: a deployed operator whose onboarding still lists
            // Neon as missing, and whom the Oracle has not confirmed, is
            // treated as seeking adoption. Neon is provisioned at adoption,
            // so that reading is still right for a true orphan. It is no
            // longer used once the Oracle lists the operator.
            if missingPersistence && !hasLocalAuthority && oracleRegistered != true {
                return .notRegistered
            }
            return .registeredNotConfigured
        }

        // Onboarding did not answer. A local Authority link or a confirmed
        // Oracle miss decides; an unreachable Oracle must not invent
        // "Not Registered" for an operator that already has an endpoint.
        if oracleRegistered == false && !hasLocalAuthority {
            return .notRegistered
        }
        if !hasLocalAuthority && !hasEndpoint {
            return .notRegistered
        }
        return .proceed
    }

    /// Short labels for missing setup fields. Uses the shared humanizer so
    /// the screen never dumps wire keys or raw JSON.
    public static func missingSetupLabels(_ fields: [String]) -> [String] {
        fields.map(setupFieldLabel)
    }

    /// Apple-style label for a wire field key: `btcpay_api_key` →
    /// `Btcpay API Key`. Protocol names stay as the humanizer produces
    /// them; this does not keep a separate protocol dictionary.
    public static func setupFieldLabel(_ field: String) -> String {
        field.replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { part -> String in
                switch part.lowercased() {
                case "api": return "API"
                case "url": return "URL"
                case "id": return "ID"
                default:
                    return part.prefix(1).uppercased() + part.dropFirst()
                }
            }
            .joined(separator: " ")
    }

    /// One-line summary for the Registered screen. Empty when nothing is
    /// named yet.
    public static func missingSetupSummary(_ fields: [String]) -> String? {
        let labels = missingSetupLabels(fields)
        guard !labels.isEmpty else { return nil }
        if labels.count == 1 {
            return "Missing \(labels[0])."
        }
        if labels.count == 2 {
            return "Missing \(labels[0]) and \(labels[1])."
        }
        let head = labels.dropLast().joined(separator: ", ")
        return "Missing \(head), and \(labels.last!)."
    }
}

/// Parse `lookup_member` text from the Oracle.
public enum OracleMemberLookup {
    /// True when the payload names a community `role`. Accepts a bare member
    /// object or a `{"result": { ... member ... }}` wrapper.
    public static func isRegisteredMember(responseText: String) -> Bool {
        guard let data = responseText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return false
        }
        if let role = json["role"] as? String, !role.isEmpty { return true }
        if let result = json["result"] as? [String: Any],
           let role = result["role"] as? String, !role.isEmpty {
            return true
        }
        return false
    }
}

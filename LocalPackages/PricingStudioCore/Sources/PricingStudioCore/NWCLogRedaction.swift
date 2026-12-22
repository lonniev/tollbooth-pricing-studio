import Foundation

/// Strip NWC connection strings and `secret=` values from log text.
/// Traffic Log, debug prints, and error messages all go through this.
public enum NWCLogRedaction {
    private static let uriPattern = try! NSRegularExpression(
        pattern: #"nostr\+?walletconnect://[^\s]+"#,
        options: [.caseInsensitive]
    )
    private static let secretPattern = try! NSRegularExpression(
        pattern: #"secret=[0-9a-fA-F]{64}"#,
        options: []
    )

    public static func redact(_ text: String) -> String {
        var result = text
        result = replace(uriPattern, in: result, with: "nostr+walletconnect://•••redacted")
        result = replace(secretPattern, in: result, with: "secret=•••redacted")
        return result
    }

    public static func containsSecret(_ text: String, secret: String) -> Bool {
        guard !secret.isEmpty else { return false }
        return text.localizedCaseInsensitiveContains(secret)
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }
}

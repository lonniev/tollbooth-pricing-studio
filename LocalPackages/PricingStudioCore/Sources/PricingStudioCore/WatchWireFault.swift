import Foundation

/// How a Watchifier failure should affect the Watch face.
///
/// A cancelled `URLSession` task is not an outage. The Watch starts a poll
/// from the foreground task, from becoming active, and from a push. When
/// those overlap, SwiftUI cancels the in-flight task. Watchifier still logs
/// HTTP 200. The wrist used to wrap `URLError.cancelled` as a transport
/// error and leave "Couldn't reach Tollbooth DPYC" on the face.
public enum WatchWireFault: Equatable, Sendable {
    case cancelled
    case transient(String)
    case terminal(String)

    /// HTTP statuses that are a blip, not a rejected key. 401 and 403 stay
    /// terminal: retrying them will not make the signature good.
    public static let transientHTTPStatuses: Set<Int> = [408, 429, 500, 502, 503, 504]

    public static func classify(_ error: Error) -> WatchWireFault {
        if error is CancellationError {
            return .cancelled
        }
        if let url = error as? URLError {
            if url.code == .cancelled { return .cancelled }
            return .transient(url.localizedDescription)
        }
        if let client = error as? WatchifierClientError {
            switch client {
            case .cancelled:
                return .cancelled
            case .transport(let message):
                if looksCancelled(message) { return .cancelled }
                return .transient(message)
            case .http(let status, _, _):
                let message = client.errorDescription ?? "Watchifier HTTP \(status)"
                if transientHTTPStatuses.contains(status) {
                    return .transient(message)
                }
                return .terminal(message)
            default:
                return .terminal(client.errorDescription ?? "The Watchifier request failed.")
            }
        }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if looksCancelled(message) { return .cancelled }
        if looksTransient(message) { return .transient(message) }
        return .terminal(message)
    }

    /// `URLError.cancelled` is -999. Some systems describe it as "cancelled",
    /// others only as `NSURLErrorDomain error -999`. Neither is an outage.
    public static func looksCancelled(_ message: String) -> Bool {
        let lower = message.lowercased()
        if lower.contains("cancel") { return true }
        if lower.contains("-999") { return true }
        return false
    }

    /// Same words the face uses for "Couldn't reach Tollbooth DPYC", plus a
    /// non-HTTP response. Kept here so a string that lost its `URLError`
    /// code is still a retryable blip and not a bad key.
    public static func looksTransient(_ message: String) -> Bool {
        if looksCancelled(message) { return false }
        let lower = message.lowercased()
        if lower.contains("offline") || lower.contains("network") || lower.contains("timed out") {
            return true
        }
        if lower.contains("connection") || lower.contains("not http") {
            return true
        }
        return false
    }
}

/// One identity's failure, with the kind the face and the retry need.
public struct WatchKeyFault: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case transient
        case terminal
    }

    public let message: String
    public let kind: Kind

    public init(message: String, kind: Kind) {
        self.message = message
        self.kind = kind
    }
}

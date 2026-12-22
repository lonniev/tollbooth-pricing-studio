import Foundation

/// One relay socket used by the NIP-47 client. Tests supply a mock;
/// the iOS app supplies a Starscream connection.
public protocol NWCRelayTransport: Sendable {
    func connect(to relay: URL, timeout: TimeInterval) async throws
    func send(_ text: String) async throws
    func receive(timeout: TimeInterval) async throws -> String?
    func disconnect() async
}

public enum NWCTransportError: Error, Equatable, Sendable {
    case connectFailed
    case timeout
    case disconnected
}

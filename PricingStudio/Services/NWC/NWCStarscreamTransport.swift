import Foundation
import PricingStudioCore
@preconcurrency import Starscream

/// Live NIP-47 relay socket. Starscream is used for the same reason as
/// `NostrRelayService`: URLSession WebSockets fail compression negotiation
/// on real devices.
final class NWCStarscreamTransport: NWCRelayTransport, @unchecked Sendable {
    private var socket: WebSocket?
    private var delegate: NWCSocketDelegate?

    func connect(to relay: URL, timeout: TimeInterval) async throws {
        await disconnect()
        var request = URLRequest(url: relay)
        request.timeoutInterval = timeout
        let origin = "https://\(relay.host ?? relay.absoluteString)"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("PricingStudio/1.0", forHTTPHeaderField: "User-Agent")

        let delegate = NWCSocketDelegate()
        let socket = WebSocket(request: request)
        socket.delegate = delegate
        self.delegate = delegate
        self.socket = socket

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let state = NWCOneShot()
            delegate.onConnect = {
                if state.claim() { continuation.resume() }
            }
            delegate.onError = { _ in
                if state.claim() { continuation.resume(throwing: NWCTransportError.connectFailed) }
            }
            socket.connect()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if state.claim() {
                    socket.disconnect()
                    continuation.resume(throwing: NWCTransportError.timeout)
                }
            }
        }
    }

    func send(_ text: String) async throws {
        guard let socket else { throw NWCTransportError.disconnected }
        socket.write(string: text)
    }

    func receive(timeout: TimeInterval) async throws -> String? {
        guard let delegate else { throw NWCTransportError.disconnected }
        if let buffered = delegate.takePending() { return buffered }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
            let state = NWCOneShot()
            delegate.onText = { text in
                if state.claim() {
                    delegate.onText = nil
                    continuation.resume(returning: text)
                }
            }
            delegate.onDisconnect = {
                if state.claim() {
                    continuation.resume(returning: nil)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if state.claim() {
                    continuation.resume(throwing: NWCTransportError.timeout)
                }
            }
        }
    }

    func disconnect() async {
        socket?.disconnect()
        socket = nil
        delegate = nil
    }
}

private final class NWCOneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

private final class NWCSocketDelegate: NSObject, WebSocketDelegate, @unchecked Sendable {
    var onConnect: (() -> Void)?
    var onText: ((String) -> Void)?
    var onError: ((Error?) -> Void)?
    var onDisconnect: (() -> Void)?
    private var pending: [String] = []
    private let lock = NSLock()

    func takePending() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }

    func didReceive(event: WebSocketEvent, client: any WebSocketClient) {
        switch event {
        case .connected:
            onConnect?()
        case .text(let text):
            if let onText {
                onText(text)
            } else {
                lock.lock()
                pending.append(text)
                lock.unlock()
            }
        case .disconnected, .cancelled, .peerClosed:
            onDisconnect?()
        case .error(let error):
            onError?(error)
        default:
            break
        }
    }
}

enum NWCAppClient {
    static func catalog() -> NWCCatalog {
        NWCCatalog(
            store: NWCKeychainStore(),
            client: NWCClient(makeTransport: { NWCStarscreamTransport() }),
            log: log
        )
    }

    static func directory() -> NWCDirectorySync {
        NWCDirectorySync(
            store: NWCKeychainStore(),
            client: MCPNWCDirectoryClient(),
            log: log
        )
    }

    static func pendingUpload(patronNpub: String) -> Bool {
        NWCDirectoryPendingStore().isPending(patronNpub: patronNpub)
    }

    private static let log: @Sendable (String) -> Void = { detail in
        Task { @MainActor in
            TrafficLogger.shared.log(.inbound, label: "NWC", detail: detail)
        }
    }
}

import Foundation
import MCP
import PricingStudioCore

extension MCPService {

    /// Lists this Patron's holder and peer grants at one operator.
    /// Signed with the Patron Keychain Nostr key (direct NIP-98).
    func callListActiveGrants(
        endpointURL: URL,
        patronNpub: String
    ) async throws -> ListActiveGrantsResponse {
        let text = try await callGrantTool(
            endpointURL: endpointURL,
            toolName: "list_active_grants",
            patronNpub: patronNpub,
            arguments: [:],
            label: "Active Grants"
        )
        guard let decoded = ActiveGrantsDecoder.decodeList(text) else {
            throw MCPError.invalidResponse
        }
        return decoded
    }

    /// Revokes selected holder grants, or every holder grant when `revokeAll`.
    func callRevokeHolderGrants(
        endpointURL: URL,
        patronNpub: String,
        holderIds: [String],
        revokeAll: Bool
    ) async throws -> RevokeHolderGrantsResponse {
        let text = try await callGrantTool(
            endpointURL: endpointURL,
            toolName: "revoke_holder_grants",
            patronNpub: patronNpub,
            arguments: [
                "holder_ids": .array(holderIds.map { .string($0) }),
                "revoke_all": .bool(revokeAll),
            ],
            label: "Revoke Holder Grants"
        )
        guard let decoded = ActiveGrantsDecoder.decodeRevokeHolders(text) else {
            throw MCPError.invalidResponse
        }
        return decoded
    }

    /// Revokes selected peer grants, or every peer grant when `revokeAll`.
    func callRevokePeerGrants(
        endpointURL: URL,
        patronNpub: String,
        peerNpubs: [String],
        revokeAll: Bool
    ) async throws -> RevokePeerGrantsResponse {
        let text = try await callGrantTool(
            endpointURL: endpointURL,
            toolName: "revoke_peer_grants",
            patronNpub: patronNpub,
            arguments: [
                "peer_npubs": .array(peerNpubs.map { .string($0) }),
                "revoke_all": .bool(revokeAll),
            ],
            label: "Revoke Peer Grants"
        )
        guard let decoded = ActiveGrantsDecoder.decodeRevokePeers(text) else {
            throw MCPError.invalidResponse
        }
        return decoded
    }

    private func callGrantTool(
        endpointURL: URL,
        toolName: String,
        patronNpub: String,
        arguments: [String: Value],
        label: String
    ) async throws -> String {
        var args = arguments
        if !patronNpub.isEmpty {
            args["patron_npub"] = .string(patronNpub)
        }
        await trafficLog(.outbound, label: label, detail: "\(toolName) → \(endpointURL.absoluteString)")
        do {
            let text = try await _connectAndCall(
                endpointURL: endpointURL,
                toolName: toolName,
                arguments: args,
                as: .npub(patronNpub)
            )
            await trafficLog(.inbound, label: label, detail: String(text.prefix(4000)))
            try await throwIfSoftError(text: text, label: label)
            return text
        } catch {
            if ActiveGrantsErrorCopy.isUnsupported(error) {
                await trafficLog(.error, label: "\(label) Error", detail: error.localizedDescription)
                throw ActiveGrantsFetchError.unsupported
            }
            await trafficLog(.error, label: "\(label) Error", detail: error.localizedDescription)
            throw error
        }
    }

    private func trafficLog(
        _ direction: TrafficLogEntry.Direction,
        label: String,
        detail: String
    ) async {
        await MainActor.run { TrafficLogger.shared.log(direction, label: label, detail: detail) }
    }
}

/// App-side fetcher that signs every grant call as the Patron.
struct MCPActiveGrantsFetcher: ActiveGrantsFetching {
    func listActiveGrants(endpointURL: URL, patronNpub: String) async throws -> ListActiveGrantsResponse {
        try await MCPService().callListActiveGrants(endpointURL: endpointURL, patronNpub: patronNpub)
    }

    func revokeHolderGrants(
        endpointURL: URL,
        patronNpub: String,
        holderIds: [String],
        revokeAll: Bool
    ) async throws -> RevokeHolderGrantsResponse {
        try await MCPService().callRevokeHolderGrants(
            endpointURL: endpointURL,
            patronNpub: patronNpub,
            holderIds: holderIds,
            revokeAll: revokeAll
        )
    }

    func revokePeerGrants(
        endpointURL: URL,
        patronNpub: String,
        peerNpubs: [String],
        revokeAll: Bool
    ) async throws -> RevokePeerGrantsResponse {
        try await MCPService().callRevokePeerGrants(
            endpointURL: endpointURL,
            patronNpub: patronNpub,
            peerNpubs: peerNpubs,
            revokeAll: revokeAll
        )
    }
}

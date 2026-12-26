import Foundation

/// One OAuth / holder grant a Patron has outstanding at an operator.
public struct HolderGrant: Equatable, Sendable, Identifiable, Codable {
    public var holderId: String
    public var clientLabel: String?
    public var origin: String?
    public var userAgent: String?
    public var grantedAt: Int?
    public var expiresAt: Int?
    public var isCurrentHolder: Bool

    public var id: String { holderId }

    public init(
        holderId: String,
        clientLabel: String? = nil,
        origin: String? = nil,
        userAgent: String? = nil,
        grantedAt: Int? = nil,
        expiresAt: Int? = nil,
        isCurrentHolder: Bool = false
    ) {
        self.holderId = holderId
        self.clientLabel = clientLabel
        self.origin = origin
        self.userAgent = userAgent
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
        self.isCurrentHolder = isCurrentHolder
    }

    enum CodingKeys: String, CodingKey {
        case holderId = "holder_id"
        case clientLabel = "client_label"
        case origin
        case userAgent = "user_agent"
        case grantedAt = "granted_at"
        case expiresAt = "expires_at"
        case isCurrentHolder = "is_current_holder"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        holderId = try c.decode(String.self, forKey: .holderId)
        clientLabel = try c.decodeIfPresent(String.self, forKey: .clientLabel)
        origin = try c.decodeIfPresent(String.self, forKey: .origin)
        userAgent = try c.decodeIfPresent(String.self, forKey: .userAgent)
        grantedAt = ActiveGrantsDecoder.decodeEpoch(c, forKey: .grantedAt)
        expiresAt = ActiveGrantsDecoder.decodeEpoch(c, forKey: .expiresAt)
        isCurrentHolder = try c.decodeIfPresent(Bool.self, forKey: .isCurrentHolder) ?? false
    }
}

/// One peer grant a Patron has outstanding at an operator.
public struct PeerGrant: Equatable, Sendable, Identifiable, Codable {
    public var peerNpub: String
    public var expiresAt: Int?

    public var id: String { peerNpub }

    public init(peerNpub: String, expiresAt: Int? = nil) {
        self.peerNpub = peerNpub
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case peerNpub = "peer_npub"
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        peerNpub = try c.decode(String.self, forKey: .peerNpub)
        expiresAt = ActiveGrantsDecoder.decodeEpoch(c, forKey: .expiresAt)
    }
}

/// `list_active_grants` payload.
public struct ListActiveGrantsResponse: Equatable, Sendable, Codable {
    public var success: Bool
    public var patronNpub: String
    public var currentHolderId: String?
    public var authMode: String?
    public var holderGrants: [HolderGrant]
    public var peerGrants: [PeerGrant]

    public init(
        success: Bool = true,
        patronNpub: String = "",
        currentHolderId: String? = nil,
        authMode: String? = nil,
        holderGrants: [HolderGrant] = [],
        peerGrants: [PeerGrant] = []
    ) {
        self.success = success
        self.patronNpub = patronNpub
        self.currentHolderId = currentHolderId
        self.authMode = authMode
        self.holderGrants = holderGrants
        self.peerGrants = peerGrants
    }

    public var grantCount: Int { holderGrants.count + peerGrants.count }
    public var hasActiveGrants: Bool { grantCount > 0 }

    enum CodingKeys: String, CodingKey {
        case success
        case patronNpub = "patron_npub"
        case currentHolderId = "current_holder_id"
        case authMode = "auth_mode"
        case holderGrants = "holder_grants"
        case peerGrants = "peer_grants"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = try c.decodeIfPresent(Bool.self, forKey: .success) ?? true
        patronNpub = try c.decodeIfPresent(String.self, forKey: .patronNpub) ?? ""
        currentHolderId = try c.decodeIfPresent(String.self, forKey: .currentHolderId)
        authMode = try c.decodeIfPresent(String.self, forKey: .authMode)
        holderGrants = try c.decodeIfPresent([HolderGrant].self, forKey: .holderGrants) ?? []
        peerGrants = try c.decodeIfPresent([PeerGrant].self, forKey: .peerGrants) ?? []
    }
}

/// `revoke_holder_grants` payload.
public struct RevokeHolderGrantsResponse: Equatable, Sendable, Codable {
    public var success: Bool
    public var patronNpub: String
    public var revokedHolderIds: [String]
    public var revokedAll: Bool
    public var revokedCount: Int
    public var revokedCurrentHolder: Bool

    public init(
        success: Bool = true,
        patronNpub: String = "",
        revokedHolderIds: [String] = [],
        revokedAll: Bool = false,
        revokedCount: Int = 0,
        revokedCurrentHolder: Bool = false
    ) {
        self.success = success
        self.patronNpub = patronNpub
        self.revokedHolderIds = revokedHolderIds
        self.revokedAll = revokedAll
        self.revokedCount = revokedCount
        self.revokedCurrentHolder = revokedCurrentHolder
    }

    enum CodingKeys: String, CodingKey {
        case success
        case patronNpub = "patron_npub"
        case revokedHolderIds = "revoked_holder_ids"
        case revokedAll = "revoked_all"
        case revokedCount = "revoked_count"
        case revokedCurrentHolder = "revoked_current_holder"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = try c.decodeIfPresent(Bool.self, forKey: .success) ?? true
        patronNpub = try c.decodeIfPresent(String.self, forKey: .patronNpub) ?? ""
        revokedHolderIds = try c.decodeIfPresent([String].self, forKey: .revokedHolderIds) ?? []
        revokedAll = try c.decodeIfPresent(Bool.self, forKey: .revokedAll) ?? false
        revokedCount = try c.decodeIfPresent(Int.self, forKey: .revokedCount) ?? revokedHolderIds.count
        revokedCurrentHolder = try c.decodeIfPresent(Bool.self, forKey: .revokedCurrentHolder) ?? false
    }
}

/// `revoke_peer_grants` payload.
public struct RevokePeerGrantsResponse: Equatable, Sendable, Codable {
    public var success: Bool
    public var patronNpub: String
    public var revokedPeerNpubs: [String]
    public var revokedAll: Bool
    public var revokedCount: Int

    public init(
        success: Bool = true,
        patronNpub: String = "",
        revokedPeerNpubs: [String] = [],
        revokedAll: Bool = false,
        revokedCount: Int = 0
    ) {
        self.success = success
        self.patronNpub = patronNpub
        self.revokedPeerNpubs = revokedPeerNpubs
        self.revokedAll = revokedAll
        self.revokedCount = revokedCount
    }

    enum CodingKeys: String, CodingKey {
        case success
        case patronNpub = "patron_npub"
        case revokedPeerNpubs = "revoked_peer_npubs"
        case revokedAll = "revoked_all"
        case revokedCount = "revoked_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = try c.decodeIfPresent(Bool.self, forKey: .success) ?? true
        patronNpub = try c.decodeIfPresent(String.self, forKey: .patronNpub) ?? ""
        revokedPeerNpubs = try c.decodeIfPresent([String].self, forKey: .revokedPeerNpubs) ?? []
        revokedAll = try c.decodeIfPresent(Bool.self, forKey: .revokedAll) ?? false
        revokedCount = try c.decodeIfPresent(Int.self, forKey: .revokedCount) ?? revokedPeerNpubs.count
    }
}

/// JSON decoding for the Patron grant tools. Unwraps a `{"result": {...}}`
/// envelope when the wheel nests the payload.
public enum ActiveGrantsDecoder {
    public static func decodeList(_ data: Data) -> ListActiveGrantsResponse? {
        decode(ListActiveGrantsResponse.self, from: data)
    }

    public static func decodeList(_ text: String) -> ListActiveGrantsResponse? {
        guard let data = text.data(using: .utf8) else { return nil }
        return decodeList(data)
    }

    public static func decodeRevokeHolders(_ data: Data) -> RevokeHolderGrantsResponse? {
        decode(RevokeHolderGrantsResponse.self, from: data)
    }

    public static func decodeRevokeHolders(_ text: String) -> RevokeHolderGrantsResponse? {
        guard let data = text.data(using: .utf8) else { return nil }
        return decodeRevokeHolders(data)
    }

    public static func decodeRevokePeers(_ data: Data) -> RevokePeerGrantsResponse? {
        decode(RevokePeerGrantsResponse.self, from: data)
    }

    public static func decodeRevokePeers(_ text: String) -> RevokePeerGrantsResponse? {
        guard let data = text.data(using: .utf8) else { return nil }
        return decodeRevokePeers(data)
    }

    static func decodeEpoch<K: CodingKey>(
        _ container: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> Int? {
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return knownEpoch(value)
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
            return knownEpoch(Int(value))
        }
        if let text = try? container.decodeIfPresent(String.self, forKey: key),
           let value = Int(text) {
            return knownEpoch(value)
        }
        return nil
    }

    /// Pre-0.146.0 holder grants were backfilled with `granted_at = 0`.
    /// Non-positive epochs are sentinels for unknown, not Unix epoch dates.
    private static func knownEpoch(_ value: Int) -> Int? {
        value > 0 ? value : nil
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        if let payload = unwrappedPayload(from: data) {
            return try? decoder.decode(type, from: payload)
        }
        return try? decoder.decode(type, from: data)
    }

    private static func unwrappedPayload(from data: Data) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any] else {
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: result)
    }
}

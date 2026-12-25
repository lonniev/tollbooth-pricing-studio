import Foundation

/// Sample `list_active_grants` / revoke payloads matching the tollbooth-dpyc
/// Patron grant-tool contract. Used by unit tests and SwiftUI previews in
/// every build configuration.
public enum ActiveGrantsFixtures {
    public static let samplePatronNpub =
        "npub1sample0patron00000000000000000000000000000000000000000000"

    public static let samplePeerNpub =
        "npub1sample0peer000000000000000000000000000000000000000000000"

    public static let listActiveGrantsJSON = """
    {
      "success": true,
      "patron_npub": "npub1sample0patron00000000000000000000000000000000000000000000",
      "current_holder_id": null,
      "auth_mode": "direct_nostr",
      "holder_grants": [
        {
          "holder_id": "holder-chipin-web",
          "client_label": "ChipIn Web",
          "origin": "https://chipin.tollbooth-dpyc.com",
          "user_agent": "Safari 18 / macOS",
          "granted_at": 1766680000,
          "expires_at": 1766766400,
          "is_current_holder": false
        },
        {
          "holder_id": "holder-studio-ipad",
          "client_label": "Pricing Studio",
          "origin": "https://studio.tollbooth-dpyc.com",
          "user_agent": "PricingStudio / iPadOS",
          "granted_at": 1766683600,
          "expires_at": 1766770000,
          "is_current_holder": true
        }
      ],
      "peer_grants": [
        {
          "peer_npub": "npub1sample0peer000000000000000000000000000000000000000000000",
          "expires_at": 1766766400
        }
      ]
    }
    """

    public static let emptyListJSON = """
    {
      "success": true,
      "patron_npub": "npub1sample0patron00000000000000000000000000000000000000000000",
      "current_holder_id": null,
      "auth_mode": "direct_nostr",
      "holder_grants": [],
      "peer_grants": []
    }
    """

    public static let wrappedListJSON = """
    {
      "result": \(listActiveGrantsJSON)
    }
    """

    public static let revokeHoldersJSON = """
    {
      "success": true,
      "patron_npub": "npub1sample0patron00000000000000000000000000000000000000000000",
      "revoked_holder_ids": ["holder-chipin-web"],
      "revoked_all": false,
      "revoked_count": 1,
      "revoked_current_holder": false
    }
    """

    public static let revokeHoldersAllJSON = """
    {
      "success": true,
      "patron_npub": "npub1sample0patron00000000000000000000000000000000000000000000",
      "revoked_holder_ids": ["holder-chipin-web", "holder-studio-ipad"],
      "revoked_all": true,
      "revoked_count": 2,
      "revoked_current_holder": true
    }
    """

    public static let revokePeersJSON = """
    {
      "success": true,
      "patron_npub": "npub1sample0patron00000000000000000000000000000000000000000000",
      "revoked_peer_npubs": ["npub1sample0peer000000000000000000000000000000000000000000000"],
      "revoked_all": false,
      "revoked_count": 1
    }
    """

    public static let revokePeersAllJSON = """
    {
      "success": true,
      "patron_npub": "npub1sample0patron00000000000000000000000000000000000000000000",
      "revoked_peer_npubs": ["npub1sample0peer000000000000000000000000000000000000000000000"],
      "revoked_all": true,
      "revoked_count": 1
    }
    """

    public static var sampleList: ListActiveGrantsResponse {
        ActiveGrantsDecoder.decodeList(listActiveGrantsJSON)
            ?? ListActiveGrantsResponse()
    }

    public static var emptyList: ListActiveGrantsResponse {
        ActiveGrantsDecoder.decodeList(emptyListJSON)
            ?? ListActiveGrantsResponse()
    }
}

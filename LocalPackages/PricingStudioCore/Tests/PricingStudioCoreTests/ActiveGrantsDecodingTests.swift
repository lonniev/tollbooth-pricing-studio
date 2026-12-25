import XCTest
@testable import PricingStudioCore

final class ActiveGrantsDecodingTests: XCTestCase {

    func testListActiveGrantsDecodesHolderAndPeerRows() throws {
        let decoded = try XCTUnwrap(ActiveGrantsDecoder.decodeList(ActiveGrantsFixtures.listActiveGrantsJSON))
        XCTAssertTrue(decoded.success)
        XCTAssertEqual(decoded.patronNpub, ActiveGrantsFixtures.samplePatronNpub)
        XCTAssertNil(decoded.currentHolderId)
        XCTAssertEqual(decoded.authMode, "direct_nostr")
        XCTAssertEqual(decoded.holderGrants.count, 2)
        XCTAssertEqual(decoded.peerGrants.count, 1)

        let chipIn = try XCTUnwrap(decoded.holderGrants.first)
        XCTAssertEqual(chipIn.holderId, "holder-chipin-web")
        XCTAssertEqual(chipIn.clientLabel, "ChipIn Web")
        XCTAssertEqual(chipIn.origin, "https://chipin.tollbooth-dpyc.com")
        XCTAssertEqual(chipIn.userAgent, "Safari 18 / macOS")
        XCTAssertEqual(chipIn.grantedAt, 1_766_680_000)
        XCTAssertEqual(chipIn.expiresAt, 1_766_766_400)
        XCTAssertFalse(chipIn.isCurrentHolder)

        XCTAssertTrue(decoded.holderGrants[1].isCurrentHolder)
        XCTAssertEqual(decoded.peerGrants[0].peerNpub, ActiveGrantsFixtures.samplePeerNpub)
        XCTAssertEqual(decoded.peerGrants[0].expiresAt, 1_766_766_400)
        XCTAssertEqual(decoded.grantCount, 3)
    }

    func testListActiveGrantsUnwrapsResultEnvelopeAndDefaultsMissingArrays() throws {
        let wrapped = try XCTUnwrap(ActiveGrantsDecoder.decodeList(ActiveGrantsFixtures.wrappedListJSON))
        XCTAssertEqual(wrapped.holderGrants.count, 2)

        let sparse = """
        {"success": true, "patron_npub": "npub1abc"}
        """
        let decoded = try XCTUnwrap(ActiveGrantsDecoder.decodeList(sparse))
        XCTAssertEqual(decoded.holderGrants, [])
        XCTAssertEqual(decoded.peerGrants, [])
        XCTAssertFalse(decoded.hasActiveGrants)
    }

    func testListActiveGrantsAcceptsFractionalEpochs() throws {
        let json = """
        {
          "success": true,
          "patron_npub": "npub1abc",
          "holder_grants": [
            {"holder_id": "h1", "granted_at": 1766680000.9, "expires_at": "1766766400"}
          ],
          "peer_grants": []
        }
        """
        let decoded = try XCTUnwrap(ActiveGrantsDecoder.decodeList(json))
        XCTAssertEqual(decoded.holderGrants[0].grantedAt, 1_766_680_000)
        XCTAssertEqual(decoded.holderGrants[0].expiresAt, 1_766_766_400)
    }

    func testRevokeHolderAndPeerResponsesDecode() throws {
        let holders = try XCTUnwrap(ActiveGrantsDecoder.decodeRevokeHolders(ActiveGrantsFixtures.revokeHoldersJSON))
        XCTAssertTrue(holders.success)
        XCTAssertEqual(holders.revokedHolderIds, ["holder-chipin-web"])
        XCTAssertFalse(holders.revokedAll)
        XCTAssertEqual(holders.revokedCount, 1)
        XCTAssertFalse(holders.revokedCurrentHolder)

        let holdersAll = try XCTUnwrap(ActiveGrantsDecoder.decodeRevokeHolders(ActiveGrantsFixtures.revokeHoldersAllJSON))
        XCTAssertTrue(holdersAll.revokedAll)
        XCTAssertEqual(holdersAll.revokedCount, 2)
        XCTAssertTrue(holdersAll.revokedCurrentHolder)

        let peers = try XCTUnwrap(ActiveGrantsDecoder.decodeRevokePeers(ActiveGrantsFixtures.revokePeersJSON))
        XCTAssertEqual(peers.revokedPeerNpubs, [ActiveGrantsFixtures.samplePeerNpub])
        XCTAssertEqual(peers.revokedCount, 1)
        XCTAssertFalse(peers.revokedAll)

        let peersAll = try XCTUnwrap(ActiveGrantsDecoder.decodeRevokePeers(ActiveGrantsFixtures.revokePeersAllJSON))
        XCTAssertTrue(peersAll.revokedAll)
        XCTAssertEqual(peersAll.revokedCount, 1)
    }

    func testUnsupportedAndJSONFailuresNeverLeakRawPayloads() {
        XCTAssertTrue(ActiveGrantsErrorCopy.isUnsupported("Method not found"))
        XCTAssertTrue(ActiveGrantsErrorCopy.isUnsupported("Tool 'list_active_grants' not found on operator endpoint"))
        XCTAssertTrue(ActiveGrantsErrorCopy.isUnsupported("unknown tool list_active_grants"))
        XCTAssertEqual(
            ActiveGrantsErrorCopy.display("MCP tool call failed: Method not found"),
            ActiveGrantsErrorCopy.unsupportedLabel
        )

        let jsonDump = #"HTTP 500: {"success":false,"error":"vault locked","request_id":"abc"}"#
        let shown = ActiveGrantsErrorCopy.display(jsonDump)
        XCTAssertEqual(shown, "vault locked")
        XCTAssertFalse(shown.contains("{"))
        XCTAssertFalse(shown.contains("request_id"))

        let opaque = #"MCP tool call failed: {"success":false}"#
        XCTAssertEqual(ActiveGrantsErrorCopy.display(opaque), ActiveGrantsErrorCopy.loadFailed)
        XCTAssertFalse(ActiveGrantsErrorCopy.display(opaque).contains("{"))
    }

    func testPresentationLabelsStayCompact() {
        let grant = ActiveGrantsFixtures.sampleList.holderGrants[0]
        XCTAssertEqual(ActiveGrantsPresentation.holderTitle(grant), "ChipIn Web")
        XCTAssertEqual(ActiveGrantsPresentation.shortUserAgent(grant.userAgent), "Safari 18 / macOS")
        XCTAssertEqual(
            ActiveGrantsPresentation.peerTitle(npub: ActiveGrantsFixtures.samplePeerNpub, friendlyName: "Ada"),
            "Ada"
        )
        XCTAssertEqual(ActiveGrantsPresentation.grantCountLabel(holders: 2, peers: 1), "2 proxy · 1 peer")
        XCTAssertEqual(ActiveGrantsPresentation.selectedCountLabel(3), "3 selected")
        XCTAssertEqual(ActiveGrantsPresentation.revokeFeedback(revokedCount: 2, failedOperators: 0), "Revoked 2 grants")
    }
}

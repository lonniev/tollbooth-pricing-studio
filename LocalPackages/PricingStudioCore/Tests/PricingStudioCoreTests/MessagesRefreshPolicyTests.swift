import XCTest
@testable import PricingStudioCore

/// A DM for an identity keyed mid-session (Secure Courier onboarding) arrives
/// as silent backfill: it never bumps unread. The Messages tab must still
/// re-read, without turning every poll heartbeat into a relay fetch.
final class MessagesRefreshPolicyTests: XCTestCase {

    func testSilentBackfillRefreshesTheOpenMessagesTab() {
        XCTAssertTrue(MessagesRefreshPolicy.shouldRefreshOnHeartbeat(unreadCount: 0, inboxChanged: true))
    }

    func testUnreadStillRefreshes() {
        XCTAssertTrue(MessagesRefreshPolicy.shouldRefreshOnHeartbeat(unreadCount: 2, inboxChanged: false))
    }

    func testBareHeartbeatDoesNotRefetch() {
        XCTAssertFalse(MessagesRefreshPolicy.shouldRefreshOnHeartbeat(unreadCount: 0, inboxChanged: false))
    }

    func testEmptyCachedListNeverAnswersALoad() {
        XCTAssertFalse(MessagesRefreshPolicy.cacheCanAnswerLoad(
            cachedConversationCount: 0, age: 1, cacheDuration: 120
        ))
    }

    func testFreshNonEmptyCacheAnswersALoad() {
        XCTAssertTrue(MessagesRefreshPolicy.cacheCanAnswerLoad(
            cachedConversationCount: 1, age: 30, cacheDuration: 120
        ))
    }

    func testStaleCacheDoesNotAnswerALoad() {
        XCTAssertFalse(MessagesRefreshPolicy.cacheCanAnswerLoad(
            cachedConversationCount: 3, age: 121, cacheDuration: 120
        ))
    }

    func testReselectingTheSameKeyedIdentityReloads() {
        XCTAssertTrue(MessagesRefreshPolicy.shouldReloadOnReselect(hasNsec: true))
        XCTAssertFalse(MessagesRefreshPolicy.shouldReloadOnReselect(hasNsec: false))
    }
}

import XCTest
@testable import PricingStudioCore

final class WatchBuildInfoTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testFaceLineShowsVersionBuildAndShortCommit() {
        let line = WatchRunningBuild(
            marketingVersion: "1.23.4",
            build: "482",
            commit: "08d2aaa5fffaa9f9754c7f0b33515efb2bfe8d6f"
        ).faceLine
        XCTAssertEqual(line, "1.23.4 (482) · 08d2aaa")
        XCTAssertFalse(line.contains("\n"))
    }

    func testFaceLineOmitsAnUnstampedCommit() {
        let placeholders = ["$(GIT_COMMIT)", "", "   ", "unknown", "08d2aaa-dirty", "abc"]
        for raw in placeholders {
            let line = WatchRunningBuild(marketingVersion: "1.23.4", build: "482", commit: raw).faceLine
            XCTAssertEqual(line, "1.23.4 (482)", raw)
            XCTAssertFalse(line.contains("\n"))
        }
        XCTAssertNil(WatchRunningBuild.normalizedCommit(nil))
    }

    func testFaceLineStaysOneLineForALongBuildOnANarrowWatch() {
        // 41mm is the narrow face. This string is the long case the caption
        // scales onto one line: marketing version, a six-digit build, seven hex.
        let line = WatchRunningBuild(
            marketingVersion: " 10.20.30 ",
            build: "999999",
            commit: "ABCDEFG"
        ).faceLine
        XCTAssertEqual(line, "10.20.30 (999999) · abcdefg")
        XCTAssertFalse(line.contains("\n"))
        XCTAssertLessThanOrEqual(line.count, 32)
    }

    func testUpdateNoticeOnlyWhenThePublishedBuildIsNewer() {
        XCTAssertNil(WatchUpdateNotice.text(runningBuild: 482, publishedBuild: 482))
        XCTAssertNil(WatchUpdateNotice.text(runningBuild: 482, publishedBuild: 481))
        XCTAssertEqual(
            WatchUpdateNotice.text(runningBuild: 482, publishedBuild: 490),
            "Update available, build 490.\nOpen TestFlight on your iPhone."
        )
    }

    func testCatalogParseReadsTheReleaseFileAndRejectsAnythingElse() throws {
        let catalog = Data("{\"version\":\"1.23.4\",\"build\":490,\"commit\":\"08d2aaa\"}".utf8)
        let parsed = try XCTUnwrap(WatchBuildCatalog.parse(catalog))
        XCTAssertEqual(parsed.marketingVersion, "1.23.4")
        XCTAssertEqual(parsed.build, 490)
        XCTAssertEqual(parsed.commit, "08d2aaa")

        let numericString = Data("{\"version\":\"1.23.4\",\"build\":\"491\"}".utf8)
        XCTAssertEqual(WatchBuildCatalog.parse(numericString)?.build, 491)
        XCTAssertNil(WatchBuildCatalog.parse(numericString)?.commit)

        XCTAssertNil(WatchBuildCatalog.parse(Data("nope".utf8)))
        XCTAssertNil(WatchBuildCatalog.parse(Data("<html>not found</html>".utf8)))
        XCTAssertNil(WatchBuildCatalog.parse(Data("{\"version\":\"1.23.4\"}".utf8)))
        XCTAssertNil(WatchBuildCatalog.parse(Data("{\"version\":\"v1.23.4\",\"build\":1}".utf8)))
        XCTAssertNil(WatchBuildCatalog.parse(Data("{\"version\":\"1.23.4\",\"build\":true}".utf8)))
        XCTAssertNil(WatchBuildCatalog.parse(Data("{\"version\":\"1.23.4\",\"build\":0}".utf8)))
        XCTAssertNil(WatchBuildCatalog.parse(Data("{\"version\":\"1.23.4\",\"build\":1.5}".utf8)))
    }

    func testLatestCatalogURLIsTheGitHubReleaseAsset() {
        let url = WatchBuildCatalog.latestBuildURL
        XCTAssertEqual(url.host, "github.com")
        XCTAssertEqual(url.lastPathComponent, "watch-build.json")
        XCTAssertTrue(url.path.contains("/releases/latest/download/"))
    }

    func testUpdateCheckIsThrottledToAFewHours() {
        XCTAssertEqual(WatchUpdateNotice.minimumInterval, 4 * 60 * 60)
        XCTAssertTrue(WatchUpdateNotice.shouldCheck(lastAttempt: nil, now: now))
        XCTAssertFalse(WatchUpdateNotice.shouldCheck(lastAttempt: now, now: now.addingTimeInterval(60)))
        XCTAssertFalse(
            WatchUpdateNotice.shouldCheck(
                lastAttempt: now,
                now: now.addingTimeInterval(WatchUpdateNotice.minimumInterval - 1)
            )
        )
        XCTAssertTrue(
            WatchUpdateNotice.shouldCheck(
                lastAttempt: now,
                now: now.addingTimeInterval(WatchUpdateNotice.minimumInterval)
            )
        )
    }

    func testAFailedUpdateCheckKeepsTheNoticeAndDoesNotRetryImmediately() {
        var clock = WatchUpdateClock()
        var fetches = 0
        let ran = clock.attempt(now: now, runningBuild: 10) {
            fetches += 1
            return nil
        }
        XCTAssertTrue(ran)
        XCTAssertEqual(fetches, 1)
        XCTAssertNil(clock.notice)
        XCTAssertEqual(clock.lastAttempt, now)

        let skipped = clock.attempt(now: now.addingTimeInterval(60), runningBuild: 10) {
            fetches += 1
            return Data("{\"version\":\"1.0.0\",\"build\":99}".utf8)
        }
        XCTAssertFalse(skipped)
        XCTAssertEqual(fetches, 1, "inside the interval Restart and launch must not fetch")
        XCTAssertNil(clock.notice)

        clock.notice = WatchUpdateNotice.text(runningBuild: 10, publishedBuild: 12)
        let later = now.addingTimeInterval(WatchUpdateNotice.minimumInterval)
        let failed = clock.attempt(now: later, runningBuild: 10) {
            fetches += 1
            return Data("nope".utf8)
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(
            clock.notice,
            "Update available, build 12.\nOpen TestFlight on your iPhone.",
            "an unreadable catalog leaves the notice alone"
        )

        let current = later.addingTimeInterval(WatchUpdateNotice.minimumInterval)
        let cleared = clock.attempt(now: current, runningBuild: 12) {
            fetches += 1
            return Data("{\"version\":\"1.23.4\",\"build\":12}".utf8)
        }
        XCTAssertTrue(cleared)
        XCTAssertNil(clock.notice, "a catalog that is not newer clears the notice")
    }

    func testANewerCatalogReplacesTheNotice() {
        var clock = WatchUpdateClock(
            lastAttempt: now,
            notice: "Update available, build 11.\nOpen TestFlight on your iPhone."
        )
        let later = now.addingTimeInterval(WatchUpdateNotice.minimumInterval)
        let ran = clock.attempt(now: later, runningBuild: 10) {
            Data("{\"version\":\"1.23.4\",\"build\":15,\"commit\":\"abcdefg\"}".utf8)
        }
        XCTAssertTrue(ran)
        XCTAssertEqual(
            clock.notice,
            "Update available, build 15.\nOpen TestFlight on your iPhone."
        )
    }

    func testCatalogFetchFailsSilently() async {
        let url = WatchBuildCatalog.latestBuildURL
        let refused = await WatchBuildCatalogClient.payload(
            from: url,
            transport: ScriptedCatalog(result: .success((
                Data("no".utf8),
                HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            )))
        )
        XCTAssertNil(refused)

        let empty = await WatchBuildCatalogClient.payload(
            from: url,
            transport: ScriptedCatalog(result: .success((
                Data(),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )))
        )
        XCTAssertNil(empty)

        struct Offline: Error {}
        let thrown = await WatchBuildCatalogClient.payload(
            from: url,
            transport: ScriptedCatalog(result: .failure(Offline()))
        )
        XCTAssertNil(thrown)

        let body = Data("{\"version\":\"1.23.4\",\"build\":20}".utf8)
        let ok = await WatchBuildCatalogClient.payload(
            from: url,
            transport: ScriptedCatalog(result: .success((
                body,
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )))
        )
        XCTAssertEqual(ok, body)
        XCTAssertEqual(
            WatchUpdateNotice.apply(previousNotice: "keep", runningBuild: 20, payload: refused),
            "keep"
        )
        XCTAssertEqual(
            WatchUpdateNotice.apply(previousNotice: "keep", runningBuild: 20, payload: Data("nope".utf8)),
            "keep"
        )
    }
}

private struct ScriptedCatalog: WatchBuildCatalogTransport, @unchecked Sendable {
    var result: Result<(Data, HTTPURLResponse), Error>

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try result.get()
    }
}

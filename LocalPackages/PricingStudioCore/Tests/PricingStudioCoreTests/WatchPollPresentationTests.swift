import XCTest
@testable import PricingStudioCore

/// The sentence the wrist showed during the jade-flame session, and must
/// not show for a cancellation or for one key's blip.
private let unreachable = "Couldn't reach Tollbooth DPYC. Your Watch will try again."
private let offline = "The Internet connection appears to be offline."

final class WatchPollPresentationTests: XCTestCase {

    func testCancellationIsNotAnOutage() {
        XCTAssertEqual(WatchWireFault.classify(CancellationError()), .cancelled)
        XCTAssertEqual(WatchWireFault.classify(URLError(.cancelled)), .cancelled)
        XCTAssertEqual(WatchWireFault.classify(WatchifierClientError.cancelled), .cancelled)
        XCTAssertEqual(
            WatchWireFault.classify(WatchifierClientError.transport("The request was cancelled.")),
            .cancelled
        )
        XCTAssertEqual(
            WatchWireFault.classify(WatchifierClientError.transport("NSURLErrorDomain error -999.")),
            .cancelled
        )
        let leaked = WatchAllowAccessFace.message(forTechnical: "The request was cancelled.")
        XCTAssertNotEqual(leaked, unreachable)
        XCTAssertEqual(
            WatchPollPresentation.faceUpdate(failed: [], successfulKeyCount: 0, loadedItemCount: 0),
            .unchanged
        )
        XCTAssertEqual(
            WatchPollPresentation.followUp(successfulKeyCount: 0, failed: [], cancelledCount: 2),
            .retryTransport
        )
    }

    func testOneKeysTransportFailureDoesNotHijackAnotherKeysSuccess() {
        let face = WatchPollPresentation.faceUpdate(
            failed: [WatchKeyFault(message: offline, kind: .transient)],
            successfulKeyCount: 1,
            loadedItemCount: 0
        )
        XCTAssertEqual(face, .clear)
        XCTAssertEqual(
            WatchPollPresentation.replacementItems(successfulKeyCount: 1, merged: ["grant"]),
            ["grant"]
        )
        XCTAssertEqual(
            WatchPollPresentation.followUp(
                successfulKeyCount: 1,
                failed: [WatchKeyFault(message: offline, kind: .transient)],
                cancelledCount: 0
            ),
            .recovered
        )
    }

    func testTransportFailureDoesNotReplaceAGrantAlreadyLoaded() {
        let face = WatchPollPresentation.faceUpdate(
            failed: [
                WatchKeyFault(message: offline, kind: .transient),
                WatchKeyFault(message: "The network connection was lost.", kind: .transient),
            ],
            successfulKeyCount: 0,
            loadedItemCount: 2
        )
        XCTAssertEqual(face, .clear)
        XCTAssertNil(
            WatchPollPresentation.replacementItems(successfulKeyCount: 0, merged: [String]()),
            "no successful key means the loaded grant stays"
        )
        XCTAssertEqual(
            WatchPollPresentation.followUp(
                successfulKeyCount: 0,
                failed: [WatchKeyFault(message: offline, kind: .transient)],
                cancelledCount: 0
            ),
            .retryTransport
        )
    }

    func testOutageOnlyWhenEveryKeyFailsAndNothingIsLoaded() {
        let face = WatchPollPresentation.faceUpdate(
            failed: [WatchKeyFault(message: offline, kind: .transient)],
            successfulKeyCount: 0,
            loadedItemCount: 0
        )
        XCTAssertEqual(face, .show(unreachable))
        let emptyAnswer = WatchPollPresentation.replacementItems(
            successfulKeyCount: 1,
            merged: [String]()
        )
        XCTAssertEqual(emptyAnswer, [], "a key that answered empty is All Clear, not an outage")
    }

    func testTerminalFailureStillSurfacesWhenATransportBlipIsBesideIt() {
        let face = WatchPollPresentation.faceUpdate(
            failed: [
                WatchKeyFault(message: offline, kind: .transient),
                WatchKeyFault(
                    message: "Watchifier HTTP 401: {\"error\":\"bad signature\"}",
                    kind: .terminal
                ),
            ],
            successfulKeyCount: 0,
            loadedItemCount: 0
        )
        guard case .show(let text) = face else {
            return XCTFail("expected the key sentence, got \(face)")
        }
        XCTAssertTrue(text.contains("saved keys"))
        XCTAssertNotEqual(text, unreachable)
        XCTAssertFalse(text.contains("401"))
        XCTAssertFalse(text.contains("bad signature"))
    }

    func testHTTP503IsTransientAnd401IsTerminal() {
        let unavailable = WatchifierClientError.http(status: 503, code: nil, message: "unavailable")
        guard case .transient = WatchWireFault.classify(unavailable) else {
            return XCTFail("503 should retry")
        }
        let denied = WatchifierClientError.http(status: 401, code: nil, message: "bad signature")
        guard case .terminal(let message) = WatchWireFault.classify(denied) else {
            return XCTFail("401 is a key problem, not a blip")
        }
        XCTAssertTrue(message.contains("401"))
        XCTAssertEqual(
            WatchPollPresentation.followUp(
                successfulKeyCount: 0,
                failed: [WatchKeyFault(message: message, kind: .terminal)],
                cancelledCount: 0
            ),
            .terminal
        )
    }
}

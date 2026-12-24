import XCTest
@testable import PricingStudioCore

final class TopologyCanvasZoomTests: XCTestCase {

    func testWideGraphFitsToViewportWidth() {
        let scale = TopologyCanvasZoom.fitScale(
            viewportWidth: 800,
            viewportHeight: 600,
            contentWidth: 2000,
            contentHeight: 700,
            padding: 16
        )
        XCTAssertEqual(scale, (800 - 32) / 2000, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(scale, TopologyCanvasZoom.minScale)
        XCTAssertLessThanOrEqual(scale, TopologyCanvasZoom.maxScale)
    }

    func testTallGraphFitsToViewportHeight() {
        let scale = TopologyCanvasZoom.fitScale(
            viewportWidth: 800,
            viewportHeight: 600,
            contentWidth: 700,
            contentHeight: 1800,
            padding: 16
        )
        XCTAssertEqual(scale, (600 - 32) / 1800, accuracy: 0.0001)
    }

    func testZeroAndTinyBoundsFallBackThenClamp() {
        XCTAssertEqual(
            TopologyCanvasZoom.fitScale(
                viewportWidth: 0,
                viewportHeight: 600,
                contentWidth: 400,
                contentHeight: 400
            ),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            TopologyCanvasZoom.fitScale(
                viewportWidth: 800,
                viewportHeight: 600,
                contentWidth: 0,
                contentHeight: 400
            ),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            TopologyCanvasZoom.fitScale(
                viewportWidth: -10,
                viewportHeight: 600,
                contentWidth: 400,
                contentHeight: 400
            ),
            1,
            accuracy: 0.0001
        )

        let tinyViewport = TopologyCanvasZoom.fitScale(
            viewportWidth: 40,
            viewportHeight: 40,
            contentWidth: 4000,
            contentHeight: 4000,
            padding: 16
        )
        XCTAssertEqual(tinyViewport, TopologyCanvasZoom.minScale, accuracy: 0.0001)
    }

    func testFitAndButtonsClampToMinAndMax() {
        let hugeFill = TopologyCanvasZoom.fitScale(
            viewportWidth: 2000,
            viewportHeight: 2000,
            contentWidth: 100,
            contentHeight: 100,
            padding: 16
        )
        XCTAssertEqual(hugeFill, TopologyCanvasZoom.maxScale, accuracy: 0.0001)

        XCTAssertEqual(TopologyCanvasZoom.clamp(0.1), TopologyCanvasZoom.minScale, accuracy: 0.0001)
        XCTAssertEqual(TopologyCanvasZoom.clamp(9), TopologyCanvasZoom.maxScale, accuracy: 0.0001)
        XCTAssertEqual(TopologyCanvasZoom.zoomedOut(from: 0.26), TopologyCanvasZoom.minScale, accuracy: 0.0001)
        XCTAssertEqual(TopologyCanvasZoom.zoomedIn(from: 2.3), TopologyCanvasZoom.maxScale, accuracy: 0.0001)
        XCTAssertEqual(TopologyCanvasZoom.clamp(1), 1, accuracy: 0.0001)
    }
}

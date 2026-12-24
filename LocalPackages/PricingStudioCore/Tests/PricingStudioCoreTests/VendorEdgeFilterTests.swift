import XCTest
@testable import PricingStudioCore

final class VendorEdgeFilterTests: XCTestCase {

    private let edges: [VendorEdge] = (1...15).map { index in
        VendorEdge(
            operatorId: index <= 3 ? "op-selected" : "op-\(index)",
            vendorId: "vendor:host-\(index)",
            costSats: Double(100 - index)
        )
    } + [
        VendorEdge(operatorId: "op-other", vendorId: "vendor:shared", costSats: 5)
    ]

    func testSelectionShowsOnlyIncidentVendorEdges() {
        let visible = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .overview,
            selectedNodeId: "op-selected",
            selectedIsVendor: false
        )
        XCTAssertEqual(Set(visible.map(\.operatorId)), ["op-selected"])
        XCTAssertEqual(visible.count, 3)
    }

    func testSelectingAVendorShowsIncidentOperatorEdges() {
        let visible = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .aliveness,
            selectedNodeId: "vendor:shared",
            selectedIsVendor: true
        )
        XCTAssertEqual(visible.map(\.vendorId), ["vendor:shared"])
        XCTAssertEqual(visible.map(\.operatorId), ["op-other"])
    }

    func testMoneyLensAddsTopTwelveByCostWithoutSelection() {
        let visible = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .money,
            selectedNodeId: nil,
            selectedIsVendor: false
        )
        XCTAssertEqual(visible.count, 12)
        XCTAssertEqual(visible.map(\.costSats).min(), 88)
        XCTAssertFalse(visible.contains(where: { $0.costSats < 88 }))
    }

    func testMoneyLensUnionsSelectionWithTopTwelve() {
        let visible = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .money,
            selectedNodeId: "op-other",
            selectedIsVendor: false
        )
        XCTAssertTrue(visible.contains(where: { $0.operatorId == "op-other" }))
        XCTAssertGreaterThanOrEqual(visible.count, 12)
    }

    func testOverviewWithoutSelectionHidesVendorEdges() {
        let visible = VendorEdgeFilter.visibleEdges(
            edges: edges,
            lens: .overview,
            selectedNodeId: nil,
            selectedIsVendor: false
        )
        XCTAssertTrue(visible.isEmpty)
    }
}

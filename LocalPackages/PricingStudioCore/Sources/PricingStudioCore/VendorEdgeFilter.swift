import Foundation

public struct VendorEdge: Equatable, Sendable, Hashable, Identifiable {
    public var id: String { "\(operatorId)->\(vendorId)" }
    public var operatorId: String
    public var vendorId: String
    public var costSats: Double

    public init(operatorId: String, vendorId: String, costSats: Double) {
        self.operatorId = operatorId
        self.vendorId = vendorId
        self.costSats = costSats
    }
}

/// Keep the vendor graph readable: selection, an incident vendor, or the
/// top 12 cost edges in the Money lens. Everything else stays hidden.
public enum VendorEdgeFilter {
    public static let moneyTopCount = 12

    public static func visibleEdges(
        edges: [VendorEdge],
        lens: TopologyLens,
        selectedNodeId: String?,
        selectedIsVendor: Bool
    ) -> [VendorEdge] {
        var chosen: [String: VendorEdge] = [:]

        if let selected = selectedNodeId, !selected.isEmpty {
            for edge in edges {
                if selectedIsVendor {
                    if edge.vendorId == selected { chosen[edge.id] = edge }
                } else if edge.operatorId == selected {
                    chosen[edge.id] = edge
                }
            }
        }

        if lens == .money {
            let ranked = edges.sorted { lhs, rhs in
                if lhs.costSats != rhs.costSats { return lhs.costSats > rhs.costSats }
                return lhs.id < rhs.id
            }
            for edge in ranked.prefix(moneyTopCount) {
                chosen[edge.id] = edge
            }
        }

        return chosen.values.sorted { $0.id < $1.id }
    }

    public static func vendorId(forHost host: String) -> String {
        "vendor:\(host.lowercased())"
    }
}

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

    /// Layer 1 self-sensed vendor observation from an operator's `service_status`.
    public struct Layer1VendorObservation: Equatable, Sendable {
        public var operatorId: String
        public var host: String
        public var name: String
        public var costSats: Double
        public var durationSeconds: Double

        public init(
            operatorId: String,
            host: String,
            name: String,
            costSats: Double = 0,
            durationSeconds: Double = 0
        ) {
            self.operatorId = operatorId
            self.host = host
            self.name = name
            self.costSats = costSats
            self.durationSeconds = durationSeconds
        }

        public var weight: Double {
            costSats > 0 ? costSats : durationSeconds
        }
    }

    /// Extra vendor node that Layer 1 still needs after Layer 2's canonical band.
    public struct ExtraVendorNode: Equatable, Sendable {
        public var id: String
        public var displayName: String

        public init(id: String, displayName: String) {
            self.id = id
            self.displayName = displayName
        }
    }

    /// Canonical Layer 2 vendor ids, longest token first so `openrouter`
    /// wins over a shorter accidental substring.
    private static let canonicalMatchers: [(token: String, vendorId: String)] = [
        ("openrouter", "openrouter"),
        ("anthropic", "anthropic"),
        ("cloudflare", "cloudflare"),
        ("btcpay", "btcpay"),
        ("fastmcp", "horizon"),
        ("horizon", "horizon"),
        ("neon", "neon"),
        ("modal", "modal"),
    ]

    /// Map a Layer 1 host or display name onto a canonical Layer 2 vendor id.
    public static func canonicalVendorId(host: String, name: String) -> String? {
        let haystack = "\(host) \(name)".lowercased()
        for matcher in canonicalMatchers where haystack.contains(matcher.token) {
            return matcher.vendorId
        }
        return nil
    }

    /// Resolve the topology node id a Layer 1 vendor should attach to.
    /// When Layer 2 is present, known vendors collapse onto `vendor:neon`
    /// and friends; unknown hosts keep `vendorId(forHost:)`.
    public static func resolvedVendorId(
        host: String,
        name: String,
        canonicalize: Bool
    ) -> String {
        if canonicalize, let canonical = canonicalVendorId(host: host, name: name) {
            return VendorSpend.topologyId(for: canonical)
        }
        return vendorId(forHost: host)
    }

    public static func layer1Edges(
        observations: [Layer1VendorObservation],
        canonicalize: Bool
    ) -> [VendorEdge] {
        var best: [String: VendorEdge] = [:]
        for observation in observations {
            let vendorId = resolvedVendorId(
                host: observation.host,
                name: observation.name,
                canonicalize: canonicalize
            )
            let edge = VendorEdge(
                operatorId: observation.operatorId,
                vendorId: vendorId,
                costSats: observation.weight
            )
            if let existing = best[edge.id], existing.costSats >= edge.costSats {
                continue
            }
            best[edge.id] = edge
        }
        return best.values.sorted { $0.id < $1.id }
    }

    /// Union Layer 2 billed edges with Layer 1 self-sensed edges.
    /// Duplicate `(operatorId, vendorId)` pairs keep the Layer 2 cost when
    /// it is positive, otherwise the Layer 1 weight.
    public static func mergedEdges(
        layer2: [VendorEdge],
        layer1: [Layer1VendorObservation],
        canonicalize: Bool
    ) -> [VendorEdge] {
        var merged: [String: VendorEdge] = [:]
        for edge in layer1Edges(observations: layer1, canonicalize: canonicalize) {
            merged[edge.id] = edge
        }
        for edge in layer2 {
            if let existing = merged[edge.id] {
                if edge.costSats > 0 {
                    merged[edge.id] = edge
                } else {
                    merged[edge.id] = existing
                }
            } else {
                merged[edge.id] = edge
            }
        }
        return merged.values.sorted { $0.id < $1.id }
    }

    /// Layer 1 vendors whose resolved ids are missing from the Layer 2 band.
    public static func extraVendorNodes(
        observations: [Layer1VendorObservation],
        existingIds: Set<String>,
        canonicalize: Bool
    ) -> [ExtraVendorNode] {
        var seen: [String: ExtraVendorNode] = [:]
        for observation in observations {
            let id = resolvedVendorId(
                host: observation.host,
                name: observation.name,
                canonicalize: canonicalize
            )
            guard !existingIds.contains(id), seen[id] == nil else { continue }
            let display = observation.name.isEmpty ? observation.host : observation.name
            seen[id] = ExtraVendorNode(id: id, displayName: display)
        }
        return seen.values.sorted { $0.displayName < $1.displayName }
    }
}

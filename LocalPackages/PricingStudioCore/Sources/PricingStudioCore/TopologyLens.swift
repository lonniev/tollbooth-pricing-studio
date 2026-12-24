import Foundation

/// Header lens that re-weights node size, fill, and edge visibility.
public enum TopologyLens: String, CaseIterable, Sendable, Identifiable {
    case overview
    case aliveness
    case resources
    case money

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .overview: return "Overview"
        case .aliveness: return "Aliveness"
        case .resources: return "Resources"
        case .money: return "Money"
        }
    }

    public var pickerLabel: String {
        switch self {
        case .money: return "Money & Margin"
        default: return shortLabel
        }
    }
}

public struct LensAppearance: Equatable, Sendable {
    /// Multiplier applied to the tier's base radius.
    public var radiusScale: Double
    public var fillOpacity: Double
    public var edgeOpacity: Double
    /// 0...1 heatmap intensity used when zoomed out.
    public var heatmap: Double

    public init(radiusScale: Double, fillOpacity: Double, edgeOpacity: Double, heatmap: Double) {
        self.radiusScale = radiusScale
        self.fillOpacity = fillOpacity
        self.edgeOpacity = edgeOpacity
        self.heatmap = heatmap
    }
}

public enum TopologyLensWeighting {
    public static func appearance(
        lens: TopologyLens,
        vitals: NodeVitals?,
        fleetMaxBurn: Double = 1
    ) -> LensAppearance {
        let sensed = vitals?.selfSensing == true
        switch lens {
        case .overview:
            return LensAppearance(
                radiusScale: 1,
                fillOpacity: 0.22,
                edgeOpacity: 0.30,
                heatmap: sensed ? (vitals?.demand ?? 0.35) : 0.15
            )
        case .aliveness:
            let heat: Double
            switch vitals?.aliveness ?? .unknown {
            case .live: heat = 0.9
            case .stale: heat = 0.55
            case .down: heat = 0.2
            case .unknown: heat = 0.12
            }
            let scale: Double
            switch vitals?.aliveness ?? .unknown {
            case .live: scale = 1.15
            case .stale: scale = 1.0
            case .down: scale = 0.85
            case .unknown: scale = 0.8
            }
            return LensAppearance(
                radiusScale: scale,
                fillOpacity: sensed ? 0.85 : 0.18,
                edgeOpacity: 0.35,
                heatmap: heat
            )
        case .resources:
            let pressure = vitals?.resourcePressure ?? 0
            return LensAppearance(
                radiusScale: 0.75 + pressure * 0.7,
                fillOpacity: sensed ? 0.35 + pressure * 0.5 : 0.16,
                edgeOpacity: 0.18,
                heatmap: sensed ? pressure : 0.1
            )
        case .money:
            let burn = vitals?.burnSatsPerDay ?? 0
            let denom = max(fleetMaxBurn, 1)
            let size = sensed ? min(1.6, 0.7 + (burn / denom) * 0.9) : 0.75
            let margin = vitals?.netMarginSatsPerDay ?? 0
            let heat: Double
            if !sensed {
                heat = 0.1
            } else if margin >= 0 {
                heat = 0.75
            } else {
                heat = 0.25
            }
            return LensAppearance(
                radiusScale: size,
                fillOpacity: sensed ? 0.7 : 0.16,
                edgeOpacity: 0.22,
                heatmap: heat
            )
        }
    }

    /// Tree edges stay visible in Overview and Aliveness; Resources and
    /// Money fade them so vendor / metric overlays can be read.
    public static func treeEdgeOpacity(lens: TopologyLens) -> Double {
        appearance(lens: lens, vitals: nil).edgeOpacity
    }
}

public enum SemanticZoomBand: String, Equatable, Sendable {
    case heatmap
    case names
    case metrics

    public static func band(scale: Double) -> SemanticZoomBand {
        if scale < 0.72 { return .heatmap }
        if scale < 1.28 { return .names }
        return .metrics
    }
}

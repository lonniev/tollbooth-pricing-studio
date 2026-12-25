import Foundation

/// Compact fleet rollup for the topology telemetry bar.
public struct FleetTelemetrySnapshot: Equatable, Sendable {
    public var burnSatsPerDay: Double
    public var idleFloorSatsPerDay: Double
    public var projected30DaySats: Double
    public var patronRevenueSatsPerDay: Double
    public var netMarginSatsPerDay: Double
    public var alertCount: Int
    public var selfSensingCount: Int
    public var selfSensingCapacity: Int

    public init(
        burnSatsPerDay: Double,
        idleFloorSatsPerDay: Double,
        projected30DaySats: Double,
        patronRevenueSatsPerDay: Double,
        netMarginSatsPerDay: Double,
        alertCount: Int,
        selfSensingCount: Int,
        selfSensingCapacity: Int
    ) {
        self.burnSatsPerDay = burnSatsPerDay
        self.idleFloorSatsPerDay = idleFloorSatsPerDay
        self.projected30DaySats = projected30DaySats
        self.patronRevenueSatsPerDay = patronRevenueSatsPerDay
        self.netMarginSatsPerDay = netMarginSatsPerDay
        self.alertCount = alertCount
        self.selfSensingCount = selfSensingCount
        self.selfSensingCapacity = selfSensingCapacity
    }

    public var coverageLabel: String {
        "\(selfSensingCount) / \(selfSensingCapacity)"
    }

    /// Sensed operators as a 0...1 share of fleet capacity. Zero when capacity is 0.
    public var coverageRatio: Double {
        FleetTelemetry.unitRatio(
            numerator: Double(selfSensingCount),
            denominator: Double(selfSensingCapacity)
        )
    }

    /// Idle floor as a 0...1 share of daily burn. Zero when burn is 0.
    public var idleShareOfBurn: Double {
        FleetTelemetry.unitRatio(
            numerator: idleFloorSatsPerDay,
            denominator: burnSatsPerDay
        )
    }

    public var marginHealth: FleetMarginHealth {
        if netMarginSatsPerDay > 0 { return .positive }
        if netMarginSatsPerDay < 0 { return .negative }
        return .flat
    }
}

/// Sign of fleet net margin for the telemetry bar health glyph.
public enum FleetMarginHealth: String, Equatable, Sendable {
    case positive
    case flat
    case negative
}

/// Short reason tags shown on the Alerts tile and its origin list.
public enum FleetAlertReason: String, Equatable, Hashable, Sendable, CaseIterable {
    case down = "Down"
    case bleed = "Bleed"
    case shortfall = "Shortfall"
}

/// One alerting node: id, display/slug label, and every matching reason.
public struct FleetAlertOrigin: Equatable, Sendable, Identifiable {
    public var id: String { nodeId }
    public var nodeId: String
    public var label: String
    public var reasons: [FleetAlertReason]

    public init(nodeId: String, label: String, reasons: [FleetAlertReason]) {
        self.nodeId = nodeId
        self.label = label
        self.reasons = reasons
    }
}

public enum FleetTelemetry {
    /// Known DPYC operator fleet size used as the coverage denominator.
    public static let fleetCapacity = 21

    public static func aggregate(
        _ vitals: [NodeVitals],
        capacity: Int = fleetCapacity
    ) -> FleetTelemetrySnapshot {
        let sensed = vitals.filter(\.selfSensing)
        let burn = sensed.reduce(0.0) { $0 + $1.burnSatsPerDay }
        let idle = sensed.reduce(0.0) { $0 + $1.idleFloorSatsPerDay }
        let revenue = sensed.reduce(0.0) { $0 + $1.patronRevenueSatsPerDay }
        let alerts = alertOrigins(vitals).reduce(0) { $0 + $1.reasons.count }
        return FleetTelemetrySnapshot(
            burnSatsPerDay: burn,
            idleFloorSatsPerDay: idle,
            projected30DaySats: burn * 30,
            patronRevenueSatsPerDay: revenue,
            netMarginSatsPerDay: revenue - burn,
            alertCount: alerts,
            selfSensingCount: sensed.count,
            selfSensingCapacity: capacity
        )
    }

    /// Nodes that trip the same rules as `aggregate`'s `alertCount`:
    /// `aliveness == .down`, `pulse == .bleed`, `hasShortfall`.
    /// One origin per node; `reasons` lists every matching tag so the
    /// summed reason count equals `alertCount`.
    public static func alertOrigins(
        _ vitals: [NodeVitals],
        labelsByNodeId: [String: String] = [:]
    ) -> [FleetAlertOrigin] {
        var origins: [FleetAlertOrigin] = []
        for node in vitals {
            var reasons: [FleetAlertReason] = []
            if node.aliveness == .down { reasons.append(.down) }
            if node.pulse == .bleed { reasons.append(.bleed) }
            if node.hasShortfall { reasons.append(.shortfall) }
            guard !reasons.isEmpty else { continue }
            let mapped = labelsByNodeId[node.nodeId]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = node.slug?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label: String
            if let mapped, !mapped.isEmpty {
                label = mapped
            } else if let slug, !slug.isEmpty {
                label = slug
            } else {
                label = node.nodeId
            }
            origins.append(FleetAlertOrigin(nodeId: node.nodeId, label: label, reasons: reasons))
        }
        return origins.sorted {
            if $0.label != $1.label {
                return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
            }
            return $0.nodeId < $1.nodeId
        }
    }

    public static func formatSats(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        if abs(rounded) >= 10_000 {
            let k = Double(rounded) / 1000
            return String(format: "%.1fk", k)
        }
        return "\(rounded)"
    }

    /// Clamp `numerator / denominator` into 0...1. Non-positive denominators yield 0.
    public static func unitRatio(numerator: Double, denominator: Double) -> Double {
        guard denominator > 0, numerator.isFinite, denominator.isFinite else { return 0 }
        return min(1, max(0, numerator / denominator))
    }
}

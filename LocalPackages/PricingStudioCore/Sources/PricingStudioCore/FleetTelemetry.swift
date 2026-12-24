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
        let alerts = vitals.reduce(0) { count, node in
            var n = count
            if node.aliveness == .down { n += 1 }
            if node.pulse == .bleed { n += 1 }
            if node.hasShortfall { n += 1 }
            return n
        }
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

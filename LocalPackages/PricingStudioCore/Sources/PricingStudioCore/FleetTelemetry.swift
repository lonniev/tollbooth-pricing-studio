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
}

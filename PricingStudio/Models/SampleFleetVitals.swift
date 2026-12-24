import Foundation
import PricingStudioCore

/// Example fleet vitals for topology canvases and TestFlight builds.
/// Lives outside Preview Content so Release archives compile this path.
enum SampleFleetVitals {
    static let sampleSensedVitals = FleetObservabilityFixtures.sensedVitals()

    /// Map fixture telemetry onto the operators currently on the canvas.
    static func sampleVitalsByNpub(operators: [Operator]) -> [String: NodeVitals] {
        FleetObservabilityFixtures.sampleVitalsByNpub(nodeIds: operators.map(\.npub))
    }

    /// Layer 2 vendor-billed spend for preview and TestFlight canvases.
    static let sampleVendorSpend = FleetObservabilityFixtures.sampleVendorSpend()
}

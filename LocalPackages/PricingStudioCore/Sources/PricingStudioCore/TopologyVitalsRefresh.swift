import Foundation

/// One node the fleet survey should read `service_status` from.
public struct TopologyVitalsProbe: Sendable, Equatable {
    public enum Role: Sendable, Equatable {
        case `operator`
        case authority
    }

    public var nodeId: String
    public var endpointURL: URL?
    public var role: Role

    public init(nodeId: String, endpointURL: URL?, role: Role) {
        self.nodeId = nodeId
        self.endpointURL = endpointURL
        self.role = role
    }
}

/// Authority endpoint for the Layer 2 `network_vendor_spend` snapshot.
public struct TopologyVendorSpendTarget: Sendable, Equatable {
    public var authorityNpub: String
    public var authorityURL: URL

    public init(authorityNpub: String, authorityURL: URL) {
        self.authorityNpub = authorityNpub
        self.authorityURL = authorityURL
    }
}

/// Async seam for fleet vitals and vendor-spend reads. Production uses MCP;
/// tests inject a scripted fetcher so slow endpoints stay in flight.
public protocol TopologyVitalsFetching: Sendable {
    func fetchServiceStatus(endpointURL: URL, nodeId: String) async throws -> NodeVitals
    func fetchVendorSpend(
        authorityURL: URL,
        authorityNpub: String,
        forceRefresh: Bool
    ) async throws -> VendorSpendSnapshot
}

/// Layer 2 tool missing on an older Authority wheel.
public enum TopologyVendorSpendFetchError: Error, Sendable, Equatable {
    case unavailable
}

/// In-memory fleet survey. Each `service_status` or vendor-spend result is
/// published as soon as it lands so the topology canvas can light up
/// incrementally instead of waiting for the slowest endpoint.
@MainActor
public final class TopologyVitalsSurvey {
    public private(set) var vitalsByNpub: [String: NodeVitals] = [:]
    public private(set) var fleetSnapshot = FleetTelemetry.aggregate([])
    public private(set) var vendorSpend: VendorSpendSnapshot?
    public private(set) var vendorSpendUnavailable = false

    /// Bumped at the start of every refresh and by `invalidate()`, so a
    /// cancelled or superseded survey never writes stale results.
    private var generation = 0
    /// Independent of vitals generation so a menu-driven vendor-spend
    /// refresh is not dropped when a poll cycle starts.
    private var vendorSpendEpoch = 0

    public init() {}

    public func invalidate() {
        generation += 1
    }

    public func replaceVitals(_ fixtures: [String: NodeVitals]) {
        vitalsByNpub = fixtures
        fleetSnapshot = FleetTelemetry.aggregate(Array(fixtures.values))
    }

    public func mergeVitals(_ fixtures: [String: NodeVitals]) {
        vitalsByNpub.merge(fixtures) { _, fixture in fixture }
        fleetSnapshot = FleetTelemetry.aggregate(Array(vitalsByNpub.values))
    }

    public func applyVendorSpend(_ snapshot: VendorSpendSnapshot?) {
        vendorSpend = snapshot
        if snapshot != nil {
            vendorSpendUnavailable = false
        }
    }

    /// Concurrent `service_status` reads plus an independent vendor-spend
    /// read. Operators with no usable endpoint are marked unsensed before
    /// any network task starts. `onChange` runs on the main actor after
    /// every published update.
    public func refresh(
        probes: [TopologyVitalsProbe],
        vendorSpendTarget: TopologyVendorSpendTarget?,
        forceVendorRefresh: Bool,
        fetcher: any TopologyVitalsFetching,
        onChange: (@MainActor () -> Void)? = nil
    ) async {
        generation += 1
        let token = generation

        func isCurrent() -> Bool {
            token == generation && !Task.isCancelled
        }

        func publishVitals(_ vitals: NodeVitals) {
            guard isCurrent() else { return }
            vitalsByNpub[vitals.nodeId] = vitals
            fleetSnapshot = FleetTelemetry.aggregate(Array(vitalsByNpub.values))
            onChange?()
        }

        for probe in probes where probe.role == .operator && probe.endpointURL == nil {
            publishVitals(.unsensed(nodeId: probe.nodeId, reachable: false))
        }

        await withTaskGroup(of: SurveyEvent.self) { group in
            for probe in probes {
                guard let url = probe.endpointURL else { continue }
                let nodeId = probe.nodeId
                group.addTask {
                    do {
                        let vitals = try await fetcher.fetchServiceStatus(
                            endpointURL: url,
                            nodeId: nodeId
                        )
                        return .vitals(vitals)
                    } catch is CancellationError {
                        return .cancelled
                    } catch {
                        return .vitals(.unreachable(nodeId: nodeId))
                    }
                }
            }

            if let target = vendorSpendTarget {
                group.addTask {
                    do {
                        let snapshot = try await fetcher.fetchVendorSpend(
                            authorityURL: target.authorityURL,
                            authorityNpub: target.authorityNpub,
                            forceRefresh: forceVendorRefresh
                        )
                        return .vendorSpend(snapshot)
                    } catch is TopologyVendorSpendFetchError {
                        return .vendorSpendUnavailable
                    } catch {
                        return .vendorSpendFailed
                    }
                }
            }

            for await event in group {
                guard isCurrent() else {
                    group.cancelAll()
                    break
                }
                switch event {
                case .cancelled:
                    break
                case .vitals(let vitals):
                    publishVitals(vitals)
                case .vendorSpend(let snapshot):
                    vendorSpendEpoch += 1
                    vendorSpend = snapshot
                    vendorSpendUnavailable = false
                    onChange?()
                case .vendorSpendUnavailable:
                    vendorSpendEpoch += 1
                    vendorSpendUnavailable = true
                    onChange?()
                case .vendorSpendFailed:
                    break
                }
            }
        }
    }

    /// Owner-gated Layer 2 read that does not wait on `service_status`.
    public func refreshVendorSpend(
        target: TopologyVendorSpendTarget,
        forceRefresh: Bool,
        fetcher: any TopologyVitalsFetching,
        onChange: (@MainActor () -> Void)? = nil
    ) async {
        vendorSpendEpoch += 1
        let token = vendorSpendEpoch
        do {
            let snapshot = try await fetcher.fetchVendorSpend(
                authorityURL: target.authorityURL,
                authorityNpub: target.authorityNpub,
                forceRefresh: forceRefresh
            )
            guard token == vendorSpendEpoch, !Task.isCancelled else { return }
            vendorSpend = snapshot
            vendorSpendUnavailable = false
            onChange?()
        } catch is TopologyVendorSpendFetchError {
            guard token == vendorSpendEpoch, !Task.isCancelled else { return }
            vendorSpendUnavailable = true
            onChange?()
        } catch {
            // Keep the last good snapshot. A transient Authority miss is not
            // a fleet-wide alarm.
        }
    }
}

private enum SurveyEvent: Sendable {
    case cancelled
    case vitals(NodeVitals)
    case vendorSpend(VendorSpendSnapshot)
    case vendorSpendUnavailable
    case vendorSpendFailed
}

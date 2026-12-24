import PricingStudioCore
import SwiftUI

/// Operator observability cards used by the topology inspector (iPad)
/// and the compact sheet (iPhone).
struct OperatorObservabilityPanel: View {
    let title: String
    let npub: String
    let endpointURL: String?
    let vitals: NodeVitals?
    var stats: OperatorStats? = nil
    var onOpen: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let columns = columnCount(for: geo.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns),
                        spacing: 10
                    ) {
                        alivenessCard
                        demandCard
                        vendorCard
                        moneyCard
                        controlsCard
                    }
                    if let stats {
                        statsSummary(stats)
                    }
                }
                .padding(12)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private func columnCount(for width: CGFloat) -> Int {
        if width >= 900 { return 4 }
        if width >= 640 { return 3 }
        if width >= 420 { return 2 }
        return 1
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Text(npub)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let onClose {
                Button("Done", action: onClose)
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private var alivenessCard: some View {
        observabilityCard(title: "Aliveness") {
            metricRow("State", alivenessLabel)
            metricRow("Wheel", vitals?.wheelVersion ?? "—")
            metricRow("Sense", (vitals?.selfSensing == true) ? "Live" : "None")
            if let uptime = vitals?.processUptimeSeconds {
                metricRow("Up", formatUptime(uptime))
            }
        }
    }

    private var demandCard: some View {
        observabilityCard(title: "Self-sensed demand") {
            if vitals?.selfSensing == true {
                metricRow("Calls", "\(vitals?.toolCalls ?? 0)")
                metricRow("Sats", "\(vitals?.toolSats ?? 0)")
                metricRow("Demand", String(format: "%.0f%%", (vitals?.demand ?? 0) * 100))
            } else {
                Text("No telemetry")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var vendorCard: some View {
        observabilityCard(title: "Vendor-billed cost") {
            if let vendors = vitals?.vendors, !vendors.isEmpty {
                ForEach(vendors.prefix(4)) { vendor in
                    if vendor.costSats > 0 {
                        metricRow(vendor.name, FleetTelemetry.formatSats(vendor.costSats))
                    } else {
                        metricRow(vendor.name, "\(vendor.calls)×")
                    }
                }
                metricRow("LLM tok", compactCount(vitals?.llmTokens ?? 0))
                metricRow("Neon q", compactCount(vitals?.neonQueries ?? 0))
            } else {
                Text(vitals?.selfSensing == true ? "No vendors" : "Unsensed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var moneyCard: some View {
        observabilityCard(title: "Money & margin") {
            metricRow("Burn/d", FleetTelemetry.formatSats(vitals?.burnSatsPerDay ?? 0))
            metricRow("Idle", FleetTelemetry.formatSats(vitals?.idleFloorSatsPerDay ?? 0))
            metricRow("Patron", FleetTelemetry.formatSats(vitals?.patronRevenueSatsPerDay ?? 0))
            metricRow("Margin", FleetTelemetry.formatSats(vitals?.netMarginSatsPerDay ?? 0))
        }
    }

    private var controlsCard: some View {
        observabilityCard(title: "Operator controls") {
            if let endpointURL, !endpointURL.isEmpty {
                Text(endpointURL)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if let onOpen {
                Button("Open", action: onOpen)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    private func statsSummary(_ stats: OperatorStats) -> some View {
        observabilityCard(title: "Registry") {
            metricRow("Role", stats.registryRole.capitalized)
            metricRow("Status", stats.registryStatus.capitalized)
            metricRow("Tools", "\(stats.totalToolCount)")
            metricRow("Paid", "\(stats.paidToolCount)")
        }
    }

    private func observabilityCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(value)
                .font(.caption.monospacedDigit().weight(.medium))
                .lineLimit(1)
        }
    }

    private var alivenessLabel: String {
        switch vitals?.aliveness ?? .unknown {
        case .live: return "Live"
        case .stale: return "Stale"
        case .down: return "Down"
        case .unknown: return "Unsensed"
        }
    }

    private func formatUptime(_ seconds: Double) -> String {
        let hours = Int(seconds) / 3600
        if hours >= 48 { return "\(hours / 24)d" }
        if hours >= 1 { return "\(hours)h" }
        return "\(Int(seconds) / 60)m"
    }

    private func compactCount(_ value: Int) -> String {
        if value >= 10_000 { return String(format: "%.1fk", Double(value) / 1000) }
        return "\(value)"
    }
}

struct FleetTelemetryBar: View {
    let snapshot: FleetTelemetrySnapshot

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                chip("Burn/d", FleetTelemetry.formatSats(snapshot.burnSatsPerDay))
                chip("Idle", FleetTelemetry.formatSats(snapshot.idleFloorSatsPerDay))
                chip("30d", FleetTelemetry.formatSats(snapshot.projected30DaySats))
                chip("Patron", FleetTelemetry.formatSats(snapshot.patronRevenueSatsPerDay))
                chip("Margin", FleetTelemetry.formatSats(snapshot.netMarginSatsPerDay), tint: snapshot.netMarginSatsPerDay >= 0 ? .green : .red)
                chip("Alerts", "\(snapshot.alertCount)", tint: snapshot.alertCount > 0 ? .orange : .secondary)
                chip("Sense", snapshot.coverageLabel)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private func chip(_ label: String, _ value: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(value)")
    }
}

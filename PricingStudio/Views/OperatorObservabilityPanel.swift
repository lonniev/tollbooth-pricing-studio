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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var barWidth: CGFloat = 0

    private var layoutWidth: CGFloat {
        if barWidth > 0 { return barWidth }
        return sizeClass == .compact ? 390 : 1024
    }

    var body: some View {
        Group {
            if layoutWidth >= 720 {
                spreadRow
            } else if layoutWidth >= 480 {
                splitGrid
            } else {
                compactStrip
            }
        }
        .padding(.vertical, 8)
        .background(.bar)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: FleetTelemetryBarWidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(FleetTelemetryBarWidthKey.self) { barWidth = $0 }
    }

    private var metrics: [FleetTelemetryMetric] {
        [
            FleetTelemetryMetric(
                id: "burn",
                label: "Burn/d",
                value: FleetTelemetry.formatSats(snapshot.burnSatsPerDay),
                tint: .primary,
                glyphTint: .secondary,
                glyph: .symbol("flame")
            ),
            FleetTelemetryMetric(
                id: "idle",
                label: "Idle",
                value: FleetTelemetry.formatSats(snapshot.idleFloorSatsPerDay),
                tint: .primary,
                glyphTint: .secondary,
                glyph: .symbol("moon.zzz"),
                microBar: snapshot.idleFloorSatsPerDay > 0 ? snapshot.idleShareOfBurn : nil,
                microBarTint: .secondary
            ),
            FleetTelemetryMetric(
                id: "projection",
                label: "30d",
                value: FleetTelemetry.formatSats(snapshot.projected30DaySats),
                tint: .primary,
                glyphTint: .secondary,
                glyph: .symbol("calendar")
            ),
            FleetTelemetryMetric(
                id: "patron",
                label: "Patron",
                value: FleetTelemetry.formatSats(snapshot.patronRevenueSatsPerDay),
                tint: .primary,
                glyphTint: .secondary,
                glyph: .symbol("person.2")
            ),
            FleetTelemetryMetric(
                id: "margin",
                label: "Margin",
                value: FleetTelemetry.formatSats(snapshot.netMarginSatsPerDay),
                tint: marginTint,
                glyphTint: marginTint,
                glyph: .symbol(marginSymbol),
                microBar: marginBarFill,
                microBarTint: marginTint
            ),
            FleetTelemetryMetric(
                id: "alerts",
                label: "Alerts",
                value: "\(snapshot.alertCount)",
                tint: snapshot.alertCount > 0 ? .orange : .secondary,
                glyphTint: snapshot.alertCount > 0 ? .orange : .secondary,
                glyph: snapshot.alertCount > 0
                    ? .symbol("exclamationmark.triangle.fill")
                    : .symbol("checkmark.circle")
            ),
            FleetTelemetryMetric(
                id: "sense",
                label: "Sense",
                value: snapshot.coverageLabel,
                tint: snapshot.selfSensingCount > 0 ? .primary : .secondary,
                glyphTint: snapshot.selfSensingCount > 0 ? .green : .secondary,
                glyph: .ring(snapshot.coverageRatio, active: snapshot.selfSensingCount > 0)
            ),
        ]
    }

    private var marginTint: Color {
        switch snapshot.marginHealth {
        case .positive: return .green
        case .negative: return .red
        case .flat: return .secondary
        }
    }

    private var marginSymbol: String {
        switch snapshot.marginHealth {
        case .positive: return "arrow.up.right"
        case .negative: return "arrow.down.right"
        case .flat: return "minus"
        }
    }

    /// Fill the margin micro-bar from |margin| / max(|margin|, burn, revenue).
    private var marginBarFill: Double {
        let scale = max(
            abs(snapshot.netMarginSatsPerDay),
            snapshot.burnSatsPerDay,
            snapshot.patronRevenueSatsPerDay
        )
        return FleetTelemetry.unitRatio(
            numerator: abs(snapshot.netMarginSatsPerDay),
            denominator: scale
        )
    }

    private var spreadRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                tile(metric, expands: true, chrome: .plain)
                if index < metrics.count - 1 {
                    hairline
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private var splitGrid: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Array(metrics.prefix(4))) { metric in
                    tile(metric, expands: true, chrome: .pill)
                }
            }
            HStack(spacing: 6) {
                ForEach(Array(metrics.suffix(3))) { metric in
                    tile(metric, expands: true, chrome: .pill)
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private var compactStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(metrics) { metric in
                    tile(metric, expands: false, chrome: .pill)
                        .frame(width: 108)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1)
            .padding(.vertical, 8)
    }

    private func tile(_ metric: FleetTelemetryMetric, expands: Bool, chrome: FleetTelemetryTileChrome) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                glyphView(metric.glyph, tint: metric.glyphTint)
                Text(metric.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(metric.value)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(metric.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let fill = metric.microBar {
                microBar(fill: fill, tint: metric.microBarTint)
            } else {
                Color.clear.frame(height: 3)
            }
        }
        .padding(.horizontal, chrome == .plain ? 12 : 10)
        .padding(.vertical, 6)
        .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
        .background {
            if chrome == .pill {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(.secondarySystemBackground))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(metric.label) \(metric.value)")
    }

    @ViewBuilder
    private func glyphView(_ glyph: FleetTelemetryGlyph, tint: Color) -> some View {
        switch glyph {
        case .symbol(let name):
            Image(systemName: name)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
        case .ring(let ratio, let active):
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.28), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: active ? max(ratio, 0.04) : 0)
                    .stroke(
                        active ? Color.green : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
        }
    }

    private func microBar(fill: Double, tint: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(tint.opacity(0.85))
                    .frame(width: fill <= 0 ? 0 : max(2, geo.size.width * min(1, fill)))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

private enum FleetTelemetryTileChrome {
    case plain
    case pill
}

private struct FleetTelemetryMetric: Identifiable {
    let id: String
    let label: String
    let value: String
    let tint: Color
    let glyphTint: Color
    let glyph: FleetTelemetryGlyph
    var microBar: Double? = nil
    var microBarTint: Color = .secondary
}

private enum FleetTelemetryGlyph {
    case symbol(String)
    case ring(Double, active: Bool)
}

private struct FleetTelemetryBarWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

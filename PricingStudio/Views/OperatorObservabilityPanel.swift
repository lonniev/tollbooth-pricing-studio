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
    var vendorSpend: VendorSpendSnapshot? = nil
    var vendorRow: VendorSpendRow? = nil
    var operatorSlug: String? = nil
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
                        if vendorRow != nil {
                            vendorSpendCard
                            vendorAttributionCard
                        } else {
                            alivenessCard
                            demandCard
                            vendorCard
                            vendorBilledCard
                            moneyCard
                            controlsCard
                        }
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
        observabilityCard(title: "Self-sensed vendors") {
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

    private var vendorBilledCard: some View {
        observabilityCard(title: "Vendor-billed") {
            if vendorSpend == nil {
                Text("No snapshot")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let rows = vendorSpend?.attributionRows(slug: operatorSlug ?? vitals?.slug, displayName: title) ?? []
                metricRow("Daily", VendorSpend.formatUSD(rows.reduce(0) { $0 + $1.dailyUsd }))
                if rows.isEmpty {
                    Text("No attribution")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(rows.prefix(4)) { row in
                        metricRow(row.vendorName, VendorSpend.formatUSD(row.dailyUsd))
                    }
                }
            }
        }
    }

    private var vendorSpendCard: some View {
        observabilityCard(title: vendorRow?.name ?? "Vendor") {
            if let row = vendorRow {
                metricRow("Status", vendorStatusLabel(row))
                if row.isOK {
                    metricRow("Daily", usdOrDash(row.dailyCostUsd) + (row.estimated ? " ~est" : ""))
                    metricRow("Idle", usdOrDash(row.idleFloorUsd))
                    metricRow("Demand", usdOrDash(row.demandCostUsd))
                    metricRow("30d", usdOrDash(row.projected30dUsd))
                } else if row.isError {
                    Text(NeonErrorCopy.display(row.error ?? "Error"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let hint = row.details.hint, !hint.isEmpty {
                    Text(NeonErrorCopy.display(hint))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Not configured")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var vendorAttributionCard: some View {
        observabilityCard(title: "By operator") {
            if let row = vendorRow, !row.byOperator.isEmpty {
                ForEach(row.byOperator.keys.sorted(), id: \.self) { slug in
                    metricRow(slug, VendorSpend.formatUSD(row.byOperator[slug] ?? 0))
                }
            } else {
                Text(vendorRow?.isOK == true ? "No split" : "—")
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
            if vendorSpend != nil {
                let billed = vendorSpend?.attributedDailyUsd(
                    slug: operatorSlug ?? vitals?.slug,
                    displayName: title
                ) ?? 0
                metricRow("Billed", VendorSpend.formatUSD(billed))
            }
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

    private func usdOrDash(_ value: Double?) -> String {
        guard let value else { return "—" }
        return VendorSpend.formatUSD(value)
    }

    private func vendorStatusLabel(_ row: VendorSpendRow) -> String {
        if row.isError { return "Error" }
        if row.isNotConfigured { return "Setup" }
        if row.isOK { return row.estimated ? "OK ~est" : "OK" }
        return row.status
    }
}

struct FleetTelemetryBar: View {
    let snapshot: FleetTelemetrySnapshot
    var vendorSpend: VendorSpendSnapshot? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var barWidth: CGFloat = 0

    private var display: FleetSpendDisplay {
        VendorSpend.barDisplay(layer1: snapshot, layer2: vendorSpend)
    }

    /// iPad / desktop spread the seven metrics on one row. Narrower widths wrap.
    private static let spreadBreakpoint: CGFloat = 720

    private var layoutWidth: CGFloat {
        if barWidth > 0 { return barWidth }
        return sizeClass == .compact ? 390 : 1024
    }

    private var usesSpreadRow: Bool { layoutWidth >= Self.spreadBreakpoint }

    var body: some View {
        Group {
            if usesSpreadRow {
                spreadRow
            } else {
                wrappedGrid
            }
        }
        .padding(.horizontal, usesSpreadRow ? 6 : 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
        // Measure width in the background so this bar keeps its intrinsic
        // height inside the topology VStack. iOS 17 cannot use onGeometryChange.
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: FleetTelemetryBarWidthKey.self,
                    value: geo.size.width
                )
            }
        }
        .onPreferenceChange(FleetTelemetryBarWidthKey.self) { barWidth = $0 }
    }

    private var metrics: [FleetTelemetryMetric] {
        [
            FleetTelemetryMetric(
                id: "burn",
                label: "Burn/d",
                value: display.burnText,
                tint: .primary,
                labelSymbol: "flame"
            ),
            FleetTelemetryMetric(
                id: "idle",
                label: "Idle",
                value: display.idleText,
                tint: .primary,
                labelSymbol: "moon.zzz",
                idleShare: display.idleShare
            ),
            FleetTelemetryMetric(
                id: "projection",
                label: "30d",
                value: display.projectionText,
                tint: .primary,
                labelSymbol: "calendar"
            ),
            FleetTelemetryMetric(
                id: "patron",
                label: "Patron",
                value: display.patronText,
                tint: .primary,
                labelSymbol: "person.2"
            ),
            FleetTelemetryMetric(
                id: "margin",
                label: "Margin",
                value: display.marginText,
                tint: marginTint,
                valueAccessory: .symbol(marginSymbol, marginTint)
            ),
            FleetTelemetryMetric(
                id: "alerts",
                label: "Alerts",
                value: "\(snapshot.alertCount)",
                tint: snapshot.alertCount > 0 ? .orange : .primary,
                valueAccessory: snapshot.alertCount > 0
                    ? .symbol("exclamationmark.triangle.fill", .orange)
                    : .symbol("checkmark.circle.fill", Color.green.opacity(0.75))
            ),
            FleetTelemetryMetric(
                id: "sense",
                label: "Sense",
                value: snapshot.coverageLabel,
                tint: snapshot.selfSensingCount > 0 ? .primary : .secondary,
                valueAccessory: .ring(
                    snapshot.coverageRatio,
                    active: snapshot.selfSensingCount > 0
                )
            ),
        ]
    }

    private var marginTint: Color {
        switch display.marginHealth {
        case .positive: return .green
        case .negative: return .red
        case .flat: return .secondary
        }
    }

    private var marginSymbol: String {
        switch display.marginHealth {
        case .positive: return "arrow.up.right"
        case .negative: return "arrow.down.right"
        case .flat: return "minus"
        }
    }

    private var spreadRow: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                tile(metric)
                if index < metrics.count - 1 {
                    hairline
                }
            }
        }
    }

    private var wrappedGrid: some View {
        VStack(spacing: 8) {
            metricRow(Array(metrics.prefix(4)))
            metricRow(Array(metrics.suffix(3)))
        }
    }

    private func metricRow(_ row: [FleetTelemetryMetric]) -> some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.element.id) { index, metric in
                tile(metric)
                if index < row.count - 1 {
                    hairline
                }
            }
        }
    }

    /// Hairlines stay inside the compact cell; an unbounded Rectangle would
    /// stretch the topology VStack and steal the graph canvas.
    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1, height: 32)
            .accessibilityHidden(true)
    }

    private func tile(_ metric: FleetTelemetryMetric) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                if let symbol = metric.labelSymbol {
                    Image(systemName: symbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(metric.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .center, spacing: 5) {
                valueAccessory(metric.valueAccessory)
                Text(metric.value)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(metric.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if let share = metric.idleShare {
                idleShareBar(share)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(metric.label) \(metric.value)")
    }

    @ViewBuilder
    private func valueAccessory(_ accessory: FleetTelemetryValueAccessory?) -> some View {
        switch accessory {
        case .none:
            EmptyView()
        case .symbol(let name, let tint):
            Image(systemName: name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
        case .ring(let ratio, let active):
            senseRing(ratio: ratio, active: active)
        }
    }

    private func senseRing(ratio: Double, active: Bool) -> some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.28), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: active ? min(1, max(0, ratio)) : 0)
                .stroke(
                    active ? Color.green : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    private func idleShareBar(_ fill: Double) -> some View {
        let clamped = min(1, max(0, fill))
        return Capsule()
            .fill(Color.secondary.opacity(0.18))
            .frame(width: 36, height: 3)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.7))
                    .frame(width: clamped <= 0 ? 0 : max(2, 36 * clamped), height: 3)
            }
            .accessibilityHidden(true)
    }
}

private struct FleetTelemetryMetric: Identifiable {
    let id: String
    let label: String
    let value: String
    let tint: Color
    var labelSymbol: String? = nil
    var valueAccessory: FleetTelemetryValueAccessory? = nil
    var idleShare: Double? = nil
}

private enum FleetTelemetryValueAccessory {
    case symbol(String, Color)
    case ring(Double, active: Bool)
}

private struct FleetTelemetryBarWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

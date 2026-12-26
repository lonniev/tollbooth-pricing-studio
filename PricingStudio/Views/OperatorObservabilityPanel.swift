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
    var horizonVendorStatus: HorizonVendorInspectorStatus? = nil
    var horizonMatches: [HorizonOperatorMatch] = []
    var operatorDisplayNames: [String: String] = [:]
    var billedHorizonUsdByOperatorId: [String: Double] = [:]
    var horizonInspectorEpoch: Int = 0
    var operatorSlug: String? = nil
    var isAuthorityNode: Bool = false
    var childOperatorSpend: [OperatorAttributedSpend] = []
    var providingAuthorityName: String? = nil
    var onOpen: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    @State private var expandedOperatorSpendIds: Set<String> = []
    @State private var horizonSnapshot: HorizonTargetSnapshot?
    @State private var horizonStatus: String?
    @State private var horizonLoading = false
    @State private var horizonAccount: HorizonAccountSnapshot?
    @State private var horizonFleet: HorizonFleetRollup?
    @State private var horizonVendorLoading = false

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
                            if horizonVendorStatus != nil {
                                horizonVendorAccountCard
                                horizonVendorUsageCard
                                horizonVendorToolsCard
                            }
                            vendorAttributionCard
                            if horizonVendorStatus != nil {
                                horizonVendorCatalogCard
                            }
                        } else {
                            alivenessCard
                            demandCard
                            vendorCard
                            if isAuthorityNode {
                                if !childOperatorSpend.isEmpty {
                                    spendByOperatorCard
                                }
                            } else {
                                vendorBilledCard
                            }
                            moneyCard
                            controlsCard
                        }
                    }
                    if vendorRow == nil {
                        horizonSection
                    }
                    if let stats {
                        statsSummary(stats)
                    }
                }
                .padding(12)
            }
        }
        .background(Color(.systemGroupedBackground))
        .task(id: horizonTaskID) {
            await loadHorizonSnapshot()
            await loadHorizonVendorInspector()
        }
    }

    private var horizonTaskID: String {
        let matchIds = horizonMatches.map(\.operatorId).joined(separator: ",")
        return "\(endpointURL ?? "")|\(HorizonMetricsService.isConfigured)|\(horizonInspectorEpoch)|\(matchIds)"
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
        let consumption = VendorSpend.operatorAuthorityConsumption(
            authorityName: providingAuthorityName,
            slug: operatorSlug ?? vitals?.slug,
            displayName: title,
            snapshot: vendorSpend,
            vitals: vitals
        )
        let cardTitle = providingAuthorityName == nil ? "Vendor-billed" : "Authority-provided"
        return observabilityCard(title: cardTitle) {
            if let authority = providingAuthorityName, !authority.isEmpty {
                metricRow("Via", authority)
            }
            if vendorSpend == nil {
                Text("No snapshot")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                metricRow("Daily", VendorSpend.formatUSD(consumption.dailyUsd))
                if consumption.vendors.isEmpty {
                    Text("No attribution")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(consumption.vendors.prefix(4)) { row in
                        metricRow(row.vendorName, VendorSpend.formatUSD(row.dailyUsd))
                    }
                }
            }
            if vitals?.selfSensing == true {
                metricRow("Calls", compactCount(consumption.selfSensedCalls))
                metricRow("Neon q", compactCount(consumption.neonQueries))
                metricRow("LLM tok", compactCount(consumption.llmTokens))
            }
            if providingAuthorityName != nil {
                Text("In Authority total")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var spendByOperatorCard: some View {
        observabilityCard(title: "Spend by operator") {
            Text("Included in Authority total")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ForEach(childOperatorSpend) { row in
                Button {
                    if expandedOperatorSpendIds.contains(row.id) {
                        expandedOperatorSpendIds.remove(row.id)
                    } else {
                        expandedOperatorSpendIds.insert(row.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expandedOperatorSpendIds.contains(row.id) ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(row.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(VendorSpend.formatUSD(row.dailyUsd))
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.displayName) \(VendorSpend.formatUSD(row.dailyUsd))")

                if expandedOperatorSpendIds.contains(row.id) {
                    if row.vendors.isEmpty {
                        Text("No split")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 16)
                    } else {
                        ForEach(row.vendors) { vendor in
                            HStack {
                                Text(vendor.vendorName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text(VendorSpend.formatUSD(vendor.dailyUsd))
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                    .lineLimit(1)
                            }
                            .padding(.leading, 16)
                        }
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
                    if row.dailyCostUsd == nil, let hint = row.details.hint, !hint.isEmpty {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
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

    @ViewBuilder
    private var horizonVendorCatalogCard: some View {
        if let status = horizonVendorStatus {
            observabilityCard(title: "FastMCP Gateway") {
                if status.connected {
                    metricRow("Status", "Connected")
                    metricRow("Organization", status.organizationLabel.isEmpty ? "—" : status.organizationLabel)
                    metricRow("Matched operators", "\(status.matchedOperatorCount)")
                    metricRow("Targets", "\(status.targetCount)")
                } else if let message = status.statusMessage, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Add a Horizon API key in Settings to light up hosting edges.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var vendorAttributionCard: some View {
        observabilityCard(title: "By operator") {
            if horizonVendorStatus != nil, let fleet = horizonFleet, !fleet.operators.isEmpty {
                ForEach(fleet.operators) { row in
                    horizonOperatorSplitRow(row)
                }
                if let reported = fleet.reportedSummary {
                    Text(reported)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if horizonVendorStatus != nil, horizonVendorLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading split…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let row = vendorRow, !row.byOperator.isEmpty {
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

    private func horizonOperatorSplitRow(_ row: HorizonOperatorRollupRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let billed = row.billedUsd {
                    Text(VendorSpend.formatUSD(billed))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .lineLimit(1)
                }
                Text(row.loadFailed || row.usageMissing ? "—" : "\(HorizonMetricsPresentation.compactCount(row.calls))×")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                if row.loadFailed {
                    Text("Unavailable")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    if row.errorRate > 0 {
                        Text(HorizonMetricsPresentation.errorRatePercent(row.errorRate))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    if let p95 = row.p95Ms {
                        Text(HorizonMetricsPresentation.p95Latency(p95))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(HorizonMetricsPresentation.deploymentStatusLabel(row.deploymentStatus))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(horizonToneColor(HorizonMetricsPresentation.deploymentStatusTone(row.deploymentStatus)))
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(horizonOperatorSplitAccessibility(row))
    }

    private func horizonOperatorSplitAccessibility(_ row: HorizonOperatorRollupRow) -> String {
        var parts = [row.displayName]
        if let billed = row.billedUsd {
            parts.append(VendorSpend.formatUSD(billed))
        }
        if row.loadFailed {
            parts.append("Unavailable")
        } else {
            parts.append("\(row.calls) calls")
            if row.errorRate > 0 {
                parts.append(HorizonMetricsPresentation.errorRatePercent(row.errorRate))
            }
            if let p95 = row.p95Ms {
                parts.append(HorizonMetricsPresentation.p95Latency(p95))
            }
            parts.append(HorizonMetricsPresentation.deploymentStatusLabel(row.deploymentStatus))
        }
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    private var horizonVendorAccountCard: some View {
        observabilityCard(title: "Account") {
            if horizonVendorLoading && horizonAccount == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading billing…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let account = horizonAccount {
                let presentation = HorizonAccountPresenter.present(account)
                metricRow("Plan", presentation.planLabel)
                metricRow("Status", presentation.statusLabel)
                metricRow("Period", presentation.periodLabel, wrapValue: true)
                metricRow("Renews", presentation.renewalLabel)
                metricRow("Invoice", presentation.invoiceTotalLabel)
                if presentation.invoiceStatusLabel != "—" {
                    metricRow("Bill", presentation.invoiceStatusLabel)
                }
                if let message = presentation.subscriptionMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let message = presentation.invoiceMessage, message != presentation.subscriptionMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if horizonVendorStatus?.connected != true {
                Text(horizonVendorStatus?.statusMessage ?? "Connect Horizon to read billing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No organization to bill.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var horizonVendorUsageCard: some View {
        observabilityCard(title: "Fleet usage") {
            if horizonVendorLoading && horizonFleet == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading fleet usage…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let fleet = horizonFleet {
                metricRow("Calls", HorizonMetricsPresentation.compactCount(fleet.totalCalls))
                metricRow("Errors", HorizonMetricsPresentation.compactCount(fleet.totalErrors))
                metricRow("Error rate", HorizonMetricsPresentation.errorRatePercent(fleet.errorRate))
                metricRow("p95 max", fleet.worstP95Ms.map(HorizonMetricsPresentation.p95Latency) ?? "—")
                metricRow("Live", fleet.liveSummary)
                if fleet.unhealthyTargetCount > 0 {
                    metricRow("Failed", "\(fleet.unhealthyTargetCount)")
                }
                metricRow("Window", fleet.windowLabel)
                if let reported = fleet.reportedSummary {
                    Text(reported)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let fetchedAt = fleet.fetchedAt {
                    Text(HorizonMetricsPresentation.timestampLabel(fetchedAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if horizonMatches.isEmpty {
                Text("No matched operators.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No fleet usage yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var horizonVendorToolsCard: some View {
        observabilityCard(title: "Top tools") {
            if let fleet = horizonFleet {
                if fleet.topTools.isEmpty {
                    Text("No tool calls")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(fleet.topTools) { tool in
                        metricRow(tool.name, "\(HorizonMetricsPresentation.compactCount(tool.calls))×")
                    }
                }
            } else if horizonVendorLoading {
                Text("Loading tools…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("—")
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

    @ViewBuilder
    private var horizonSection: some View {
        if !HorizonMetricsService.isConfigured {
            observabilityCard(title: "Horizon") {
                Text("Add a Horizon API key in Settings to read live gateway usage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if horizonLoading && horizonSnapshot == nil {
            observabilityCard(title: "Horizon") {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading Horizon metrics…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else if let snapshot = horizonSnapshot {
            VStack(alignment: .leading, spacing: 12) {
                horizonMetricsCards(snapshot)
            }
        } else {
            observabilityCard(title: "Horizon") {
                Text(horizonStatus ?? "No matching Horizon target for this endpoint.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func horizonMetricsCards(_ snapshot: HorizonTargetSnapshot) -> some View {
        observabilityCard(title: "Horizon usage") {
            if let usage = snapshot.usage {
                metricRow("Calls", HorizonMetricsPresentation.compactCount(usage.calls))
                metricRow("Actors", HorizonMetricsPresentation.compactCount(usage.uniqueActors))
                metricRow("Errors", HorizonMetricsPresentation.errorRatePercent(usage.errorRate))
                metricRow("p95", HorizonMetricsPresentation.p95Latency(usage.p95Ms))
            } else {
                Text(snapshot.usageError ?? "No usage")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            metricRow("Window", "24h")
            Text(HorizonMetricsPresentation.timestampLabel(snapshot.fetchedAt))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        observabilityCard(title: "Horizon deploy") {
            let status = snapshot.latestDeployment?.status
            HStack {
                Text("Status")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(HorizonMetricsPresentation.deploymentStatusLabel(status))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(horizonToneColor(HorizonMetricsPresentation.deploymentStatusTone(status)))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        horizonToneColor(HorizonMetricsPresentation.deploymentStatusTone(status)).opacity(0.14),
                        in: Capsule()
                    )
            }
            if let finished = snapshot.latestDeployment?.finishedAt ?? snapshot.latestDeployment?.createdAt {
                metricRow("When", HorizonMetricsPresentation.timestampLabel(finished))
            }
            if let error = snapshot.latestDeployment?.error, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let deploymentError = snapshot.deploymentError {
                Text(deploymentError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            metricRow("Target", snapshot.target.environment ?? snapshot.target.slug)
        }
        observabilityCard(title: "Horizon tools") {
            if snapshot.topTools.isEmpty {
                Text(snapshot.toolsError ?? "No tool calls")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.topTools.prefix(4)) { tool in
                    metricRow(tool.name, "\(HorizonMetricsPresentation.compactCount(tool.calls))×")
                }
            }
        }
        observabilityCard(title: "Horizon volume") {
            if let volume = snapshot.logVolume, !volume.buckets.isEmpty {
                horizonSparkline(volume.buckets)
                let requests = volume.buckets.reduce(0) { $0 + $1.requestCount }
                let errors = volume.buckets.reduce(0) { $0 + $1.errorCount }
                metricRow("Requests", HorizonMetricsPresentation.compactCount(requests))
                metricRow("Errors", HorizonMetricsPresentation.compactCount(errors))
            } else {
                Text(snapshot.logVolumeError ?? "No volume")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func horizonSparkline(_ buckets: [HorizonLogVolumeBucket]) -> some View {
        let peak = max(buckets.map(\.requestCount).max() ?? 0, 1)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(buckets) { bucket in
                let height = max(2, CGFloat(bucket.requestCount) / CGFloat(peak) * 28)
                VStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(height: height)
                    if bucket.errorCount > 0 {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.orange)
                            .frame(height: 3)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 32)
        .accessibilityLabel("Horizon request volume")
    }

    private func horizonToneColor(_ tone: HorizonStatusTone) -> Color {
        switch tone {
        case .positive: return .green
        case .warning: return .orange
        case .negative: return .red
        case .neutral: return .secondary
        }
    }

    private func loadHorizonVendorInspector() async {
        horizonAccount = nil
        horizonFleet = nil
        guard horizonVendorStatus != nil else { return }
        guard HorizonMetricsService.isConfigured else { return }
        guard horizonVendorStatus?.connected == true else { return }
        horizonVendorLoading = true
        defer { horizonVendorLoading = false }

        if let organizationId = horizonVendorStatus?.organizationId, !organizationId.isEmpty {
            let account = await HorizonMetricsService.accountBilling(
                organizationId: organizationId,
                force: false
            )
            guard !Task.isCancelled else { return }
            horizonAccount = account
        }

        guard !horizonMatches.isEmpty else {
            horizonFleet = HorizonFleetAggregator.rollup(results: [])
            return
        }
        let results = await HorizonMetricsService.fleetSnapshots(
            matches: horizonMatches,
            displayNames: operatorDisplayNames,
            billedUsdByOperatorId: billedHorizonUsdByOperatorId,
            force: false
        )
        guard !Task.isCancelled else { return }
        horizonFleet = HorizonFleetAggregator.rollup(results: results)
    }

    private func loadHorizonSnapshot() async {
        horizonSnapshot = nil
        horizonStatus = nil
        guard vendorRow == nil else { return }
        guard HorizonMetricsService.isConfigured else { return }
        guard let endpointURL, !endpointURL.isEmpty else {
            horizonStatus = "This node has no MCP endpoint to match."
            return
        }
        horizonLoading = true
        defer { horizonLoading = false }
        do {
            if let snapshot = try await HorizonMetricsService.snapshot(forEndpoint: endpointURL) {
                horizonSnapshot = snapshot
            } else {
                horizonStatus = "No matching Horizon target for this endpoint."
            }
        } catch {
            horizonStatus = HorizonMetricsErrorCopy.display(error)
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

    private func metricRow(_ label: String, _ value: String, wrapValue: Bool = false) -> some View {
        HStack(alignment: wrapValue ? .firstTextBaseline : .center) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(value)
                .font(.caption.monospacedDigit().weight(.medium))
                .multilineTextAlignment(.trailing)
                .lineLimit(wrapValue ? 2 : 1)
                .minimumScaleFactor(wrapValue ? 1 : 0.8)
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
    var alertOrigins: [FleetAlertOrigin] = []
    var onAlertOriginSelected: ((FleetAlertOrigin) -> Void)? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var barWidth: CGFloat = 0
    @State private var showAlertOrigins = false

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
        let alertsTappable = metric.id == "alerts" && snapshot.alertCount > 0 && onAlertOriginSelected != nil
        let content = VStack(spacing: 3) {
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
        .accessibilityAddTraits(alertsTappable ? .isButton : [])

        return Group {
            if alertsTappable {
                Button(action: handleAlertsTap) {
                    content
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAlertOrigins, arrowEdge: .bottom) {
                    alertOriginsPopover
                }
            } else {
                content
            }
        }
    }

    private func handleAlertsTap() {
        if alertOrigins.count == 1, let origin = alertOrigins.first {
            onAlertOriginSelected?(origin)
            return
        }
        if alertOrigins.count > 1 {
            showAlertOrigins = true
        }
    }

    private var alertOriginsPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(alertOrigins) { origin in
                Button {
                    showAlertOrigins = false
                    onAlertOriginSelected?(origin)
                } label: {
                    HStack(spacing: 8) {
                        Text(origin.label)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        HStack(spacing: 4) {
                            ForEach(origin.reasons, id: \.self) { reason in
                                Text(reason.rawValue)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if origin.id != alertOrigins.last?.id {
                    Divider()
                }
            }
        }
        .frame(minWidth: 220)
        .padding(.vertical, 4)
        .presentationCompactAdaptation(.popover)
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

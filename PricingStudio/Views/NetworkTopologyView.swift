import PricingStudioCore
import SwiftUI
import SwiftData

struct NetworkTopologyView: View {
    @Query(sort: \Authority.addedAt) private var authorities: [Authority]
    @Query(sort: \Operator.addedAt) private var operators: [Operator]
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var topologyVM = TopologyViewModel()
    @State private var selectedNpub: String?
    /// Inspector / compact sheet visibility. Independent of `selectedNpub`
    /// so Done keeps the node highlight and its dashed vendor edges.
    @State private var showInspector = false
    /// Npubs of nodes whose subtree is currently collapsed in the canvas.
    /// Empty = fully expanded.
    @State private var collapsedNpubs: Set<String> = []
    @State private var lens: TopologyLens = .overview
    @State private var canvasScale: CGFloat = 1
    @State private var pinchBase: CGFloat = 1

    private var isCompact: Bool { sizeClass == .compact }
    private var zoomBand: SemanticZoomBand { SemanticZoomBand.band(scale: Double(canvasScale)) }

    var onNodeSelected: ((String, NetworkTier) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            header
            FleetTelemetryBar(
                snapshot: topologyVM.fleetSnapshot,
                vendorSpend: topologyVM.vendorSpend,
                alertOrigins: fleetAlertOrigins,
                onAlertOriginSelected: { origin in
                    focusNode(id: origin.nodeId)
                }
            )
            Divider()
            graphContent
        }
        .task {
            await topologyVM.buildTopology(authorities: authorities, operators: operators)
            await topologyVM.pollVitals(operators: operators, authorities: authorities)
        }
        .onReceive(NotificationCenter.default.publisher(for: AuthorityReadInvalidation.notification)) { _ in
            Task {
                await topologyVM.refreshAfterCredentialsChanged(
                    operators: operators,
                    authorities: authorities
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: HorizonCatalogInvalidation.notification)) { _ in
            Task {
                await topologyVM.refreshAfterHorizonCredentialsChanged(operators: operators)
            }
        }
        .onDisappear {
            topologyVM.stopPolling()
        }
        .onChange(of: authorities.count) { _, _ in
            Task { await topologyVM.buildTopology(authorities: authorities, operators: operators) }
        }
        .onChange(of: operators.count) { _, _ in
            Task { await topologyVM.buildTopology(authorities: authorities, operators: operators) }
        }
        .inspector(isPresented: inspectorPresented) {
            inspectorContent
                .inspectorColumnWidth(min: 320, ideal: 420, max: 720)
        }
        .sheet(isPresented: compactSheetPresented) {
            inspectorContent
                .presentationDetents([.medium, .large])
        }
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { !isCompact && showInspector && selectedNpub != nil },
            set: { if !$0 { showInspector = false } }
        )
    }

    private var compactSheetPresented: Binding<Bool> {
        Binding(
            get: { isCompact && showInspector && selectedNpub != nil },
            set: { presented in
                showInspector = presented
            }
        )
    }

    @ViewBuilder
    private var inspectorContent: some View {
        if let id = selectedNpub, let node = findNode(id: id) {
            let parent = parentNode(of: node.id)
            let isAuthority = node.tier == .authority || node.tier == .primeAuthority
            OperatorObservabilityPanel(
                title: node.displayName,
                npub: node.tier == .vendor ? node.displayName : node.id,
                endpointURL: endpoint(for: node),
                vitals: topologyVM.vitalsByNpub[node.id],
                vendorSpend: topologyVM.vendorSpend,
                vendorRow: topologyVM.vendorSpendRow(forTopologyId: node.id),
                horizonVendorStatus: node.id == HorizonTopology.topologyVendorId
                    ? topologyVM.horizonVendorInspectorStatus
                    : nil,
                horizonMatches: node.id == HorizonTopology.topologyVendorId
                    ? topologyVM.horizonMatches
                    : [],
                operatorDisplayNames: topologyVM.operatorDisplayNames,
                billedHorizonUsdByOperatorId: node.id == HorizonTopology.topologyVendorId
                    ? topologyVM.billedHorizonUsdByOperatorId()
                    : [:],
                horizonInspectorEpoch: topologyVM.horizonInspectorEpoch,
                operatorSlug: topologyVM.vitalsByNpub[node.id]?.slug,
                isAuthorityNode: isAuthority,
                childOperatorSpend: isAuthority ? authorityChildSpend(for: node) : [],
                providingAuthorityName: node.tier == .operator ? authorityName(forParent: parent) : nil,
                onOpen: node.tier == .vendor ? nil : {
                    onNodeSelected?(node.id, node.tier)
                },
                onClose: {
                    showInspector = false
                }
            )
        } else {
            Text("Select a node")
                .foregroundStyle(.secondary)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Network Topology")
                        .font(.title3.bold())
                    Text("DPYC Infrastructure Providers")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                vendorSpendRefreshControl
                if !isCompact {
                    legendView
                }
            }
            lensPicker
        }
        .padding()
    }

    private var vendorSpendRefreshControl: some View {
        Button {
            Task {
                await topologyVM.refreshFromUser(
                    operators: operators,
                    authorities: authorities
                )
            }
        } label: {
            Group {
                if topologyVM.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .disabled(topologyVM.isRefreshing)
        .accessibilityLabel("Refresh")
    }

    private var lensPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(TopologyLens.allCases) { item in
                    Button {
                        lens = item
                    } label: {
                        Text(isCompact ? item.shortLabel : item.pickerLabel)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(lens == item ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground))
                            )
                            .overlay(
                                Capsule().stroke(lens == item ? Color.accentColor : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.pickerLabel)
                    .accessibilityAddTraits(lens == item ? .isSelected : [])
                }
            }
        }
    }

    private var legendView: some View {
        HStack(spacing: 16) {
            legendItem(tier: .primeAuthority, label: "Prime")
            legendItem(tier: .authority, label: "Authority")
            legendItem(tier: .operator, label: "Operator")
            legendItem(tier: .vendor, label: "Vendor")
        }
        .font(.caption2)
    }

    private func legendItem(tier: NetworkTier, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tier.color)
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var graphContent: some View {
        if topologyVM.isLoading {
            loadingContent
        } else if topologyVM.roots.isEmpty {
            emptyContent
        } else {
            GeometryReader { geometry in
                let metrics = canvasMetrics(viewport: geometry.size)
                ZStack(alignment: .bottomTrailing) {
                    ScrollView([.horizontal, .vertical]) {
                        topologyCanvas(metrics: metrics)
                            .frame(
                                width: metrics.canvasSize.width,
                                height: metrics.canvasSize.height,
                                alignment: .topLeading
                            )
                            .scaleEffect(canvasScale, anchor: .topLeading)
                            .frame(
                                width: metrics.canvasSize.width * canvasScale,
                                height: metrics.canvasSize.height * canvasScale,
                                alignment: .topLeading
                            )
                    }
                    .background(
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { clearCanvasSelection() }
                    )
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                canvasScale = CGFloat(TopologyCanvasZoom.clamp(Double(pinchBase * value)))
                            }
                            .onEnded { _ in
                                pinchBase = canvasScale
                            }
                    )

                    zoomControls(viewport: geometry.size, content: metrics.canvasSize)
                        .padding(12)
                }
            }
        }
    }

    private func zoomControls(viewport: CGSize, content: CGSize) -> some View {
        HStack(spacing: 2) {
            Button {
                applyScale(TopologyCanvasZoom.zoomedOut(from: Double(canvasScale)))
            } label: {
                Image(systemName: "minus")
                    .font(.body.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .disabled(Double(canvasScale) <= TopologyCanvasZoom.minScale + 0.001)
            .accessibilityLabel("Zoom out")

            Button {
                applyScale(1)
            } label: {
                Text("\(Int((canvasScale * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 44)
            }
            .accessibilityLabel("Reset zoom to 100 percent")

            Button {
                applyScale(TopologyCanvasZoom.zoomedIn(from: Double(canvasScale)))
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .disabled(Double(canvasScale) >= TopologyCanvasZoom.maxScale - 0.001)
            .accessibilityLabel("Zoom in")

            Divider()
                .frame(height: 18)

            Button {
                applyScale(TopologyCanvasZoom.fitScale(
                    viewportWidth: Double(viewport.width),
                    viewportHeight: Double(viewport.height),
                    contentWidth: Double(content.width),
                    contentHeight: Double(content.height)
                ))
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Fit topology to screen")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule().stroke(Color.secondary.opacity(0.18), lineWidth: 0.5)
        )
    }

    private func applyScale(_ scale: Double) {
        let clamped = CGFloat(TopologyCanvasZoom.clamp(scale))
        canvasScale = clamped
        pinchBase = clamped
    }

    private var loadingContent: some View {
        VStack(spacing: 24) {
            Image("MiloGreeting")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 400)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 8)

            Text("Pricing Studio")
                .font(.largeTitle.bold())

            HStack(spacing: 8) {
                ProgressView()
                Text("Discovering network…")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyContent: some View {
        VStack(spacing: 24) {
            Image("MiloGreeting")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 400)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 8)

            Text("Pricing Studio")
                .font(.largeTitle.bold())

            Text("Add operators or authorities to see the network topology.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Canvas Rendering

    private struct CanvasMetrics {
        var originalChildCounts: [String: Int]
        var layout: TreeLayout.LayoutResult
        var vendorLayout: [String: CGPoint]
        var visibleVendorEdges: [VendorEdge]
        var treeEdgeOpacity: Double
        var canvasSize: CGSize
    }

    private func canvasMetrics(viewport: CGSize) -> CanvasMetrics {
        let originalChildCounts = collectChildCounts(roots: topologyVM.roots)
        let visibleRoots = topologyVM.roots.map { applyCollapse(to: $0) }
        let layout = TreeLayout.layout(roots: visibleRoots, canvasSize: viewport)
        let vendorLayout = VendorBandLayout.place(
            vendors: topologyVM.vendorNodes,
            tree: layout
        )
        let selectedIsVendor = selectedNpub.map { $0.hasPrefix("vendor:") } ?? false
        let visibleVendorEdges = VendorEdgeFilter.visibleEdges(
            edges: topologyVM.vendorEdges,
            lens: lens,
            selectedNodeId: selectedNpub,
            selectedIsVendor: selectedIsVendor
        )
        let canvasSize = CGSize(
            width: max(viewport.width, max(layout.canvasSize.width, vendorBandWidth(vendorLayout))),
            height: max(viewport.height, vendorBandHeight(layout: layout, vendors: vendorLayout))
        )
        return CanvasMetrics(
            originalChildCounts: originalChildCounts,
            layout: layout,
            vendorLayout: vendorLayout,
            visibleVendorEdges: visibleVendorEdges,
            treeEdgeOpacity: TopologyLensWeighting.treeEdgeOpacity(lens: lens),
            canvasSize: canvasSize
        )
    }

    @ViewBuilder
    private func topologyCanvas(metrics: CanvasMetrics) -> some View {
        let originalChildCounts = metrics.originalChildCounts
        let layout = metrics.layout
        let vendorLayout = metrics.vendorLayout
        let visibleVendorEdges = metrics.visibleVendorEdges
        let treeEdgeOpacity = metrics.treeEdgeOpacity

        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { clearCanvasSelection() }

            ForEach(layout.edges, id: \.id) { edge in
                Path { path in
                    let from = edge.from
                    let to = edge.to
                    let midY = (from.y + to.y) / 2
                    path.move(to: from)
                    path.addCurve(
                        to: to,
                        control1: CGPoint(x: from.x, y: midY),
                        control2: CGPoint(x: to.x, y: midY)
                    )
                }
                .stroke(Color.secondary.opacity(treeEdgeOpacity), lineWidth: 1.5)
            }

            ForEach(visibleVendorEdges) { edge in
                // vendorLayout is keyed by vendorNodes ids (`vendor:neon`, …).
                if let from = position(of: edge.operatorId, in: layout, vendors: vendorLayout),
                   let to = vendorLayout[edge.vendorId] {
                    Group {
                        Path { path in
                            path.move(to: from)
                            path.addLine(to: to)
                        }
                        .stroke(Color.mint.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        if zoomBand == .metrics, topologyVM.vendorSpend != nil,
                           HorizonTopology.labelsEdgeCostAsUSD(
                            edge: edge,
                            layer2: topologyVM.layer2VendorEdges
                           ) {
                            Text(VendorSpend.formatUSD(edge.costSats))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .position(
                                    x: (from.x + to.x) / 2,
                                    y: (from.y + to.y) / 2
                                )
                        }
                    }
                }
            }

            ForEach(layout.nodes, id: \.node.id) { positioned in
                let descendantCount = originalChildCounts[positioned.node.id] ?? 0
                nodeView(
                    positioned.node,
                    isSelected: selectedNpub == positioned.node.id,
                    hasDescendants: descendantCount > 0,
                    isCollapsed: collapsedNpubs.contains(positioned.node.id),
                    hiddenCount: collapsedNpubs.contains(positioned.node.id) ? descendantCount : 0,
                    onToggleCollapse: {
                        toggleCollapse(positioned.node.id)
                    }
                )
                    .position(positioned.position)
                    .onTapGesture {
                        selectNode(positioned.node)
                    }
            }

            ForEach(topologyVM.vendorNodes) { vendor in
                if let point = vendorLayout[vendor.id],
                   shouldShowVendor(vendor.id, visibleEdges: visibleVendorEdges) {
                    nodeView(vendor, isSelected: selectedNpub == vendor.id)
                        .position(point)
                        .onTapGesture {
                            selectNode(vendor)
                        }
                }
            }
        }
        .frame(width: metrics.canvasSize.width, height: metrics.canvasSize.height)
    }

    private func shouldShowVendor(_ vendorId: String, visibleEdges: [VendorEdge]) -> Bool {
        if topologyVM.vendorSpend != nil { return true }
        if lens == .money { return true }
        if selectedNpub == vendorId { return true }
        return visibleEdges.contains(where: { $0.vendorId == vendorId })
    }

    private func selectNode(_ node: TopologyNode) {
        selectedNpub = node.id
        showInspector = true
    }

    private func focusNode(id: String) {
        expandAncestors(of: id)
        selectedNpub = id
        showInspector = true
    }

    private func clearCanvasSelection() {
        selectedNpub = nil
        showInspector = false
    }

    private var fleetAlertOrigins: [FleetAlertOrigin] {
        var labels: [String: String] = [:]
        func walk(_ nodes: [TopologyNode]) {
            for node in nodes {
                labels[node.id] = node.displayName
                walk(node.children)
            }
        }
        walk(topologyVM.roots)
        for vendor in topologyVM.vendorNodes {
            labels[vendor.id] = vendor.displayName
        }
        return FleetTelemetry.alertOrigins(
            Array(topologyVM.vitalsByNpub.values),
            labelsByNodeId: labels
        )
    }

    private func authorityChildSpend(for node: TopologyNode) -> [OperatorAttributedSpend] {
        guard let snapshot = topologyVM.vendorSpend else { return [] }
        let children = node.children
            .filter { $0.tier == .operator }
            .map { child in
                OperatorSpendChild(
                    id: child.id,
                    slug: topologyVM.vitalsByNpub[child.id]?.slug,
                    displayName: child.displayName
                )
            }
        guard !children.isEmpty else { return [] }
        return VendorSpend.operatorSpendBreakdown(operators: children, snapshot: snapshot)
    }

    private func authorityName(forParent parent: TopologyNode?) -> String? {
        guard let parent else { return nil }
        if parent.tier == .authority || parent.tier == .primeAuthority {
            if parent.id == "unregistered-operators" { return nil }
            return parent.displayName
        }
        return nil
    }

    private func position(
        of id: String,
        in layout: TreeLayout.LayoutResult,
        vendors: [String: CGPoint]
    ) -> CGPoint? {
        layout.nodes.first(where: { $0.node.id == id })?.position ?? vendors[id]
    }

    private func vendorBandWidth(_ vendors: [String: CGPoint]) -> CGFloat {
        (vendors.values.map(\.x).max() ?? 0) + 80
    }

    private func vendorBandHeight(layout: TreeLayout.LayoutResult, vendors: [String: CGPoint]) -> CGFloat {
        let vendorMax = vendors.values.map(\.y).max() ?? 0
        return max(layout.canvasSize.height, vendorMax + 80)
    }

    // MARK: - Collapse helpers

    private func toggleCollapse(_ npub: String) {
        if collapsedNpubs.contains(npub) {
            collapsedNpubs.remove(npub)
        } else {
            collapsedNpubs.insert(npub)
        }
    }

    /// Recursively trim children out of any node whose npub is in
    /// `collapsedNpubs` so the layout engine doesn't lay them out.
    private func applyCollapse(to node: TopologyNode) -> TopologyNode {
        if collapsedNpubs.contains(node.id) {
            return TopologyNode(id: node.id, displayName: node.displayName, tier: node.tier, children: [])
        }
        let trimmed = node.children.map { applyCollapse(to: $0) }
        return TopologyNode(id: node.id, displayName: node.displayName, tier: node.tier, children: trimmed)
    }

    /// Count of total descendants per node id, computed from the un-trimmed
    /// roots so collapsed nodes can show how many they're hiding.
    private func collectChildCounts(roots: [TopologyNode]) -> [String: Int] {
        var counts: [String: Int] = [:]
        @discardableResult
        func walk(_ n: TopologyNode) -> Int {
            var total = 0
            for c in n.children {
                total += 1 + walk(c)
            }
            counts[n.id] = total
            return total
        }
        for r in roots { walk(r) }
        return counts
    }

    private func nodeView(
        _ node: TopologyNode,
        isSelected: Bool,
        hasDescendants: Bool = false,
        isCollapsed: Bool = false,
        hiddenCount: Int = 0,
        onToggleCollapse: (() -> Void)? = nil
    ) -> some View {
        let vitals = topologyVM.vitalsByNpub[node.id]
        let appearance = TopologyLensWeighting.appearance(
            lens: lens,
            vitals: vitals,
            fleetMaxBurn: topologyVM.fleetMaxBurn
        )
        let radius = node.tier.nodeRadius * appearance.radiusScale
        let fill = heatmapColor(for: node, vitals: vitals, appearance: appearance)
        let vendorRow = topologyVM.vendorSpendRow(forTopologyId: node.id)

        return VStack(spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    if vitals?.pulse == .surge {
                        Circle()
                            .stroke(Color.green.opacity(0.45), lineWidth: 3)
                            .frame(width: radius * 2 + 16, height: radius * 2 + 16)
                            .modifier(PulseModifier(color: .green))
                    } else if vitals?.pulse == .bleed {
                        Circle()
                            .stroke(Color.red.opacity(0.45), lineWidth: 3)
                            .frame(width: radius * 2 + 16, height: radius * 2 + 16)
                            .modifier(PulseModifier(color: .red))
                    }

                    Circle()
                        .fill(fill.opacity(vendorFillOpacity(vendorRow, selected: isSelected, fallback: appearance.fillOpacity)))
                        .frame(width: radius * 2, height: radius * 2)

                    Circle()
                        .strokeBorder(alivenessStroke(vitals), style: alivenessStrokeStyle(vitals))
                        .frame(width: radius * 2, height: radius * 2)

                    if vitals?.selfSensing == true {
                        Circle()
                            .trim(from: 0, to: vitals?.costCoveredShare ?? 0)
                            .stroke(Color.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: radius * 2 + 8, height: radius * 2 + 8)
                        if vitals?.hasShortfall == true {
                            Circle()
                                .stroke(Color.red.opacity(0.85), lineWidth: 1.5)
                                .frame(width: radius * 2 + 12, height: radius * 2 + 12)
                        }
                    } else if node.tier == .operator || node.tier == .authority {
                        Circle()
                            .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
                            .frame(width: radius * 2 + 8, height: radius * 2 + 8)
                    }

                    if isSelected {
                        Circle()
                            .strokeBorder(node.tier.color, lineWidth: 3)
                            .frame(width: radius * 2 + 6, height: radius * 2 + 6)
                    }

                    if zoomBand != .heatmap {
                        Image(systemName: node.tier.iconName)
                            .font(.system(size: radius * 0.7))
                            .foregroundStyle(isSelected ? .white : node.tier.color)
                    }
                }

                if vendorRow?.isError == true {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                        .background(Circle().fill(Color(.systemBackground)))
                        .offset(x: radius * 0.7, y: radius * 0.7)
                }

                if hasDescendants, let onToggleCollapse {
                    disclosureBadge(
                        isCollapsed: isCollapsed,
                        hiddenCount: hiddenCount,
                        tier: node.tier,
                        onTap: onToggleCollapse
                    )
                    .offset(x: 6, y: 6)
                }
            }

            if zoomBand != .heatmap {
                Text(node.displayName)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? node.tier.color : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 80)
            }

            if zoomBand == .metrics, let metric = metricCaption(for: node, vitals: vitals) {
                Text(metric)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(vendorRow?.isError == true ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .frame(width: 80)
            }
        }
    }

    private func vendorFillOpacity(_ row: VendorSpendRow?, selected: Bool, fallback: Double) -> Double {
        guard let row else { return selected ? 1.0 : fallback }
        if selected { return 1.0 }
        if row.isNotConfigured { return 0.18 }
        if row.isError { return 0.55 }
        return 0.85
    }

    private func heatmapColor(for node: TopologyNode, vitals: NodeVitals?, appearance: LensAppearance) -> Color {
        if node.tier == .vendor, let row = topologyVM.vendorSpendRow(forTopologyId: node.id) {
            if row.isError { return .orange }
            if row.isNotConfigured { return .gray }
            return node.tier.color
        }
        guard zoomBand == .heatmap || lens != .overview else { return node.tier.color }
        switch lens {
        case .overview:
            return node.tier.color
        case .aliveness:
            switch vitals?.aliveness ?? .unknown {
            case .live: return .green
            case .stale: return .yellow
            case .down: return .red
            case .unknown: return .gray
            }
        case .resources:
            return Color(hue: 0.58 - appearance.heatmap * 0.58, saturation: 0.75, brightness: 0.9)
        case .money:
            if topologyVM.vendorSpend != nil, node.tier == .operator {
                let billed = topologyVM.attributedVendorSpend(forOperator: node.id, displayName: node.displayName)
                return billed > 0 ? .mint : .gray
            }
            return (vitals?.netMarginSatsPerDay ?? 0) >= 0 ? .green : .red
        }
    }

    private func alivenessStroke(_ vitals: NodeVitals?) -> Color {
        switch vitals?.aliveness ?? .unknown {
        case .live: return .green
        case .stale: return .yellow
        case .down: return .red
        case .unknown: return .secondary
        }
    }

    private func alivenessStrokeStyle(_ vitals: NodeVitals?) -> StrokeStyle {
        if vitals?.selfSensing == true {
            return StrokeStyle(lineWidth: 2)
        }
        return StrokeStyle(lineWidth: 1.5, dash: [3, 2])
    }

    private func metricCaption(for node: TopologyNode, vitals: NodeVitals?) -> String? {
        if node.tier == .vendor {
            guard let row = topologyVM.vendorSpendRow(forTopologyId: node.id) else { return nil }
            if row.isError { return "Error" }
            if row.isNotConfigured { return "Setup" }
            if node.id == HorizonTopology.topologyVendorId, topologyVM.horizonCatalogResolved {
                let matched = topologyVM.horizonMatches.count
                return matched == 1 ? "1 MCP" : "\(matched) MCPs"
            }
            let daily = row.dailyCostUsd.map(VendorSpend.formatUSD) ?? "—"
            return row.estimated ? "\(daily) ~est" : daily
        }
        if topologyVM.vendorSpend != nil, node.tier == .operator, lens == .money {
            let billed = topologyVM.attributedVendorSpend(forOperator: node.id, displayName: node.displayName)
            return billed > 0 ? VendorSpend.formatUSD(billed) : "—"
        }
        guard let vitals else { return "—" }
        if !vitals.selfSensing { return "unsensed" }
        switch lens {
        case .overview, .aliveness:
            return vitals.aliveness.rawValue
        case .resources:
            if let cpu = vitals.processCPUPct { return String(format: "%.0f%% cpu", cpu) }
            return "\(vitals.neonQueries) q"
        case .money:
            return FleetTelemetry.formatSats(vitals.netMarginSatsPerDay)
        }
    }

    private func disclosureBadge(
        isCollapsed: Bool,
        hiddenCount: Int,
        tier: NetworkTier,
        onTap: @escaping () -> Void
    ) -> some View {
        let label: String = isCollapsed && hiddenCount > 0 ? "+\(hiddenCount)" : ""
        return HStack(spacing: 2) {
            Image(systemName: isCollapsed ? "plus.circle.fill" : "minus.circle.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white, tier.color)
                .background(Circle().fill(Color(.systemBackground)))
            if !label.isEmpty {
                Text(label)
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(tier.color)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(Color(.systemBackground))
                            .overlay(Capsule().stroke(tier.color.opacity(0.6), lineWidth: 0.5))
                    )
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityLabel(isCollapsed ? "Expand subtree (\(hiddenCount) hidden)" : "Collapse subtree")
    }

    private func findNode(id: String) -> TopologyNode? {
        if let vendor = topologyVM.vendorNodes.first(where: { $0.id == id }) { return vendor }
        func walk(_ nodes: [TopologyNode]) -> TopologyNode? {
            for node in nodes {
                if node.id == id { return node }
                if let found = walk(node.children) { return found }
            }
            return nil
        }
        return walk(topologyVM.roots)
    }

    private func parentNode(of id: String) -> TopologyNode? {
        func walk(_ nodes: [TopologyNode], parent: TopologyNode?) -> TopologyNode? {
            for node in nodes {
                if node.id == id { return parent }
                if let found = walk(node.children, parent: node) { return found }
            }
            return nil
        }
        return walk(topologyVM.roots, parent: nil)
    }

    /// Uncollapse every ancestor so a node hidden by a collapsed Authority
    /// (or Prime) branch is laid out on the canvas.
    private func expandAncestors(of id: String) {
        var ancestors: [String] = []
        func walk(_ nodes: [TopologyNode], path: [String]) -> Bool {
            for node in nodes {
                if node.id == id {
                    ancestors = path
                    return true
                }
                if walk(node.children, path: path + [node.id]) { return true }
            }
            return false
        }
        _ = walk(topologyVM.roots, path: [])
        for ancestor in ancestors {
            collapsedNpubs.remove(ancestor)
        }
    }

    private func endpoint(for node: TopologyNode) -> String? {
        if let op = operators.first(where: { $0.npub == node.id }) { return op.mcpEndpointURL }
        if let auth = authorities.first(where: { $0.npub == node.id }) { return auth.mcpEndpointURL }
        return nil
    }
}

private struct PulseModifier: ViewModifier {
    let color: Color
    @State private var pulse = false

    func body(content: Content) -> some View {
        content
            .opacity(pulse ? 0.25 : 0.9)
            .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = true }
            .accessibilityHidden(true)
    }
}

enum VendorBandLayout {
    static func place(vendors: [TopologyNode], tree: TreeLayout.LayoutResult) -> [String: CGPoint] {
        guard !vendors.isEmpty else { return [:] }
        let maxY = tree.nodes.map(\.position.y).max() ?? 60
        let y = maxY + 120
        let spacing: CGFloat = 100
        let totalWidth = CGFloat(max(vendors.count - 1, 0)) * spacing
        let startX = max(60, (tree.canvasSize.width - totalWidth) / 2)
        var positions: [String: CGPoint] = [:]
        for (index, vendor) in vendors.enumerated() {
            positions[vendor.id] = CGPoint(x: startX + CGFloat(index) * spacing, y: y)
        }
        return positions
    }
}

// MARK: - Tree Layout Engine

enum TreeLayout {
    struct PositionedNode {
        let node: TopologyNode
        let position: CGPoint
    }

    struct Edge: Identifiable {
        let id: String
        let from: CGPoint
        let to: CGPoint
    }

    struct LayoutResult {
        let nodes: [PositionedNode]
        let edges: [Edge]
        let canvasSize: CGSize
    }

    static func layout(roots: [TopologyNode], canvasSize: CGSize) -> LayoutResult {
        let horizontalSpacing: CGFloat = 100
        let verticalSpacing: CGFloat = 120
        let topPadding: CGFloat = 60
        let leftPadding: CGFloat = 60

        var positionedNodes: [PositionedNode] = []
        var edges: [Edge] = []
        var currentX: CGFloat = leftPadding

        for root in roots {
            let (nodes, edgeList, width) = layoutSubtree(
                node: root,
                x: currentX,
                y: topPadding,
                horizontalSpacing: horizontalSpacing,
                verticalSpacing: verticalSpacing
            )
            positionedNodes.append(contentsOf: nodes)
            edges.append(contentsOf: edgeList)
            currentX += width + horizontalSpacing
        }

        let maxX = positionedNodes.map(\.position.x).max() ?? 0
        let maxY = positionedNodes.map(\.position.y).max() ?? 0
        let treeWidth = maxX + leftPadding
        let treeHeight = maxY + topPadding
        let finalWidth = max(canvasSize.width, treeWidth + leftPadding)
        let finalHeight = max(canvasSize.height, treeHeight + topPadding)

        // Center the tree in the canvas
        let offsetX = max(0, (finalWidth - treeWidth) / 2 - leftPadding)
        let offsetY = max(0, (finalHeight - treeHeight) / 2 - topPadding)
        let centeredNodes = positionedNodes.map { pn in
            PositionedNode(node: pn.node, position: CGPoint(x: pn.position.x + offsetX, y: pn.position.y + offsetY))
        }
        let centeredEdges = edges.map { e in
            Edge(id: e.id,
                 from: CGPoint(x: e.from.x + offsetX, y: e.from.y + offsetY),
                 to: CGPoint(x: e.to.x + offsetX, y: e.to.y + offsetY))
        }

        return LayoutResult(
            nodes: centeredNodes,
            edges: centeredEdges,
            canvasSize: CGSize(width: finalWidth, height: finalHeight)
        )
    }

    /// Returns (positioned nodes, edges, subtree width)
    private static func layoutSubtree(
        node: TopologyNode,
        x: CGFloat,
        y: CGFloat,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat
    ) -> ([PositionedNode], [Edge], CGFloat) {
        guard !node.children.isEmpty else {
            let positioned = PositionedNode(node: node, position: CGPoint(x: x, y: y))
            return ([positioned], [], horizontalSpacing)
        }

        var allNodes: [PositionedNode] = []
        var allEdges: [Edge] = []
        var childX = x
        var childWidths: CGFloat = 0

        for child in node.children {
            let (childNodes, childEdges, childWidth) = layoutSubtree(
                node: child,
                x: childX,
                y: y + verticalSpacing,
                horizontalSpacing: horizontalSpacing,
                verticalSpacing: verticalSpacing
            )
            allNodes.append(contentsOf: childNodes)
            allEdges.append(contentsOf: childEdges)
            childX += childWidth
            childWidths += childWidth
        }

        // Center parent over children
        let childIds = Set(node.children.map(\.id))
        let directChildPositions = allNodes.filter { childIds.contains($0.node.id) }.map(\.position.x)
        let parentX = directChildPositions.isEmpty
            ? x
            : (directChildPositions.min()! + directChildPositions.max()!) / 2
        let parentPos = CGPoint(x: parentX, y: y)

        let parentNode = PositionedNode(node: node, position: parentPos)
        allNodes.insert(parentNode, at: 0)

        // Edges from parent to direct children
        for child in node.children {
            if let childPos = allNodes.first(where: { $0.node.id == child.id })?.position {
                allEdges.append(Edge(
                    id: "\(node.id)->\(child.id)",
                    from: parentPos,
                    to: childPos
                ))
            }
        }

        return (allNodes, allEdges, childWidths)
    }
}

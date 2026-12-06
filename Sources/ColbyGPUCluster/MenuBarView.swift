import AppKit
import SwiftUI

enum AppShellTimestampLabel {
    static let failurePrefix = "Failed "
    static let successPrefix = "Last updated "

    static func age(from timestamp: Date, to now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(timestamp)))
        if seconds >= 3_600 { return "\(seconds / 3_600)h" }
        if seconds >= 60 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }
}


@MainActor
struct MenuBarStatusPresentation: Equatable {
    let text: String
    let symbolName: String
    let accessibilityLabel: String

    static let checking = Self(text: "—", symbolName: "building.2.fill", accessibilityLabel: "Checking GPU availability")

    private init(text: String, symbolName: String, accessibilityLabel: String) {
        self.text = text
        self.symbolName = symbolName
        self.accessibilityLabel = accessibilityLabel
    }

    init(store: ClusterStore, source: ClusterSource? = nil, staleAfter: TimeInterval = 120, now: Date = .now) {
        let matchesSource = source == nil || store.activeSource == nil || store.activeSource == source
        let hasCounts = matchesSource && store.hasLoaded && !store.snapshot.nodes.isEmpty
        text = hasCounts ? store.snapshot.menuBarAvailabilityText : "—"
        let availabilityLabel: String
        if matchesSource, let error = store.errorMessage {
            symbolName = "exclamationmark.triangle"
            availabilityLabel = !hasCounts
                ? "GPU availability unavailable: \(error)"
                : "GPU availability may be outdated: \(error)"
        } else if hasCounts, store.refreshState(at: now, staleAfter: staleAfter) == .stale {
            symbolName = "clock.arrow.circlepath"
            availabilityLabel = "Last known GPU availability: \(text)"
        } else {
            symbolName = "building.2.fill"
            availabilityLabel = hasCounts ? text : "Checking GPU availability"
        }
        if matchesSource, let fallback = store.statusPageFallbackMessage {
            accessibilityLabel = "\(availabilityLabel) · \(fallback)"
        } else {
            accessibilityLabel = availabilityLabel
        }
    }
}

struct MenuBarStatusLabel: View {
    let store: ClusterStore

    var body: some View {
        let presentation = store.menuBarStatus
        HStack(spacing: 4) {
            Image(systemName: presentation.symbolName)
            Text(presentation.text).monospacedDigit()
        }
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}

private enum PanelViewMode: String, CaseIterable {
    case diorama, nodes, queue

    var title: String { rawValue.capitalized }
}

private enum QueueLaneScope: String, CaseIterable {
    case gpu, cpu

    var title: String { rawValue.uppercased() }
    func color(in palette: AppPalette) -> Color { self == .gpu ? palette.gpu : palette.cpu }
}

private struct PanelQueues {
    let gpu: [PendingJob]
    let cpu: [PendingJob]

    init(snapshot: ClusterSnapshot?) {
        gpu = snapshot?.gpuPending ?? []
        cpu = snapshot?.allCPUPending ?? []
    }

    var isEmpty: Bool { gpu.isEmpty && cpu.isEmpty }
    subscript(scope: QueueLaneScope) -> [PendingJob] { scope == .gpu ? gpu : cpu }

    func hasOwnJob(_ identity: ClusterIdentity) -> Bool {
        gpu.contains { identity.isOwn($0.user) } || cpu.contains { identity.isOwn($0.user) }
    }
}

struct MenuBarPanel: View {
    let store: ClusterStore
    private let themeOverride: AppTheme?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sshHost") private var sshHost = ""
    @AppStorage("statusPageURL") private var statusPageURL = ClusterSourceDefaults.statusPageURL
    @AppStorage("dataSourceKind") private var dataSourceKind = ClusterSourceKind.statusPage.rawValue
    @AppStorage("localSnapshotPath") private var localSnapshotPath = ClusterSourceDefaults.localSnapshotPath
    @AppStorage("hubSocketPath") private var hubSocketPath = ClusterSourceDefaults.hubSocketPath
    @AppStorage("privateSSHMux") private var privateSSHMux = false
    @AppStorage("appTheme") private var appTheme = AppTheme.graphite.rawValue
    @AppStorage("refreshInterval") private var refreshInterval = 60
    @AppStorage("panelViewMode") private var mode = PanelViewMode.diorama
    @AppStorage("queueLaneScope") private var queueScope = QueueLaneScope.gpu
    @AppStorage(ClusterIdentity.preferenceKey) private var clusterUsername = ""
    @State private var selectedPlotID: String?
    @State private var focusPlotID: String?
    @State private var resolvedSSHUser: (host: String, user: String?)?

    init(store: ClusterStore, themeOverride: AppTheme? = nil) {
        self.store = store
        self.themeOverride = themeOverride
    }

    private var source: ClusterSource {
        ClusterSourceResolution.source(
            kind: dataSourceKind, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux, hubPath: hubSocketPath
        )
    }

    private var palette: AppPalette { (themeOverride ?? AppTheme(rawValue: appTheme) ?? .graphite).palette }
    private var matchesSource: Bool { store.activeSource == nil || store.activeSource == source }
    private var staleAfter: TimeInterval {
        Double(RefreshLoopPolicy.effectiveInterval(
            refreshInterval, minimum: RefreshLoopPolicy.minimumInterval(forSource: source)
        ) * 2)
    }

    var body: some View {
        let snapshot = matchesSource && store.hasLoaded ? store.snapshot : nil
        let queues = PanelQueues(snapshot: snapshot)
        let host = ClusterIdentity.trimmed(sshHost)
        let lookupHost = ClusterIdentity.trimmed(clusterUsername).isEmpty ? host : ""
        let identity = ClusterIdentity(
            clusterUsername: clusterUsername, sshHost: host,
            resolvedSSHUser: resolvedSSHUser?.host == host ? resolvedSSHUser?.user : nil
        )
        let palette = palette

        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let isLastKnown = matchesSource && (store.isCachedSnapshot
                || store.refreshState(at: timeline.date, staleAfter: staleAfter) == .stale)
            VStack(spacing: 0) {
                PanelHeader(
                    snapshot: snapshot, queues: queues, identity: identity,
                    transportBadge: matchesSource ? store.activeTransportBadge : nil,
                    lastSuccessfulAt: matchesSource ? store.lastSuccessfulAt : nil,
                    isLastKnown: isLastKnown, now: timeline.date, isRefreshing: store.isRefreshing,
                    palette: palette, onRefresh: refresh
                )
                panelDivider(palette)
                StatusRibbon(entries: ribbons(at: timeline.date), palette: palette)

                ZStack(alignment: .bottom) {
                    CitySceneView(
                        store: store, palette: palette, isObscured: mode != .diorama,
                        selectedPlotID: $selectedPlotID, focusPlotID: $focusPlotID, identity: identity
                    )
                    .id(source)
                    .allowsHitTesting(mode == .diorama)
                    .accessibilityHidden(mode != .diorama)
                    sceneMessage(snapshot: snapshot, palette: palette)
                    GeometryReader { proxy in
                        VStack(spacing: 0) {
                            Spacer(minLength: 56)
                            if mode != .diorama {
                                DrawerSurface(palette: palette) {
                                    if mode == .nodes {
                                        NodesDrawer(snapshot: snapshot, palette: palette, onSelect: selectNode)
                                    } else {
                                        QueueDrawer(
                                            queues: queues, scope: $queueScope, identity: identity,
                                            queuePublished: snapshot?.queuePublished == true || !queues.isEmpty, palette: palette
                                        )
                                    }
                                }
                                .frame(height: max(0, proxy.size.height - 56))
                                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                            }
                        }
                        .animation(.easeOut(duration: 0.22), value: mode != .diorama)
                    }
                    .allowsHitTesting(mode != .diorama)
                    .accessibilityHidden(mode == .diorama)
                }
                .frame(minHeight: 360, maxHeight: .infinity)
                .clipped()

                if mode == .diorama, !queues.isEmpty {
                    QueueEntranceLane(
                        queues: queues, scope: $queueScope, identity: identity,
                        palette: palette, isLastKnown: isLastKnown
                    )
                }
                panelDivider(palette)
                PanelFooter(mode: $mode, palette: palette)
            }
        }
        .frame(width: 460, height: 600)
        .background(palette.background)
        .foregroundStyle(palette.primary)
        .task(id: lookupHost) {
            guard !lookupHost.isEmpty else { return }
            let user = await ClusterSSHUserCache.shared.username(for: lookupHost)
            guard !Task.isCancelled else { return }
            resolvedSSHUser = (lookupHost, user)
        }
        .onChange(of: source) { _, _ in
            selectedPlotID = nil
            focusPlotID = nil
        }
    }

    private func refresh() {
        Task { await store.refresh(source: source) }
    }

    private func selectNode(_ node: ClusterNode) {
        guard let plotID = CityAtlasLayout.firstPlotID(for: node) else { return }
        selectedPlotID = plotID
        focusPlotID = plotID
        mode = .diorama
    }

    private func ribbons(at now: Date) -> [StatusRibbon.Entry] {
        guard matchesSource else { return [] }
        var entries: [StatusRibbon.Entry] = []
        if let error = store.errorMessage {
            let failureAge = store.lastErrorAt.map {
                " · \(AppShellTimestampLabel.failurePrefix)\(AppShellTimestampLabel.age(from: $0, to: now)) ago"
            } ?? ""
            entries.append(.init(text: error, detail: error + failureAge, symbol: "exclamationmark.triangle.fill", status: .busy))
        }
        if let fallback = store.statusPageFallbackMessage {
            entries.append(.init(text: fallback, detail: fallback, symbol: "arrow.triangle.branch", status: .partial))
        }
        if !store.snapshot.incomplete.isEmpty {
            let text = "Partial snapshot · \(store.snapshot.incomplete.joined(separator: ", "))"
            entries.append(.init(text: text, detail: text, symbol: "exclamationmark.circle", status: .partial))
        }
        return entries
    }

    @ViewBuilder
    private func sceneMessage(snapshot: ClusterSnapshot?, palette: AppPalette) -> some View {
        if let snapshot {
            if snapshot.nodes.isEmpty, snapshot.cpuNodes.isEmpty {
                ContentUnavailableView {
                    if store.errorMessage != nil {
                        Label("Couldn't survey the province", systemImage: "exclamationmark.triangle")
                    } else {
                        Label("No nodes reported", systemImage: "building.2")
                    }
                } description: {
                    Text(store.errorMessage ?? "No cluster nodes were reported via \(source.displayName).")
                        .lineLimit(3)
                } actions: {
                    Button(store.isRefreshing ? "Retrying…" : "Retry", action: refresh)
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isRefreshing)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("Surveying the province via \(source.displayName)")
                    .font(.callout)
                    .foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        }
    }
}

private func panelDivider(_ palette: AppPalette) -> some View {
    Rectangle().fill(palette.divider).frame(height: 1)
}

private struct PanelHeader: View {
    let snapshot: ClusterSnapshot?
    let queues: PanelQueues
    let identity: ClusterIdentity
    let transportBadge: String?
    let lastSuccessfulAt: Date?
    let isLastKnown: Bool
    let now: Date
    let isRefreshing: Bool
    let palette: AppPalette
    let onRefresh: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "building.2.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(CalmCityStyle.paper.color)
                    .frame(width: 22, height: 22)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text("Colby Cluster")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize()
                if let transportBadge {
                    TransportPill(
                        badge: transportBadge, timestamp: lastSuccessfulAt, isLastKnown: isLastKnown,
                        now: now, palette: palette
                    )
                }
                Spacer(minLength: 4)
                Button(action: onRefresh) {
                    let spins = isRefreshing && !reduceMotion
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(spins ? 360 : 0))
                        .animation(spins ? .linear(duration: 0.9).repeatForever(autoreverses: false) : nil, value: spins)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRefreshing)
                .accessibilityLabel(isRefreshing ? "Refreshing cluster state" : "Refresh cluster state")
                .help("Refresh cluster state")
            }
            .frame(height: 24)

            HStack(spacing: 6) {
                gpuTile
                cpuTile
                queueTile
            }
        }
        // The two rows and their gap use 68 pt; divide the remaining 10 pt
        // asymmetrically to keep the header exactly 78 pt.
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(height: 78)
        .background(palette.surface)
    }

    private var gpuTile: some View {
        let total = snapshot?.totalGPUs ?? 0
        let free = snapshot?.freeGPUs
        let unknown = snapshot?.unknownGPUs ?? 0
        let fraction = total > 0 ? Double(snapshot?.busyCount ?? 0) / Double(total) : 0
        return SummaryTile(
            title: "GPU", symbol: "square.stack.3d.up.fill", value: free.map { "\($0) free / \(total)" },
            help: gpuHelp, palette: palette
        ) {
            SummaryMeter(
                fraction: fraction, color: palette.gpu, track: palette.track,
                unknownFraction: total > 0 ? Double(unknown) / Double(total) : 0,
                unknownColor: palette.status(.unknown)
            )
            .frame(height: 4)
            .accessibilityHidden(true)
        }
    }

    private var cpuTile: some View {
        let cores = snapshot?.cpuCoreTotals
        let fraction = cores.flatMap { $0.total > 0 ? Double($0.allocated) / Double($0.total) : nil }
        return SummaryTile(
            title: "CPU", symbol: "memorychip", value: cores.map { "\($0.total - $0.allocated)c free" },
            help: cpuHelp, palette: palette
        ) {
            UtilizationBar(fraction: fraction, color: palette.cpu, track: palette.track)
                .frame(height: 4)
                .accessibilityHidden(true)
        }
    }

    private var queueTile: some View {
        let published = snapshot?.queuePublished == true || !queues.isEmpty
        return SummaryTile(
            title: "Queue", symbol: "person.3.sequence.fill", value: published ? "\(queues.gpu.count)" : nil,
            hasOwnJob: queues.hasOwnJob(identity), help: queueHelp, palette: palette
        ) {
            Text(published ? "GPU · \(queues.cpu.count) CPU" : "Queue not reported")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
        }
    }

    private var gpuHelp: String {
        guard let snapshot else { return "GPU nodes not in this snapshot" }
        var counts: [String: (used: Int, total: Int, unknown: Int)] = [:]
        for node in snapshot.nodes {
            for resource in node.gres {
                counts[resource.gpuType, default: (0, 0, 0)].total += resource.count
                if let used = resource.used {
                    counts[resource.gpuType, default: (0, 0, 0)].used += used
                } else {
                    counts[resource.gpuType, default: (0, 0, 0)].unknown += resource.count
                }
            }
        }
        let summary = counts.sorted { $0.key < $1.key }.map { type, count in
            if count.unknown > 0, count.unknown == count.total { return "\(type) unknown" }
            let usage = "\(type) \(count.used)/\(count.total)"
            return count.unknown > 0 ? "\(usage) (\(count.unknown) unknown)" : usage
        }.joined(separator: " · ")
        let details = summary.isEmpty ? "GPU nodes not in this snapshot" : summary
        return snapshot.topologyFingerprint.map { "\(details)\nTopology SHA-256: \($0)" } ?? details
    }

    private var cpuHelp: String {
        guard let nodes = snapshot?.cpuNodes, !nodes.isEmpty else { return "CPU nodes not in this snapshot" }
        return nodes.prefix(6).map { node in
            "\(node.name): \(node.cpu?.text ?? "—") cores allocated"
        }.joined(separator: "\n")
    }

    private var queueHelp: String {
        let visibility: String
        if snapshot?.queuePublished != true, queues.isEmpty {
            visibility = "Queue not reported"
        } else {
            let qualifier = snapshot?.jobsScope.map { $0 == "cluster_queue" ? "" : " visible" } ?? ""
            visibility = "\(queues.gpu.count) GPU · \(queues.cpu.count) CPU\(qualifier) pending"
        }
        guard let leases = snapshot?.leases else { return visibility }
        let counts = leases.reduce(into: [String: Int]()) { $0[$1.state, default: 0] += 1 }
        let states = counts.sorted(by: { $0.key < $1.key }).map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        let quantity = "\(leases.count) harness lease\(leases.count == 1 ? "" : "s")"
        return "\(visibility)\n\(states.isEmpty ? quantity : "\(quantity) · \(states)")"
    }
}

private struct SummaryTile<Detail: View>: View {
    let title: String
    let symbol: String
    let value: String?
    var hasOwnJob = false
    let help: String
    let palette: AppPalette
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .accessibilityHidden(true)
                Text(title).font(.caption2)
                Spacer(minLength: 2)
                if hasOwnJob {
                    Circle().fill(palette.own).frame(width: 6, height: 6)
                        .accessibilityLabel("You have a job waiting")
                }
                Text(value ?? "—")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(value == nil ? palette.secondary : palette.primary)
            }
            .foregroundStyle(palette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.80)
            detail()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 36)
        .background(palette.elevated, in: shape)
        .overlay { shape.strokeBorder(palette.divider, lineWidth: 0.5) }
        .accessibilityElement(children: .combine)
        .help(help)
    }
}

private struct SummaryMeter: View {
    let fraction: Double
    let color: Color
    let track: Color
    let unknownFraction: Double
    let unknownColor: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack(alignment: .leading) {
                track
                color.frame(width: width * min(1, max(0, fraction)))
            }
            .overlay(alignment: .trailing) {
                if unknownFraction > 0 {
                    Canvas { context, size in
                        var stripes = Path()
                        for x in stride(from: -height, to: size.width, by: 4) {
                            stripes.move(to: CGPoint(x: x, y: size.height))
                            stripes.addLine(to: CGPoint(x: x + height, y: 0))
                        }
                        context.stroke(stripes, with: .color(unknownColor), lineWidth: 1)
                    }
                    .frame(width: width * min(1, unknownFraction))
                    .clipped()
                }
            }
            .clipShape(Capsule())
        }
    }
}

private struct TransportPill: View {
    let badge: String
    let timestamp: Date?
    let isLastKnown: Bool
    let now: Date
    let palette: AppPalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseAtPeak = false

    private var dot: Color {
        switch badge {
        case "Hub Live", "Hub": palette.status(.idle)
        case "SSH": palette.accent
        case "Status Page": palette.status(.partial)
        default: palette.status(.unknown)
        }
    }

    private var fill: Color {
        switch badge {
        case "Hub Live": palette.statusFill(.idle)
        case "Status Page": palette.statusFill(.partial)
        default: palette.elevated
        }
    }

    var body: some View {
        let pulses = badge == "Hub Live" && !reduceMotion
        let age = timestamp.map { (isLastKnown ? "last known " : "") + AppShellTimestampLabel.age(from: $0, to: now) }
        HStack(spacing: 4) {
            Circle().fill(dot).frame(width: 6, height: 6)
                .opacity(pulses && !pulseAtPeak ? 0.55 : 1)
                .accessibilityHidden(true)
            Text(age.map { "\(badge) · \($0)" } ?? badge)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(badge == "Local File" || badge == "Cached" ? palette.secondary : palette.primary)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(fill, in: Capsule())
        .task(id: pulses) {
            pulseAtPeak = false
            if pulses {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulseAtPeak = true }
            }
        }
    }
}

private struct StatusRibbon: View {
    struct Entry {
        let text: String
        let detail: String
        let symbol: String
        let status: NodeStatus
    }

    let entries: [Entry]
    let palette: AppPalette

    var body: some View {
        if let entry = entries.first {
            HStack(spacing: 6) {
                Image(systemName: entry.symbol)
                    .foregroundStyle(palette.status(entry.status))
                    .accessibilityHidden(true)
                Text(entry.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if entries.count > 1 {
                    Text("+\(entries.count - 1)")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .accessibilityLabel("\(entries.count - 1) more status messages")
                }
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(palette.statusFill(entry.status))
            .accessibilityElement(children: .combine)
            .help(entries.map(\.detail).joined(separator: "\n"))
        }
    }
}

private struct PanelFooter: View {
    @Binding var mode: PanelViewMode
    let palette: AppPalette

    var body: some View {
        HStack {
            SettingsLink {
                Image(systemName: "gear")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .help("Settings")
            Spacer()
            ViewModePicker(mode: $mode, palette: palette)
            Spacer()
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quit Colby GPU Cluster")
            .help("Quit Colby GPU Cluster")
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(palette.surface)
    }
}

private struct ViewModePicker: View {
    @Binding var mode: PanelViewMode
    let palette: AppPalette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PanelViewMode.allCases, id: \.self) { segment in
                Button {
                    mode = segment
                } label: {
                    Text(segment.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(mode == segment ? palette.primary : palette.secondary)
                        .frame(width: 60, height: 22)
                        .background(mode == segment ? palette.accent.opacity(0.22) : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == segment ? .isSelected : [])
            }
        }
        .background(palette.elevated, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Panel view")
    }
}

private struct DrawerSurface<Content: View>: View {
    let palette: AppPalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12)
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.surface)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(palette.divider, lineWidth: 0.5)
                    .mask(alignment: .top) { Rectangle().frame(height: 12) }
                    .allowsHitTesting(false)
            }
    }
}

private struct NodesDrawer: View {
    let snapshot: ClusterSnapshot?
    let palette: AppPalette
    let onSelect: (ClusterNode) -> Void

    private static let tierRank = Dictionary(uniqueKeysWithValues: GPUTier.allCases.enumerated().map {
        ($0.element.rawValue, $0.offset)
    })

    var body: some View {
        let gpuNodes = (snapshot?.nodes ?? []).sorted { lhs, rhs in
            let a = Self.tierRank[lhs.profile] ?? Int.max
            let b = Self.tierRank[rhs.profile] ?? Int.max
            return a == b ? Self.nameAscending(lhs, rhs) : a < b
        }
        let cpuNodes = (snapshot?.cpuNodes ?? []).sorted(by: Self.nameAscending)
        let cores = snapshot?.cpuCoreTotals
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    if gpuNodes.isEmpty { emptyNodes("No GPU nodes reported") }
                    ForEach(gpuNodes, content: nodeRow)
                } header: {
                    sectionHeader("GPU · \(snapshot?.freeGPUs ?? 0)/\(snapshot?.totalGPUs ?? 0) free", color: palette.gpu)
                }
                Section {
                    if cpuNodes.isEmpty { emptyNodes("No CPU nodes reported") }
                    ForEach(cpuNodes, content: nodeRow)
                } header: {
                    sectionHeader("CPU · \(cores.map { "\($0.total - $0.allocated)c" } ?? "—") free", color: palette.cpu)
                }
            }
            .padding(.bottom, 6)
        }
    }

    private static func nameAscending(_ lhs: ClusterNode, _ rhs: ClusterNode) -> Bool {
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private func sectionHeader(_ title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 3, height: 11)
            Text(title).font(.caption.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(palette.surface)
        .overlay(alignment: .bottom) { panelDivider(palette) }
        .accessibilityAddTraits(.isHeader)
    }

    private func nodeRow(_ node: ClusterNode) -> some View {
        let cpu = node.kind == .cpu
        let allocated: Int? = cpu ? node.cpu?.allocated : node.allocatedGPUCount
        let total: Int? = cpu ? node.cpu?.total : node.totalGPUCount
        let value: String
        let fraction: Double?
        if let allocated, let total, total > 0, node.status != .unknown, node.status != .drain {
            value = "\(allocated)/\(total)\(cpu ? "c" : "")"
            fraction = Double(allocated) / Double(total)
        } else {
            value = "—"
            fraction = nil
        }
        return Button { onSelect(node) } label: {
            HStack(spacing: 7) {
                Circle().fill(palette.status(node.status)).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(node.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                HardwareBadge(node: node, palette: palette)
                Spacer(minLength: 8)
                UtilizationBar(fraction: fraction, color: cpu ? palette.cpu : palette.gpu, track: palette.track)
                    .frame(width: 60, height: 4)
                    .accessibilityHidden(true)
                Text(value)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(palette.secondary)
                    .frame(width: 60, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("\(node.stateLabel). Show this node in the diorama.")
        .help("\(node.stateLabel) · \(node.freeInText)")
    }

    private func emptyNodes(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(palette.secondary)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .padding(.horizontal, 12)
    }
}

private struct QueueScopeChips: View {
    let queues: PanelQueues
    @Binding var selection: QueueLaneScope
    let palette: AppPalette

    var body: some View {
        HStack(spacing: 4) {
            ForEach(QueueLaneScope.allCases, id: \.self) { scope in
                let selected = selection == scope
                Button {
                    selection = scope
                } label: {
                    Text("\(scope.title) \(queues[scope].count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(selected ? palette.primary : palette.secondary)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(selected ? scope.color(in: palette).opacity(0.25) : palette.elevated, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Queue scope")
    }
}

private struct QueueDrawer: View {
    let queues: PanelQueues
    @Binding var scope: QueueLaneScope
    let identity: ClusterIdentity
    let queuePublished: Bool
    let palette: AppPalette

    var body: some View {
        let jobs = queues[scope]
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Label("Entrance queue", systemImage: "signpost.right")
                    .font(.caption.weight(.semibold))
                Spacer()
                QueueScopeChips(queues: queues, selection: $scope, palette: palette)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            panelDivider(palette)
            ScrollView {
                if jobs.isEmpty {
                    Text(queuePublished ? "No \(scope.title) jobs waiting" : "Queue not reported")
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                } else {
                    LazyVStack(spacing: 0) {
                        if jobs.contains(where: { identity.isOwn($0.user) }) {
                            ForEach(jobs.filter { identity.isOwn($0.user) }) { job in
                                queueRow(job, isOwn: true)
                            }
                            ForEach(jobs.filter { !identity.isOwn($0.user) }) { job in
                                queueRow(job, isOwn: false)
                            }
                        } else {
                            ForEach(jobs) { job in
                                queueRow(job, isOwn: false)
                            }
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private func queueRow(_ job: PendingJob, isOwn: Bool) -> some View {
        let isStuck = scope == .cpu && Self.stuckReasons.contains(job.reason)
        return HStack(spacing: 6) {
            QueueUserDot(user: job.user, isOwn: isOwn, palette: palette)
            Text(job.user)
                .fontWeight(.semibold)
                .foregroundStyle(isOwn ? palette.own : palette.primary)
                .frame(width: 66, alignment: .leading)
            Text(job.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            JobBadge(gpuRequests: job.gpuRequests, cpus: job.cpus, memoryMB: job.memoryMB, palette: palette)
            HStack(spacing: 3) {
                if isStuck {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(palette.status(.partial))
                        .accessibilityLabel("May be stuck")
                }
                Text(job.reason)
                    .truncationMode(.tail)
                    .foregroundStyle(palette.secondary)
            }
            .font(.caption2)
            .frame(width: 96, alignment: .leading)
            Text(DurationText.compact(job.limitSeconds))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.secondary)
                .frame(width: 50, alignment: .trailing)
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(isOwn ? palette.own.opacity(0.07) : .clear)
        .overlay(alignment: .leading) {
            if isOwn { Rectangle().fill(palette.own).frame(width: 2).accessibilityHidden(true) }
        }
        .accessibilityElement(children: .combine)
        .help(queueJobHelp(job))
    }

    // Neither current source exposes pending age, so Resources alone is not evidence of a stuck job.
    private static let stuckReasons: Set<String> = [
        "ReqNodeNotAvail", "PartitionConfig", "DependencyNeverSatisfied", "PartitionDown",
    ]
}

private struct QueueEntranceLane: View {
    let queues: PanelQueues
    @Binding var scope: QueueLaneScope
    let identity: ClusterIdentity
    let palette: AppPalette
    let isLastKnown: Bool

    var body: some View {
        let jobs = queues[scope]
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Label("Entrance queue", systemImage: "signpost.right")
                if isLastKnown {
                    Label("last known", systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(palette.status(.partial))
                }
                Spacer()
                QueueScopeChips(queues: queues, selection: $scope, palette: palette)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.secondary)

            if jobs.isEmpty {
                Text("No \(scope.title) jobs waiting")
                    .font(.caption2)
                    .foregroundStyle(palette.secondary)
                    .frame(height: 18)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(jobs.prefix(5)) { job in
                            let isOwn = identity.isOwn(job.user)
                            HStack(spacing: 5) {
                                QueueUserDot(user: job.user, isOwn: isOwn, palette: palette)
                                Text(job.user).foregroundStyle(palette.primary)
                                Text(job.reason)
                            }
                            .lineLimit(1)
                            .frame(maxWidth: 160)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(palette.elevated, in: Capsule())
                            .overlay { if isOwn { Capsule().strokeBorder(palette.own, lineWidth: 1) } }
                            .accessibilityElement(children: .combine)
                            .help(queueJobHelp(job))
                        }
                        if jobs.count > 5 {
                            Text("+\(jobs.count - 5) more")
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .frame(height: 18)
                                .background(palette.elevated, in: Capsule())
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(palette.secondary)
                }
                .scrollIndicators(.hidden)
                .frame(height: 18)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(palette.surface)
    }
}

private struct QueueUserDot: View {
    let user: String
    let isOwn: Bool
    let palette: AppPalette

    var body: some View {
        if isOwn {
            Circle().strokeBorder(palette.own, lineWidth: 1).frame(width: 6, height: 6)
                .accessibilityLabel("Your job")
        } else {
            Circle().fill(carColor(for: user)).frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }
}

private func queueJobHelp(_ job: PendingJob) -> String {
    "\(job.name) — \(job.reason) — limit \(DurationText.compact(job.limitSeconds))"
}


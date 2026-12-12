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
    case diorama, nodes, queue, router

    var title: String { rawValue.capitalized }
}

private enum QueueLaneScope: String, CaseIterable {
    case gpu, cpu

    var title: String { rawValue.uppercased() }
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

/// The panel's clock for relative ages: a tick a second while the window is
/// on screen, and none at all while it is hidden or occluded, so a panel
/// nobody can see re-diffs nothing.
struct PanelClock: TimelineSchedule {
    let isRunning: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        isRunning
            ? AnySequence(PeriodicTimelineSchedule(from: startDate, by: 1).entries(from: startDate, mode: mode))
            : AnySequence(CollectionOfOne(startDate))
    }
}

/// Per-second clock leaf. The panel body stays outside this view so the
/// diorama is not re-evaluated on every tick.
private struct PanelClockView<Content: View>: View {
    let isRunning: Bool
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        TimelineView(PanelClock(isRunning: isRunning)) { timeline in
            content(timeline.date)
        }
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
    @AppStorage("preferHubSocket") private var preferHubSocket = true
    @AppStorage("privateSSHMux") private var privateSSHMux = false
    @AppStorage("appTheme") private var appTheme = AppTheme.graphite.rawValue
    @AppStorage("refreshInterval") private var refreshInterval = 60
    @AppStorage("panelViewMode") private var mode = PanelViewMode.diorama
    @AppStorage("queueLaneScope") private var queueScope = QueueLaneScope.gpu
    @AppStorage(ClusterIdentity.preferenceKey) private var clusterUsername = ""
    @AppStorage("dioramaShowsRoute") private var dioramaShowsRoute = true
    private var routerPreferences = RouterQueryPreferences()
    @State private var selectedPlotID: String?
    @State private var focusPlotID: String?
    @State private var resolvedSSHUser: (host: String, user: String?)?
    @State private var routerStore: RouterStore
    @State private var routerRefreshToken = 0
    @State private var isWindowVisible = true

    /// One reading of the hub's router or harness; a change of any field asks again.
    private struct RouterRequest: Hashable {
        let socketPath: String
        var query: RouterQuery?
        let tick: Date?
        let refreshToken: Int
    }

    init(
        store: ClusterStore, themeOverride: AppTheme? = nil, initialSelection: String? = nil,
        routerStore: RouterStore = RouterStore()
    ) {
        self.store = store
        self.themeOverride = themeOverride
        _selectedPlotID = State(initialValue: initialSelection)
        _routerStore = State(initialValue: routerStore)
    }

    private var source: ClusterSource {
        ClusterSourceResolution.source(
            kind: dataSourceKind, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux, hubPath: hubSocketPath
        )
    }

    private var palette: AppPalette { (themeOverride ?? AppTheme(rawValue: appTheme) ?? .graphite).palette }
    private var matchesSource: Bool { store.activeSource == nil || store.activeSource == source }
    /// The socket the Router tab may read: the hub source itself, or the hub an SSH source prefers.
    private var routerSocketPath: String? {
        RefreshConfiguration(
            source: source, enabled: false, interval: refreshInterval,
            hubSocketPath: hubSocketPath, preferHubSocket: preferHubSocket
        ).hubSource?.hubSocketPath
    }

    /// The router is asked only while its answer is on screen: on the Router
    /// tab, or staked out on the diorama. A closed panel asks nothing.
    private var routeRequest: RouterRequest? {
        guard isWindowVisible, let socketPath = routerSocketPath,
              mode == .router || (mode == .diorama && dioramaShowsRoute) else { return nil }
        return RouterRequest(
            socketPath: socketPath, query: routerPreferences.query,
            tick: matchesSource ? store.lastSuccessfulAt : nil, refreshToken: routerRefreshToken
        )
    }

    /// Leases and the board are read for the Router tab's ledger alone.
    private var harnessRequest: RouterRequest? {
        guard isWindowVisible, let socketPath = routerSocketPath, mode == .router else { return nil }
        return RouterRequest(
            socketPath: socketPath, query: nil,
            tick: matchesSource ? store.lastSuccessfulAt : nil, refreshToken: routerRefreshToken
        )
    }

    private var routeLink: CityRouteLink? {
        guard routerSocketPath != nil else { return nil }
        let query = routerStore.routedQuery ?? routerPreferences.query
        let route = routerStore.routing.flatMap {
            CityRoute(race: RouterRace(estimate: $0.estimate, query: query), query: query)
        }
        return CityRouteLink(route: route, isShown: $dioramaShowsRoute, open: { mode = .router })
    }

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
        let ownership = PanelOwnership(snapshot: snapshot, identity: identity)

        VStack(spacing: 0) {
            PanelClockView(isRunning: isWindowVisible) { now in
                let isLastKnown = lastKnown(at: now)
                PanelHeader(
                    snapshot: snapshot, queues: queues, identity: identity,
                    transportBadge: matchesSource ? store.activeTransportBadge : nil,
                    lastSuccessfulAt: matchesSource ? store.lastSuccessfulAt : nil,
                    health: matchesSource && store.errorMessage != nil ? .busy : isLastKnown ? .partial : .idle,
                    ownership: ownership,
                    isLastKnown: isLastKnown, now: now, isRefreshing: store.isRefreshing,
                    palette: palette, onRefresh: refresh
                )
            }
            Hairline(palette: palette)
            PanelClockView(isRunning: isWindowVisible) { now in
                StatusRibbon(entries: ribbons(at: now, isLastKnown: lastKnown(at: now)), palette: palette)
            }

            ZStack(alignment: .bottom) {
                CitySceneView(
                    store: store, palette: palette, isObscured: mode != .diorama,
                    selectedPlotID: $selectedPlotID, focusPlotID: $focusPlotID, identity: identity,
                    routeLink: routeLink
                )
                .id(source)
                .allowsHitTesting(mode == .diorama)
                .accessibilityHidden(mode != .diorama)
                sceneMessage(snapshot: snapshot, palette: palette)
                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if mode != .diorama {
                            DrawerSurface(palette: palette) {
                                switch mode {
                                case .diorama:
                                    EmptyView()
                                case .nodes:
                                    NodesDrawer(snapshot: snapshot, ownership: ownership, palette: palette, onSelect: selectNode)
                                case .queue:
                                    QueueDrawer(
                                        queues: queues, scope: $queueScope, identity: identity,
                                        queuePublished: snapshot?.queuePublished == true || !queues.isEmpty, palette: palette
                                    )
                                case .router:
                                    PanelClockView(isRunning: isWindowVisible) { now in
                                        RouterView(
                                            store: routerStore, socketPath: routerSocketPath,
                                            sourceName: source.displayName, now: now, palette: palette,
                                            onUseHub: { dataSourceKind = ClusterSourceKind.hubSocket.rawValue },
                                            onRetry: refresh
                                        )
                                    }
                                }
                            }
                            .frame(height: proxy.size.height)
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
                PanelClockView(isRunning: isWindowVisible) { now in
                    QueueEntranceLane(
                        queues: queues, scope: $queueScope, identity: identity,
                        palette: palette, isLastKnown: lastKnown(at: now)
                    )
                }
            }
            Hairline(palette: palette)
            PanelFooter(mode: $mode, palette: palette)
        }
        .frame(width: 460, height: 600)
        .background(palette.background)
        .foregroundStyle(palette.primary)
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        .task(id: routeRequest) {
            guard let request = routeRequest, let query = request.query else { return }
            await routerStore.route(query, socketPath: request.socketPath)
        }
        .task(id: harnessRequest) {
            guard let request = harnessRequest else { return }
            await routerStore.refreshHarness(socketPath: request.socketPath)
        }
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
        routerRefreshToken &+= 1
        Task { await store.refresh(source: source) }
    }

    private func selectNode(_ node: ClusterNode) {
        guard let plotID = CityAtlasLayout.firstPlotID(for: node) else { return }
        selectedPlotID = plotID
        focusPlotID = plotID
        mode = .diorama
    }

    private func lastKnown(at now: Date) -> Bool {
        matchesSource && (store.isCachedSnapshot
            || store.refreshState(at: now, staleAfter: staleAfter) == .stale)
    }

    private func ribbons(at now: Date, isLastKnown: Bool) -> [StatusRibbon.Entry] {
        guard matchesSource else { return [] }
        var entries: [StatusRibbon.Entry] = []
        if let error = store.errorMessage {
            let failureAge = store.lastErrorAt.map {
                " · \(AppShellTimestampLabel.failurePrefix)\(AppShellTimestampLabel.age(from: $0, to: now)) ago"
            } ?? ""
            entries.append(.init(text: error, detail: error + failureAge, status: .busy))
        }
        if let fallback = store.statusPageFallbackMessage {
            entries.append(.init(text: fallback, detail: fallback, status: .partial))
        }
        if let text = store.snapshot.partialSnapshotRibbonText {
            entries.append(.init(text: text, detail: text, status: .partial))
        }
        if isLastKnown {
            let text = store.isCachedSnapshot ? "Cached snapshot · last known" : "Last known · data may be outdated"
            let updated = store.lastSuccessfulAt.map {
                " · \(AppShellTimestampLabel.successPrefix)\(AppShellTimestampLabel.age(from: $0, to: now)) ago"
            } ?? ""
            entries.append(.init(text: text, detail: text + updated, status: .partial))
        }
        return entries
    }

    @ViewBuilder
    private func sceneMessage(snapshot: ClusterSnapshot?, palette: AppPalette) -> some View {
        if let snapshot {
            if snapshot.nodes.isEmpty, snapshot.cpuNodes.isEmpty {
                VStack(spacing: 8) {
                    Text(store.errorMessage == nil ? "No nodes reported" : "Couldn't survey the province")
                        .font(palette.display(17))
                    Text(store.errorMessage ?? "No cluster nodes were reported via \(source.displayName).")
                        .font(palette.text(12))
                        .foregroundStyle(palette.secondary)
                        .lineLimit(3)
                    Button(store.isRefreshing ? "Retrying…" : "Retry", action: refresh)
                        .font(palette.text(12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 26)
                        .buttonStyle(AtlasButtonStyle(palette: palette))
                        .disabled(store.isRefreshing)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("Surveying the province via \(source.displayName)")
                    .font(palette.text(12))
                    .foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        }
    }
}

let panelInset: CGFloat = 14

/// Own-job presence is known even when scheduler requests don't give a
/// defensible per-node share. In that case keep the word, not a guessed fill.
private struct PanelOwnership {
    var nodes: [String: Int] = [:]
    var gpu = 0
    var cpu = 0

    init(snapshot: ClusterSnapshot?, identity: ClusterIdentity) {
        guard let snapshot else { return }
        for node in snapshot.nodes { add(node, identity: identity) }
        for node in snapshot.cpuNodes { add(node, identity: identity) }
    }

    private mutating func add(_ node: ClusterNode, identity: ClusterIdentity) {
        var requested = 0
        var hasOwnJob = false
        let isCPU = node.kind == .cpu
        for job in node.jobs where identity.isOwn(job.user) {
            hasOwnJob = true
            // Core counts on multinode jobs are job-wide; squeue GRES is per node.
            if isCPU, job.nodeList != node.name { continue }
            let count = isCPU ? job.cpus : job.requestedGPUCount
            if let count, count > 0 {
                let (sum, overflow) = requested.addingReportingOverflow(count)
                requested = overflow ? Int.max : sum
            }
        }
        guard hasOwnJob else { return }
        let allocated = isCPU ? node.cpu?.allocated ?? 0 : node.allocatedGPUCount
        let attributed = min(requested, allocated)
        nodes[node.name] = attributed
        if isCPU { cpu += attributed } else { gpu += attributed }
    }
}

struct AtlasButtonStyle: ButtonStyle {
    let palette: AppPalette

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, palette: palette)
    }

    private struct Face<Label: View>: View {
        let label: Label
        let pressed: Bool
        let palette: AppPalette

        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            label
                .background {
                    if enabled && (hovered || pressed) {
                        RoundedRectangle(cornerRadius: 4).fill(palette.elevated)
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

private struct PanelHeader: View {
    let snapshot: ClusterSnapshot?
    let queues: PanelQueues
    let identity: ClusterIdentity
    let transportBadge: String?
    let lastSuccessfulAt: Date?
    let health: NodeStatus
    let ownership: PanelOwnership
    let isLastKnown: Bool
    let now: Date
    let isRefreshing: Bool
    let palette: AppPalette
    let onRefresh: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Colby cluster")
                    .font(palette.display(17))
                    .accessibilityLabel("Colby Cluster")
                Spacer(minLength: 10)
                if let transportBadge {
                    transport(transportBadge)
                }
                Button(action: onRefresh) {
                    Group {
                        if isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .regular))
                        }
                    }
                    .foregroundStyle(palette.secondary)
                    .frame(width: 28, height: 28)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .disabled(isRefreshing)
                .accessibilityLabel(isRefreshing ? "Refreshing cluster state" : "Refresh cluster state")
                .help("Refresh cluster state")
            }
            .padding(.leading, panelInset)
            .padding(.trailing, panelInset - 5)
            .frame(height: 37)

            Hairline(palette: palette)
                .padding(.horizontal, panelInset)

            HStack(spacing: 0) {
                gpuColumn
                Hairline(palette: palette, vertical: true).frame(height: 36)
                cpuColumn
                Hairline(palette: palette, vertical: true).frame(height: 36)
                queueColumn
            }
            .frame(height: 49)
        }
        .background(palette.surface)
    }

    private func transport(_ badge: String) -> some View {
        let age = lastSuccessfulAt.map {
            (isLastKnown ? "last known " : "") + AppShellTimestampLabel.age(from: $0, to: now)
        }
        let title = badge == "Hub Live" ? "Hub · live" : badge
        return HStack(spacing: 6) {
            PlotMark(color: palette.status(health))
            Text(age.map { "\(title) · \($0)" } ?? title)
                .font(palette.text(11))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
        }
        .accessibilityLabel(age.map { "\(badge) · \($0)" } ?? badge)
    }

    private var gpuColumn: some View {
        let total = snapshot?.totalGPUs ?? 0
        let free = snapshot?.freeGPUs
        let unknown = snapshot?.unknownGPUs ?? 0
        let fraction = total > 0 ? Double(snapshot?.busyCount ?? 0) / Double(total) : 0
        return SummaryColumn(
            title: "GPUs free", figure: free?.formatted(), secondary: free.map { _ in "/\(total.formatted())" },
            accessibility: free.map { "GPU, \($0) free / \(total)" + (unknown > 0 ? ", \(unknown) unknown" : "") } ?? "GPU, not reported",
            helpText: gpuHelp, palette: palette
        ) {
            MeterBar(fraction: fraction, tint: palette.gpu, track: palette.track,
                     ownFraction: total > 0 ? Double(ownership.gpu) / Double(total) : 0, ownTint: palette.own)
                .overlay(alignment: .trailing) {
                    if total > 0, unknown > 0 {
                        unknownCapacity(fraction: Double(unknown) / Double(total))
                    }
                }
        }
    }

    private func unknownCapacity(fraction: Double) -> some View {
        GeometryReader { proxy in
            Canvas { context, size in
                var stripes = Path()
                for x in stride(from: -size.height, to: size.width, by: 4) {
                    stripes.move(to: CGPoint(x: x, y: size.height))
                    stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                }
                context.stroke(stripes, with: .color(palette.status(.unknown)), lineWidth: 1)
            }
            .frame(width: proxy.size.width * min(1, fraction))
            .clipped()
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityHidden(true)
    }

    private var cpuColumn: some View {
        let cores = snapshot?.cpuCoreTotals
        let total = cores?.total ?? 0
        let free = cores.map { $0.total - $0.allocated }
        return SummaryColumn(
            title: "Cores free", figure: free?.formatted(), secondary: cores.map { _ in "/\(total.formatted())" },
            accessibility: free.map { "CPU, \($0.formatted()) cores free of \(total.formatted())" } ?? "CPU, not reported",
            helpText: cpuHelp, palette: palette
        ) {
            MeterBar(fraction: total > 0 ? Double(cores?.allocated ?? 0) / Double(total) : 0,
                     tint: palette.cpu, track: palette.track,
                     ownFraction: total > 0 ? Double(ownership.cpu) / Double(total) : 0, ownTint: palette.own)
        }
    }

    private var queueColumn: some View {
        let published = snapshot?.queuePublished == true || !queues.isEmpty
        let hasOwnJob = queues.hasOwnJob(identity)
        let gpuCount = queues.gpu.count
        let cpuCount = queues.cpu.count
        return SummaryColumn(
            title: "Waiting", figure: published ? (gpuCount + cpuCount).formatted() : nil,
            secondary: published ? "\(gpuCount) gpu · \(cpuCount) cpu" : "Not reported",
            highlight: hasOwnJob,
            accessibility: (published ? "Queue, \(gpuCount) GPU and \(cpuCount) CPU jobs waiting" : "Queue not reported")
                + (hasOwnJob ? ". You have a job waiting" : ""),
            helpText: queueHelp, palette: palette
        ) {
            Color.clear.frame(height: 3).accessibilityHidden(true)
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

private struct SummaryColumn<Detail: View>: View {
    let title: String
    let figure: String?
    let secondary: String?
    var highlight = false
    let accessibility: String
    let helpText: String
    let palette: AppPalette
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MicroLabel(title, palette: palette)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(figure ?? "—")
                    .font(palette.display(21))
                    .foregroundStyle(highlight ? palette.own : figure == nil ? palette.secondary : palette.primary)
                    .layoutPriority(1)
                if let secondary {
                    Text(secondary)
                        .font(palette.text(12))
                        .foregroundStyle(palette.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.88)
            detail()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, panelInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
        .help(helpText)
    }
}

private struct StatusRibbon: View {
    struct Entry {
        let text: String
        let detail: String
        let status: NodeStatus
    }

    let entries: [Entry]
    let palette: AppPalette

    var body: some View {
        if let entry = entries.first {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    PlotMark(color: palette.status(entry.status))
                    Text(entry.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if entries.count > 1 {
                        Text("+\(entries.count - 1) more")
                            .foregroundStyle(palette.secondary)
                            .fixedSize()
                            .accessibilityLabel("\(entries.count - 1) more status messages")
                    }
                }
                .font(palette.text(11.5))
                .padding(.horizontal, panelInset)
                .frame(height: 25)
                Hairline(palette: palette)
            }
            .background(palette.elevated)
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
                Image(systemName: "gear").frame(width: 28, height: 28)
            }
            .buttonStyle(AtlasButtonStyle(palette: palette))
            .accessibilityLabel("Settings")
            .help("Settings")
            Spacer()
            ViewModePicker(mode: $mode, palette: palette)
            Spacer()
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power").frame(width: 28, height: 28)
            }
            .buttonStyle(AtlasButtonStyle(palette: palette))
            .accessibilityLabel("Quit Colby GPU Cluster")
            .help("Quit Colby GPU Cluster")
        }
        .font(.system(size: 13, weight: .regular))
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, panelInset - 5)
        .frame(height: 36)
        .background(palette.surface)
    }
}

private struct ViewModePicker: View {
    @Binding var mode: PanelViewMode
    let palette: AppPalette

    var body: some View {
        HStack(spacing: 12) {
            ForEach(PanelViewMode.allCases, id: \.self) { segment in
                let selected = mode == segment
                Button {
                    mode = segment
                } label: {
                    Text(segment.title)
                        .font(palette.text(12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.primary : palette.secondary)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Rectangle().fill(palette.primary).frame(height: 1.5)
                                    .offset(y: 2)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Panel view")
    }
}

private struct DrawerSurface<Content: View>: View {
    let palette: AppPalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Hairline(palette: palette)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.surface)
    }
}

private struct NodesDrawer: View {
    let snapshot: ClusterSnapshot?
    let ownership: PanelOwnership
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
                    sectionHeader("GPU nodes", counts: "\(snapshot?.freeGPUs ?? 0) of \(snapshot?.totalGPUs ?? 0) free")
                }
                Section {
                    if cpuNodes.isEmpty { emptyNodes("No CPU nodes reported") }
                    ForEach(cpuNodes, content: nodeRow)
                } header: {
                    sectionHeader("CPU nodes", counts: cores.map {
                        "\(($0.total - $0.allocated).formatted()) of \($0.total.formatted()) cores free"
                    } ?? "— cores free")
                }
            }
            .padding(.bottom, 6)
        }
    }

    private static func nameAscending(_ lhs: ClusterNode, _ rhs: ClusterNode) -> Bool {
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private func sectionHeader(_ title: String, counts: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                MicroLabel(title, palette: palette)
                Spacer(minLength: 8)
                Text(counts).font(palette.text(11)).foregroundStyle(palette.secondary)
            }
            .frame(height: 29)
            Hairline(palette: palette)
        }
        .padding(.horizontal, panelInset)
        .background(palette.surface)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func nodeRow(_ node: ClusterNode) -> some View {
        let cpu = node.kind == .cpu
        let allocated: Int? = cpu ? node.cpu?.allocated : node.allocatedGPUCount
        let total: Int? = cpu ? node.cpu?.total : node.totalGPUCount
        let status: NodeStatus = !cpu && node.status != .drain && node.unknownGPUCount > 0
            && node.unknownGPUCount == total ? .unknown : node.status
        let available = status != .unknown && status != .drain
        let attributed = ownership.nodes[node.name]
        let fraction: Double?
        let value: String
        if let allocated, let total, total > 0, available {
            value = "\(allocated)/\(total)\(cpu ? "c" : "")"
            fraction = Double(allocated) / Double(total)
        } else {
            value = "—"
            fraction = nil
        }
        return Button { onSelect(node) } label: {
            HStack(spacing: 8) {
                PlotMark(color: palette.status(status))
                Text(node.name)
                    .font(palette.text(13, weight: .semibold))
                    .frame(width: 43, alignment: .leading)
                Text(InspectorText.hardware(node))
                    .font(palette.text(12))
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(attributed != nil ? "you" : "")
                    .font(palette.text(11, weight: .medium))
                    .foregroundStyle(palette.own)
                    .frame(width: 24, alignment: .trailing)
                    .accessibilityHidden(attributed == nil)
                Group {
                    if available {
                        MeterBar(fraction: fraction ?? 0, tint: cpu ? palette.cpu : palette.gpu, track: palette.track,
                                 ownFraction: fraction != nil ? Double(attributed ?? 0) / Double(total ?? 1) : 0,
                                 ownTint: palette.own)
                    } else {
                        Text(status == .drain ? "Draining" : "Unknown")
                            .font(palette.text(11))
                            .foregroundStyle(palette.status(status))
                    }
                }
                .frame(width: 110, alignment: .leading)
                Text(value)
                    .font(palette.text(12))
                    .foregroundStyle(palette.secondary)
                    .frame(width: 64, alignment: .trailing)
            }
            .lineLimit(1)
            .opacity(available ? 1 : 0.6)
            .padding(.horizontal, panelInset)
            .frame(height: 30)
        }
        .buttonStyle(AtlasButtonStyle(palette: palette))
        .accessibilityHint("\(node.stateLabel). Show this node in the diorama.")
        .help("\(node.stateLabel) · \(node.freeInText)")
    }

    private func emptyNodes(_ text: String) -> some View {
        Text(text)
            .font(palette.text(12))
            .foregroundStyle(palette.secondary)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .padding(.horizontal, panelInset)
    }
}

private struct QueueScopePicker: View {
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
                        .font(palette.text(11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? palette.primary : palette.tertiary)
                        .padding(.horizontal, 4)
                        .frame(height: 26)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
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
            HStack(spacing: 10) {
                MicroLabel("Waiting", palette: palette)
                QueueScopePicker(queues: queues, selection: $scope, palette: palette)
                Spacer(minLength: 8)
                if queuePublished {
                    Text("\(jobs.count.formatted()) \(jobs.count == 1 ? "job" : "jobs")")
                        .font(palette.text(11))
                        .foregroundStyle(palette.secondary)
                }
            }
            .padding(.horizontal, panelInset)
            .frame(height: 34)
            Hairline(palette: palette).padding(.horizontal, panelInset)

            if jobs.isEmpty {
                Text(queuePublished ? "No \(scope.title) jobs waiting." : "Queue not reported.")
                    .font(palette.text(12))
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let own = jobs.filter { identity.isOwn($0.user) }
                    let peers = own.isEmpty ? jobs : jobs.filter { !identity.isOwn($0.user) }
                    LazyVStack(spacing: 0) {
                        ForEach(own) { job in queueRow(job, isOwn: true) }
                        if !own.isEmpty, !peers.isEmpty {
                            Hairline(palette: palette).padding(.horizontal, panelInset)
                        }
                        ForEach(peers) { job in queueRow(job, isOwn: false) }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func queueRow(_ job: PendingJob, isOwn: Bool) -> some View {
        let request = InspectorText.job(gpuRequests: job.gpuRequests, cpus: job.cpus, memoryMB: job.memoryMB)
        let isStuck = scope == .cpu && Self.stuckReasons.contains(job.reason)
        return HStack(spacing: 8) {
            Text(job.user)
                .font(palette.text(13, weight: isOwn ? .semibold : .medium))
                .foregroundStyle(isOwn ? palette.own : palette.primary)
                .frame(width: 90, alignment: .leading)
                .accessibilityLabel(isOwn ? "\(job.user), your job" : job.user)
            Text(job.name)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(request ?? "")
                .frame(width: 75, alignment: .trailing)
            Text(queueReason(job.reason))
                .font(palette.text(11))
                .minimumScaleFactor(0.88)
                .frame(width: 96, alignment: .leading)
                .accessibilityLabel(isStuck ? "May be stuck: \(job.reason)" : job.reason)
            Text(InspectorText.spacedDuration(DurationText.compact(job.limitSeconds)))
                .minimumScaleFactor(0.7)
                .frame(width: 44, alignment: .trailing)
        }
        .font(palette.text(12))
        .foregroundStyle(palette.secondary)
        .lineLimit(1)
        .padding(.horizontal, panelInset)
        .frame(height: 28)
        .overlay(alignment: .leading) {
            if isOwn { Rectangle().fill(palette.own).frame(width: 2).accessibilityHidden(true) }
        }
        .accessibilityElement(children: .combine)
        .help(queueJobHelp(job) + (isStuck ? " · May be stuck" : ""))
    }

    // Resources alone is not evidence of a stuck job; no source exposes pending age.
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
        VStack(alignment: .leading, spacing: 0) {
            Hairline(palette: palette)
            HStack(spacing: 7) {
                MicroLabel("Waiting", palette: palette)
                if isLastKnown {
                    Text("last known")
                        .font(palette.text(11))
                        .foregroundStyle(palette.secondary)
                }
                Spacer(minLength: 8)
                QueueScopePicker(queues: queues, selection: $scope, palette: palette)
            }
            .padding(.leading, panelInset)
            .padding(.trailing, panelInset - 4)

            if jobs.isEmpty {
                Text("No \(scope.title) jobs waiting")
                    .font(palette.text(11))
                    .foregroundStyle(palette.secondary)
                    .padding(.horizontal, panelInset)
                    .frame(height: 19)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(jobs) { job in
                            if job.id != jobs.first?.id {
                                Hairline(palette: palette, vertical: true).frame(height: 11)
                            }
                            laneEntry(job)
                        }
                    }
                    .padding(.horizontal, panelInset)
                }
                .scrollIndicators(.hidden)
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 10)
                    }
                }
                .frame(height: 19)
            }
        }
        .background(palette.surface)
    }

    private func laneEntry(_ job: PendingJob) -> some View {
        let isOwn = identity.isOwn(job.user)
        return HStack(spacing: 5) {
            if isOwn { PlotMark(color: palette.own, hollow: true) }
            Text(job.user)
                .fontWeight(isOwn ? .semibold : .medium)
                .foregroundStyle(isOwn ? palette.own : palette.primary)
                .accessibilityLabel(isOwn ? "Your job, \(job.user)" : job.user)
            Text(job.name).foregroundStyle(palette.secondary)
            Text(queueReason(job.reason))
                .foregroundStyle(palette.tertiary)
                .accessibilityLabel(job.reason)
        }
        .font(palette.text(11))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .help(queueJobHelp(job))
    }
}

private func queueReason(_ reason: String) -> String {
    switch reason {
    case "ReqNodeNotAvail": "Node unavailable"
    case "PartitionConfig": "Partition config"
    case "PartitionDown": "Partition down"
    case "DependencyNeverSatisfied": "Unmet dependency"
    default: reason
    }
}

private func queueJobHelp(_ job: PendingJob) -> String {
    "\(job.name) — \(job.reason) — limit \(DurationText.compact(job.limitSeconds))"
}


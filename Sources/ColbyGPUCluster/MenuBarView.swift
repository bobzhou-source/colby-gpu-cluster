import SwiftUI
import AppKit

/// Atlas inks, shared by the panel, the Router and the diorama overlays.
enum AppTheme: String, CaseIterable, Identifiable {
    case system, graphite, blueprint, terminal

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    private static let paper = Inks(
        background: 0xF4EFE4, surface: 0xFAF7EF, elevated: 0xEAE3D3, rule: 0x23222B,
        primary: 0x23222B, secondary: 0x6A665D, tertiary: 0x9A958A,
        amber: 0xA9650B, gpu: 0x3F5878, cpu: 0xA8614A,
        idle: 0x3F7560, partial: 0xB07C17, busy: 0xBF4A32, drain: 0x776F96, unknown: 0x8E897E,
        divider: 0.13, track: 0.10
    )
    private static let soot = Inks(
        background: 0x1D1C1B, surface: 0x262523, elevated: 0x31302D, rule: 0xEFEADF,
        primary: 0xEFEADF, secondary: 0xA8A398, tertiary: 0x77736B,
        amber: 0xE9B44C, gpu: 0x8FA6C4, cpu: 0xC98A72,
        idle: 0x74AD94, partial: 0xD9A441, busy: 0xD8705A, drain: 0x9C95B8, unknown: 0x8A867E,
        divider: 0.11, track: 0.10
    )
    private static let cyanotype = Inks(
        background: 0x14263F, surface: 0x1A2F4C, elevated: 0x223A5A, rule: 0xDCE8F2,
        primary: 0xE8EFF5, secondary: 0x9DB2C7, tertiary: 0x6F87A0,
        amber: 0xF2C879, gpu: 0xBFD4E8, cpu: 0xE0A990,
        idle: 0x86C5B0, partial: 0xE3BE6A, busy: 0xE58F78, drain: 0xA9A6CF, unknown: 0x8296AB,
        divider: 0.16, track: 0.12
    )
    private static let phosphor = Inks(
        background: 0x0F130F, surface: 0x151A14, elevated: 0x1D241B, rule: 0xC9E3B8,
        primary: 0xD3E8C4, secondary: 0x8FA583, tertiary: 0x62755A,
        amber: 0xE8B04A, gpu: 0xA9D18E, cpu: 0x7FB5A6,
        idle: 0x8CCB7A, partial: 0xD9B352, busy: 0xE0785C, drain: 0x8E9A8A, unknown: 0x6F7C69,
        divider: 0.14, track: 0.12
    )

    private struct Inks {
        let background, surface, elevated, rule: UInt32
        let primary, secondary, tertiary, amber, gpu, cpu: UInt32
        let idle, partial, busy, drain, unknown: UInt32
        let divider, track: Double

        func palette(light: Self? = nil, mono: Bool = false) -> AppPalette {
            func color(_ key: KeyPath<Self, UInt32>, opacity: KeyPath<Self, Double>? = nil, alpha: Double = 1) -> Color {
                let darkAlpha = opacity.map { self[keyPath: $0] } ?? alpha
                guard let light else { return Color(hex: self[keyPath: key], alpha: darkAlpha) }
                return .adaptive(light: light[keyPath: key], dark: self[keyPath: key],
                                 lightAlpha: opacity.map { light[keyPath: $0] } ?? alpha, darkAlpha: darkAlpha)
            }
            return AppPalette(
                background: color(\.background), surface: color(\.surface), elevated: color(\.elevated),
                divider: color(\.rule, opacity: \.divider), primary: color(\.primary), secondary: color(\.secondary),
                tertiary: color(\.tertiary), accent: color(\.amber), gpu: color(\.gpu), cpu: color(\.cpu),
                track: color(\.rule, opacity: \.track), sceneChip: color(\.surface, alpha: 0.94),
                statusTones: .init(idle: color(\.idle), partial: color(\.partial), busy: color(\.busy),
                                   drain: color(\.drain), unknown: color(\.unknown)),
                displayDesign: mono ? .monospaced : .serif, textDesign: mono ? .monospaced : .default
            )
        }
    }

    private static let systemPalette = soot.palette(light: paper)
    private static let graphitePalette = soot.palette()
    private static let blueprintPalette = cyanotype.palette()
    private static let terminalPalette = phosphor.palette(mono: true)

    var palette: AppPalette {
        switch self {
        case .system: Self.systemPalette
        case .graphite: Self.graphitePalette
        case .blueprint: Self.blueprintPalette
        case .terminal: Self.terminalPalette
        }
    }
}

struct StatusTones {
    let idle, partial, busy, drain, unknown: Color
}

struct AppPalette {
    let background, surface, elevated, divider: Color
    let primary, secondary, tertiary, accent, gpu, cpu, track, sceneChip: Color
    let statusTones: StatusTones
    let displayDesign, textDesign: Font.Design

    var own: Color { accent }
    var sceneForeground: Color { primary }

    func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: displayDesign).monospacedDigit()
    }

    func text(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: textDesign).monospacedDigit()
    }

    func status(_ status: NodeStatus) -> Color {
        switch status {
        case .idle: statusTones.idle
        case .partial: statusTones.partial
        case .busy: statusTones.busy
        case .drain: statusTones.drain
        case .unknown: statusTones.unknown
        }
    }

    func caption(_ title: String, size: CGFloat = 11, tint: Color? = nil) -> Text {
        Text(title).font(text(size)).foregroundStyle(tint ?? secondary)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(nsColor: Self.rgb(hex, alpha: alpha))
    }

    private static func rgb(_ hex: UInt32, alpha: Double) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func adaptive(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

struct MicroLabel: View {
    let text: String
    let palette: AppPalette
    var color: Color?

    init(_ text: String, palette: AppPalette, color: Color? = nil) {
        self.text = text
        self.palette = palette
        self.color = color
    }

    var body: some View {
        Text(text.uppercased()).font(palette.text(9.5, weight: .semibold)).tracking(0.8)
            .foregroundStyle(color ?? palette.tertiary).lineLimit(1)
    }
}

struct Hairline: View {
    let palette: AppPalette
    var vertical = false

    var body: some View {
        Rectangle().fill(palette.divider).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

struct MeterBar: View {
    let fraction: Double
    let tint: Color
    let track: Color
    var ownFraction: Double = 0
    var ownTint: Color = .clear
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            let used = min(max(fraction, 0), 1)
            let own = min(max(ownFraction, 0), used)
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle().fill(tint).frame(width: proxy.size.width * used)
                if own > 0 { Rectangle().fill(ownTint).frame(width: proxy.size.width * own) }
            }
        }
        .frame(height: height).clipShape(.rect(cornerRadius: height / 2)).accessibilityHidden(true)
    }
}

func drawAtlasLine(_ context: GraphicsContext, from: CGPoint, to: CGPoint, ink: Color, width: CGFloat, dash: [CGFloat] = []) {
    var path = Path()
    path.move(to: from)
    path.addLine(to: to)
    context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: width, dash: dash))
}

func drawAtlasHatch(_ context: GraphicsContext, in band: CGRect, step: CGFloat, ink: Color, lineWidth: CGFloat, crossed: Bool = false) {
    var clipped = context
    clipped.clip(to: Path(band))
    var strokes = Path()
    for x in stride(from: band.minX - band.height, to: band.maxX, by: step) {
        strokes.move(to: CGPoint(x: x, y: band.maxY))
        strokes.addLine(to: CGPoint(x: x + band.height, y: band.minY))
        if crossed {
            strokes.move(to: CGPoint(x: x, y: band.minY))
            strokes.addLine(to: CGPoint(x: x + band.height, y: band.maxY))
        }
    }
    clipped.stroke(strokes, with: .color(ink), lineWidth: lineWidth)
}

struct PlotMark: View {
    let color: Color
    var size: CGFloat = 6
    var hollow = false

    var body: some View {
        let mark = RoundedRectangle(cornerRadius: 1.5)
        Group {
            if hollow { mark.strokeBorder(color, lineWidth: 1.2) } else { mark.fill(color) }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

// MARK: - Menu-bar panel

let panelInset: CGFloat = 14

enum AppShellTimestampLabel {
    static let failurePrefix = "Failed "
    static let successPrefix = "Last updated "
}

@MainActor
struct MenuBarStatusPresentation: Equatable {
    let text: String
    let symbolName: String
    let accessibilityLabel: String

    private static let checkingText = "Checking GPU availability"
    static let checking = Self(text: "—", symbolName: "building.2.fill", accessibilityLabel: checkingText)

    private init(text: String, symbolName: String, accessibilityLabel: String) {
        self.text = text
        self.symbolName = symbolName
        self.accessibilityLabel = accessibilityLabel
    }

    init(store: ClusterStore, now: Date = .now) {
        let hasCounts = store.hasLoaded && !store.snapshot.nodes.isEmpty
        text = hasCounts ? store.snapshot.menuBarAvailabilityText : "—"
        let label: String
        if let error = store.errorMessage {
            symbolName = "exclamationmark.triangle"
            label = "GPU availability \(hasCounts ? "may be outdated" : "unavailable"): \(error)"
        } else if hasCounts, store.refreshState(at: now) == .stale {
            symbolName = "clock.arrow.circlepath"
            label = "Last known GPU availability: \(text)"
        } else {
            symbolName = "building.2.fill"
            label = hasCounts ? text : Self.checkingText
        }
        accessibilityLabel = store.statusPageFallbackMessage.map { "\(label) · \($0)" } ?? label
    }
}

struct MenuBarStatusLabel: View {
    let store: ClusterStore

    var body: some View {
        let status = store.menuBarStatus
        HStack(spacing: 4) {
            Image(systemName: status.symbolName)
            Text(status.text).monospacedDigit()
        }
        .accessibilityLabel(status.accessibilityLabel)
    }
}

enum PanelViewMode: String, CaseIterable {
    case diorama, nodes, queue, router
    var title: String { rawValue.capitalized }
}

enum QueueLaneScope: String, CaseIterable {
    case gpu, cpu
    var title: String { rawValue.uppercased() }
}

/// Closed panels neither tick nor observe refreshed snapshots.
struct PanelClock: TimelineSchedule {
    let isRunning: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        isRunning
            ? AnySequence(PeriodicTimelineSchedule(from: startDate, by: 1).entries(from: startDate, mode: mode))
            : AnySequence(CollectionOfOne(startDate))
    }
}

private struct PanelClockView<Content: View>: View {
    let isRunning: Bool
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        TimelineView(PanelClock(isRunning: isRunning)) { content($0.date) }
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
            label.background(enabled && (hovered || pressed) ? palette.elevated : .clear, in: .rect(cornerRadius: 4))
                .contentShape(Rectangle()).onHover { hovered = $0 }
        }
    }
}

struct AtlasCopyButton<Label: View>: View {
    let command: String
    let accessibilityTitle: String
    let palette: AppPalette
    @ViewBuilder let label: (Bool) -> Label
    @State private var copiedAt: Date? = nil

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copiedAt = .now
        } label: {
            label(copiedAt != nil)
        }
        .buttonStyle(AtlasButtonStyle(palette: palette))
        .accessibilityLabel(copiedAt == nil ? accessibilityTitle : "Copied")
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copiedAt = nil
        }
    }
}

private struct PanelSegments<Value: Hashable>: View {
    let values: [Value]
    @Binding var selection: Value
    let palette: AppPalette
    let label: String
    var underline = false
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: underline ? 12 : 4) {
            ForEach(values, id: \.self) { value in
                let selected = selection == value
                Button { selection = value } label: {
                    Text(title(value)).font(palette.text(underline ? 12.5 : 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.primary : underline ? palette.secondary : palette.tertiary)
                        .overlay(alignment: .bottom) {
                            if selected, underline {
                                Rectangle().fill(palette.primary).frame(height: 1.5).offset(y: 2).accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, underline ? 8 : 4).frame(height: underline ? 28 : 26)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

struct MenuBarPanel: View {
    let store: ClusterStore
    private let themeOverride: AppTheme?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var preferences: AppPreferences
    @State private var selectedPlotID: String?
    @State private var focusPlotID: String?
    @State private var resolvedSSHUser: (host: String, user: String?)?
    @State private var routerStore: RouterStore
    @State private var routerRefreshCycle = RouterRefreshCycle()
    @State private var openRouter: OpenCityRouter
    @State private var visible = false

    private struct RouterRequest: Hashable {
        let path: String
        let query: RouterQuery?
        let observedAt: Date?
        let revision: Int
    }

    init(store: ClusterStore, themeOverride: AppTheme? = nil, initialSelection: String? = nil,
         routerStore: RouterStore = RouterStore()) {
        self.store = store
        self.themeOverride = themeOverride
        let preferences = store.preferences
        self.preferences = preferences
        _selectedPlotID = State(initialValue: initialSelection)
        _routerStore = State(initialValue: routerStore)
        _openRouter = State(initialValue: OpenCityRouter { preferences.mode = .router })
    }

    private var source: ClusterSource { preferences.source }
    private var mode: PanelViewMode { preferences.mode }
    private var palette: AppPalette { (themeOverride ?? preferences.appTheme).palette }
    private var showsDiorama: Bool { mode == .diorama }
    private var canShowData: Bool { visible && (store.activeSource == nil || store.activeSource == source) }
    private var socket: String? { preferences.refreshConfiguration.hubSource?.hubSocketPath }

    private func request(query: RouterQuery? = nil) -> RouterRequest? {
        guard visible, (mode == .router || showsDiorama), let path = socket,
              let revision = routerRefreshCycle.readyRevision else { return nil }
        if query != nil, showsDiorama, !preferences.dioramaShowsRoute { return nil }
        return .init(path: path, query: query, observedAt: canShowData ? store.lastSuccessfulAt : nil, revision: revision)
    }

    private var cityRoute: CityRoute? {
        guard visible, showsDiorama, preferences.dioramaShowsRoute, let socket, routerStore.answersFrom(socket),
              let estimate = routerStore.routing?.estimate, let query = routerStore.routedQuery else { return nil }
        return CityRoute(race: RouterRace(estimate: estimate, query: query), query: query)
    }

    var body: some View {
        let snapshot = canShowData && store.hasLoaded ? store.snapshot : nil
        let queues = PanelQueues(snapshot: snapshot)
        let host = ClusterIdentity.trimmed(preferences.sshHost)
        let user = preferences.clusterUsername
        let lookupHost = visible && ClusterIdentity.trimmed(user).isEmpty ? host : ""
        let identity = ClusterIdentity(clusterUsername: user, sshHost: host,
                                       resolvedSSHUser: resolvedSSHUser?.host == host ? resolvedSSHUser?.user : nil)
        let ownership = PanelOwnership(snapshot: snapshot, identity: identity)
        let route = request(query: preferences.routerQuery)
        let harness = request()

        VStack(spacing: 0) {
            PanelClockView(isRunning: visible) { now in
                VStack(spacing: 0) {
                    PanelHeader(snapshot: snapshot, queues: queues, ownership: ownership, identity: identity,
                                palette: palette, badge: transport(at: now), health: health(at: now),
                                refreshing: visible && store.isRefreshing, onRefresh: refresh)
                    Hairline(palette: palette)
                    ribbons(at: now)
                }
            }
            ZStack(alignment: .bottom) {
                CitySceneView(store: store, palette: palette, isObscured: !showsDiorama,
                              selectedPlotID: $selectedPlotID, focusPlotID: $focusPlotID, identity: identity,
                              route: cityRoute, canRoute: socket != nil, routerStore: routerStore, routerSocketPath: socket)
                    .environment(\.cityWindowVisible, visible).environment(\.openCityRouter, openRouter)
                    .id(source).allowsHitTesting(showsDiorama).accessibilityHidden(!showsDiorama)
                if showsDiorama { sceneMessage(snapshot: snapshot) }
                ZStack {
                    if !showsDiorama {
                        VStack(spacing: 0) {
                            Hairline(palette: palette)
                            drawer(snapshot: snapshot, queues: queues, ownership: ownership, identity: identity)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .background(palette.surface)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }
                .animation(.easeOut(duration: 0.22), value: showsDiorama)
                .allowsHitTesting(!showsDiorama).accessibilityHidden(showsDiorama)
            }
            .frame(minHeight: 360, maxHeight: .infinity).clipped()
            if showsDiorama, !queues.isEmpty {
                PanelClockView(isRunning: visible) { now in
                    QueuePanel(queues: queues, scope: $preferences.queueScope, identity: identity, palette: palette,
                               entrance: true, lastKnown: isStale(at: now))
                }
            }
            Hairline(palette: palette)
            footer
        }
        .frame(width: 460, height: 600).background(palette.background).foregroundStyle(palette.primary)
        .background(WindowVisibilityReader(isVisible: $visible))
        .task(id: route) {
            guard let route, let query = route.query else { return }
            await routerStore.route(query, socketPath: route.path)
        }
        .task(id: harness) {
            guard let harness else { return }
            await routerStore.refreshHarness(socketPath: harness.path)
        }
        .task(id: lookupHost) {
            guard !lookupHost.isEmpty else { return }
            let user = await ClusterSSHUserCache.shared.username(for: lookupHost)
            if !Task.isCancelled { resolvedSSHUser = (lookupHost, user) }
        }
        .onChange(of: source) {
            selectedPlotID = nil
            focusPlotID = nil
        }
    }

    @ViewBuilder private func drawer(snapshot: ClusterSnapshot?, queues: PanelQueues, ownership: PanelOwnership,
                                     identity: ClusterIdentity) -> some View {
        switch mode {
        case .diorama: EmptyView()
        case .nodes:
            NodesDrawer(snapshot: snapshot, ownership: ownership, palette: palette) { node in
                guard let id = CityAtlasLayout.firstPlotID(for: node) else { return }
                selectedPlotID = id
                focusPlotID = id
                preferences.mode = .diorama
            }
        case .queue:
            QueuePanel(queues: queues, scope: $preferences.queueScope, identity: identity, palette: palette)
        case .router:
            PanelClockView(isRunning: visible) { now in
                RouterView(store: routerStore, socketPath: socket, sourceName: source.displayName, now: now,
                           palette: palette, preferences: preferences, onUseHub: { preferences.dataSourceKind = .hubSocket },
                           onRetry: refresh)
            }
        }
    }

    private func refresh() {
        guard routerRefreshCycle.begin() else { return }
        Task { [source] in
            await store.refresh(source: source)
            routerRefreshCycle.finish()
        }
    }

    private func isStale(at now: Date) -> Bool { canShowData && store.refreshState(at: now) == .stale }
    private func health(at now: Date) -> NodeStatus {
        canShowData && store.errorMessage != nil ? .busy : isStale(at: now) ? .partial : .idle
    }

    private func transport(at now: Date) -> TransportCaption? {
        guard canShowData, let badge = store.activeTransportBadge else { return nil }
        let age = store.lastSuccessfulAt.map { "\(isStale(at: now) ? "last known " : "")\(DurationText.age(from: $0, to: now))" }
        let suffix = age.map { " · \($0)" } ?? ""
        return TransportCaption(title: (badge == "Hub Live" ? "Hub · live" : badge) + suffix, label: badge + suffix)
    }

    private struct Ribbon {
        let text: String
        var age = ""
        var status: NodeStatus = .partial
    }

    @ViewBuilder private func ribbons(at now: Date) -> some View {
        if canShowData {
            let failureAge = store.lastErrorAt.map { " · \(AppShellTimestampLabel.failurePrefix)\(DurationText.age(from: $0, to: now)) ago" }
            let updated = store.lastSuccessfulAt.map { " · \(AppShellTimestampLabel.successPrefix)\(DurationText.age(from: $0, to: now)) ago" }
            let entries: [Ribbon] = [
                store.errorMessage.map { Ribbon(text: $0, age: failureAge ?? "", status: .busy) },
                store.statusPageFallbackMessage.map { Ribbon(text: $0) },
                store.snapshot.partialSnapshotRibbonText.map { Ribbon(text: $0) },
                isStale(at: now) ? Ribbon(text: store.isCachedSnapshot ? "Cached snapshot · last known" : "Last known · data may be outdated",
                                          age: updated ?? "") : nil,
            ].compactMap { $0 }
            if let first = entries.first {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        PlotMark(color: palette.status(first.status))
                        Text(first.text).font(palette.text(11.5)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if entries.count > 1 { palette.caption("+\(entries.count - 1) more").fixedSize() }
                    }
                    .padding(.horizontal, panelInset).frame(height: 25)
                    Hairline(palette: palette)
                }
                .background(palette.elevated).accessibilityElement(children: .combine)
                .help(entries.map { $0.text + $0.age }.joined(separator: "\n"))
            }
        }
    }

    @ViewBuilder private func sceneMessage(snapshot: ClusterSnapshot?) -> some View {
        if snapshot?.nodes.isEmpty != false, snapshot?.cpuNodes.isEmpty != false {
            VStack(spacing: snapshot == nil ? 12 : 8) {
                if snapshot == nil {
                    ProgressView()
                    palette.caption("Surveying the province via \(source.displayName)", size: 12)
                } else {
                    Text(store.errorMessage == nil ? "No nodes reported" : "Couldn't survey the province").font(palette.display(17))
                    palette.caption(store.errorMessage ?? "No cluster nodes were reported via \(source.displayName).", size: 12).lineLimit(3)
                    Button(action: refresh) {
                        Text(store.isRefreshing ? "Retrying…" : "Retry").font(palette.text(12, weight: .medium))
                            .padding(.horizontal, 8).frame(minHeight: 26)
                    }
                    .buttonStyle(AtlasButtonStyle(palette: palette)).disabled(store.isRefreshing)
                }
            }
            .multilineTextAlignment(.center).padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.background)
        }
    }

    private var footer: some View {
        HStack {
            SettingsLink { Image(systemName: "gear").frame(width: 28, height: 28) }
                .accessibilityLabel("Settings").help("Settings")
            Spacer()
            PanelSegments(values: PanelViewMode.allCases, selection: $preferences.mode, palette: palette,
                          label: "Panel view", underline: true, title: \.title)
            Spacer()
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power").frame(width: 28, height: 28) }
                .accessibilityLabel("Quit Colby GPU Cluster").help("Quit Colby GPU Cluster")
        }
        .buttonStyle(AtlasButtonStyle(palette: palette)).font(.system(size: 13)).foregroundStyle(palette.secondary)
        .padding(.horizontal, panelInset - 5).frame(height: 36).background(palette.surface)
    }
}

private struct PanelQueues {
    let gpu: [PendingJob]
    let cpu: [PendingJob]
    let published: Bool

    init(snapshot: ClusterSnapshot?) {
        let gpu = snapshot?.gpuPending ?? []
        let cpu = snapshot?.allCPUPending ?? []
        self.gpu = gpu
        self.cpu = cpu
        published = snapshot?.queuePublished == true || !gpu.isEmpty || !cpu.isEmpty
    }

    var isEmpty: Bool { gpu.isEmpty && cpu.isEmpty }
    subscript(scope: QueueLaneScope) -> [PendingJob] { scope == .gpu ? gpu : cpu }

    func hasOwnJob(_ identity: ClusterIdentity) -> Bool {
        gpu.contains { identity.isOwn($0.user) } || cpu.contains { identity.isOwn($0.user) }
    }
}

/// Known presence carries a label even if scheduler requests cannot attribute a per-node share.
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
        let isCPU = node.kind == .cpu
        let allocated = isCPU ? node.cpu?.allocated ?? 0 : node.allocatedGPUCount
        var attributed: Int?
        for job in node.jobs where identity.isOwn(job.user) {
            // CPU requests are job-wide; squeue GRES is per node.
            let count = isCPU ? (job.nodeList == node.name ? job.cpus : nil) : job.requestedGPUCount
            let already = attributed ?? 0
            attributed = already + min(max(0, count ?? 0), max(0, allocated - already))
        }
        guard let attributed else { return }
        nodes[node.name] = attributed
        if isCPU { cpu += attributed } else { gpu += attributed }
    }
}

private struct TransportCaption {
    let title: String
    let label: String
}

private struct PanelHeader: View {
    let snapshot: ClusterSnapshot?
    let queues: PanelQueues
    let ownership: PanelOwnership
    let identity: ClusterIdentity
    let palette: AppPalette
    let badge: TransportCaption?
    let health: NodeStatus
    let refreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Colby cluster").font(palette.display(17)).accessibilityLabel("Colby Cluster")
                Spacer(minLength: 10)
                if let badge {
                    HStack(spacing: 6) { PlotMark(color: palette.status(health)); palette.caption(badge.title).lineLimit(1) }
                        .accessibilityLabel(badge.label)
                }
                Button(action: onRefresh) {
                    Group {
                        if refreshing { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise").font(.system(size: 14)) }
                    }
                    .foregroundStyle(palette.secondary).frame(width: 28, height: 28)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette)).disabled(refreshing)
                .accessibilityLabel(refreshing ? "Refreshing cluster state" : "Refresh cluster state").help("Refresh cluster state")
            }
            .padding(.leading, panelInset).padding(.trailing, panelInset - 5).frame(height: 37)
            Hairline(palette: palette).padding(.horizontal, panelInset)
            HStack(spacing: 0) {
                capacity(cpu: false)
                Hairline(palette: palette, vertical: true).frame(height: 36)
                capacity(cpu: true)
                Hairline(palette: palette, vertical: true).frame(height: 36)
                waiting
            }
            .frame(height: 49)
        }
        .background(palette.surface)
    }

    private func capacity(cpu: Bool) -> some View {
        let cores = cpu ? snapshot?.cpuCoreTotals : nil
        let total = cpu ? cores?.total ?? 0 : snapshot?.totalGPUs ?? 0
        let free = cpu ? cores.map { $0.total - $0.allocated } : snapshot?.freeGPUs
        let unknown = cpu ? 0 : snapshot?.unknownGPUs ?? 0
        let used = cpu ? cores?.allocated ?? 0 : snapshot?.busyCount ?? 0
        let own = cpu ? ownership.cpu : ownership.gpu
        let type = cpu ? "CPU" : "GPU"
        let label = free.map { "\(type), \($0) free / \(total)" + (unknown > 0 ? ", \(unknown) unknown" : "") }
        func fraction(_ count: Int) -> Double { total > 0 ? Double(count) / Double(total) : 0 }
        return column(cpu ? "Cores free" : "GPUs free", value: free, subtitle: free.map { _ in "/\(total.formatted())" },
                      accessibility: label ?? "\(type), not reported", help: cpu ? cpuHelp : gpuHelp) {
            MeterBar(fraction: fraction(used), tint: cpu ? palette.cpu : palette.gpu, track: palette.track,
                     ownFraction: fraction(own), ownTint: palette.own)
                .overlay(alignment: .trailing) {
                    if unknown > 0, total > 0 {
                        GeometryReader { proxy in
                            Canvas { context, size in
                                let width = size.width * min(1, fraction(unknown))
                                let band = CGRect(x: size.width - width, y: 0, width: width, height: size.height)
                                drawAtlasHatch(context, in: band, step: 4, ink: palette.status(.unknown), lineWidth: 1)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
        }
    }

    private var waiting: some View {
        let own = queues.hasOwnJob(identity)
        let gpu = queues.gpu.count, cpu = queues.cpu.count
        let label = queues.published ? "Queue, \(gpu) GPU and \(cpu) CPU jobs waiting" : "Queue not reported"
        return column("Waiting", value: queues.published ? gpu + cpu : nil,
                      subtitle: queues.published ? "\(gpu) gpu · \(cpu) cpu" : "Not reported", highlight: own,
                      accessibility: label + (own ? ". You have a job waiting" : ""), help: queueHelp) {
            Color.clear.frame(height: 3).accessibilityHidden(true)
        }
    }

    private func column<Detail: View>(_ title: String, value: Int?, subtitle: String?, highlight: Bool = false,
                                      accessibility: String, help: String, @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MicroLabel(title, palette: palette)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value?.formatted() ?? "—").font(palette.display(21)).layoutPriority(1)
                    .foregroundStyle(highlight ? palette.own : value == nil ? palette.secondary : palette.primary)
                if let subtitle { palette.caption(subtitle, size: 12) }
            }
            .lineLimit(1).minimumScaleFactor(0.88)
            detail()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, panelInset)
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibility).help(help)
    }

    private var gpuHelp: String {
        guard let snapshot else { return "GPU nodes not in this snapshot" }
        var counts: [String: (used: Int, total: Int, unknown: Int)] = [:]
        for node in snapshot.nodes {
            for resource in node.gres {
                counts[resource.gpuType, default: (0, 0, 0)].total += resource.count
                counts[resource.gpuType, default: (0, 0, 0)].used += resource.used ?? 0
                if resource.used == nil { counts[resource.gpuType, default: (0, 0, 0)].unknown += resource.count }
            }
        }
        let summary = counts.sorted { $0.key < $1.key }.map { type, count in
            if count.unknown > 0, count.unknown == count.total { return "\(type) unknown" }
            return "\(type) \(count.used)/\(count.total)" + (count.unknown > 0 ? " (\(count.unknown) unknown)" : "")
        }.joined(separator: " · ")
        let details = summary.isEmpty ? "GPU nodes not in this snapshot" : summary
        return snapshot.topologyFingerprint.map { "\(details)\nTopology SHA-256: \($0)" } ?? details
    }

    private var cpuHelp: String {
        guard let nodes = snapshot?.cpuNodes, !nodes.isEmpty else { return "CPU nodes not in this snapshot" }
        return nodes.prefix(6).map { "\($0.name): \($0.cpu?.text ?? "—") cores allocated" }.joined(separator: "\n")
    }

    private var queueHelp: String {
        let qualifier = snapshot?.jobsScope.map { $0 == "cluster_queue" ? "" : " visible" } ?? ""
        let visibility = queues.published ? "\(queues.gpu.count) GPU · \(queues.cpu.count) CPU\(qualifier) pending" : "Queue not reported"
        guard let leases = snapshot?.leases else { return visibility }
        let counts = leases.reduce(into: [String: Int]()) { $0[$1.state, default: 0] += 1 }
        let states = counts.sorted(by: { $0.key < $1.key }).map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        return "\(visibility)\n\(leases.count) harness lease\(leases.count == 1 ? "" : "s")" + (states.isEmpty ? "" : " · \(states)")
    }
}

private struct NodesDrawer: View {
    let snapshot: ClusterSnapshot?
    let ownership: PanelOwnership
    let palette: AppPalette
    let onSelect: (ClusterNode) -> Void

    private static let tiers = Dictionary(uniqueKeysWithValues: GPUTier.allCases.enumerated().map { ($0.element.rawValue, $0.offset) })

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                section(cpu: false)
                section(cpu: true)
            }
            .padding(.bottom, 6)
        }
    }

    private func section(cpu: Bool) -> some View {
        let kind = cpu ? "CPU" : "GPU"
        let nodes = (cpu ? snapshot?.cpuNodes ?? [] : snapshot?.nodes ?? []).sorted {
            let lhs = cpu ? 0 : Self.tiers[$0.profile, default: .max]
            let rhs = cpu ? 0 : Self.tiers[$1.profile, default: .max]
            return lhs == rhs ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : lhs < rhs
        }
        let counts = cpu ? (snapshot?.cpuCoreTotals.map {
            "\(($0.total - $0.allocated).formatted()) of \($0.total.formatted()) cores free"
        } ?? "— cores free") : "\(snapshot?.freeGPUs ?? 0) of \(snapshot?.totalGPUs ?? 0) free"
        return Section {
            if nodes.isEmpty {
                palette.caption("No \(kind) nodes reported", size: 12)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.horizontal, panelInset)
            }
            ForEach(nodes, content: row)
        } header: {
            VStack(spacing: 0) {
                HStack {
                    MicroLabel("\(kind) nodes", palette: palette)
                    Spacer(minLength: 8)
                    palette.caption(counts)
                }
                .frame(height: 29)
                Hairline(palette: palette)
            }
            .padding(.horizontal, panelInset).background(palette.surface)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        }
    }

    private func row(_ node: ClusterNode) -> some View {
        let cpu = node.kind == .cpu
        let allocated = cpu ? node.cpu?.allocated : node.allocatedGPUCount
        let total = cpu ? node.cpu?.total : node.totalGPUCount
        let status: NodeStatus = !cpu && node.status != .drain && node.unknownGPUCount > 0
            && node.unknownGPUCount == total ? .unknown : node.status
        let available = status != .unknown && status != .drain
        let own = ownership.nodes[node.name]
        let denominator = max(0, total ?? 0)
        let fraction = denominator > 0 && available ? allocated.map { Double($0) / Double(denominator) } : nil
        return Button { onSelect(node) } label: {
            HStack(spacing: 8) {
                PlotMark(color: palette.status(status))
                Text(node.name).font(palette.text(13, weight: .semibold)).frame(width: 43, alignment: .leading)
                palette.caption(InspectorText.hardware(node), size: 12).frame(maxWidth: .infinity, alignment: .leading)
                palette.caption(own == nil ? "" : "you", tint: palette.own).frame(width: 24, alignment: .trailing)
                    .accessibilityHidden(own == nil)
                Group {
                    if available {
                        MeterBar(fraction: fraction ?? 0, tint: cpu ? palette.cpu : palette.gpu, track: palette.track,
                                 ownFraction: fraction == nil ? 0 : Double(own ?? 0) / Double(denominator), ownTint: palette.own)
                    } else {
                        palette.caption(status == .drain ? "Draining" : "Unknown", tint: palette.status(status))
                    }
                }
                .frame(width: 110, alignment: .leading)
                let value = fraction == nil ? "—" : "\(allocated ?? 0)/\(denominator)\(cpu ? "c" : "")"
                palette.caption(value, size: 12).frame(width: 64, alignment: .trailing)
            }
            .lineLimit(1).opacity(available ? 1 : 0.6).padding(.horizontal, panelInset).frame(height: 30)
        }
        .buttonStyle(AtlasButtonStyle(palette: palette))
        .accessibilityHint("\(node.stateLabel). Show this node in the diorama.").help("\(node.stateLabel) · \(node.freeInText)")
    }
}

private struct QueuePanel: View {
    let queues: PanelQueues
    @Binding var scope: QueueLaneScope
    let identity: ClusterIdentity
    let palette: AppPalette
    var entrance = false
    var lastKnown = false

    var body: some View {
        let jobs = queues[scope]
        VStack(alignment: .leading, spacing: 0) {
            if entrance { Hairline(palette: palette) }
            HStack(spacing: entrance ? 7 : 10) {
                MicroLabel("Waiting", palette: palette)
                if lastKnown { palette.caption("last known") }
                if entrance { Spacer(minLength: 8) }
                PanelSegments(values: QueueLaneScope.allCases, selection: $scope, palette: palette, label: "Queue scope") {
                    "\($0.title) \(queues[$0].count)"
                }
                if !entrance {
                    Spacer(minLength: 8)
                    if queues.published { palette.caption("\(jobs.count.formatted()) \(jobs.count == 1 ? "job" : "jobs")") }
                }
            }
            .padding(.horizontal, panelInset).frame(height: entrance ? 26 : 34)
            if !entrance { Hairline(palette: palette).padding(.horizontal, panelInset) }
            if jobs.isEmpty {
                let text = queues.published ? "No \(scope.title) jobs waiting" : "Queue not reported"
                if entrance { palette.caption(text).padding(.horizontal, panelInset).frame(height: 19) }
                else { palette.caption(text + ".", size: 12).frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else if entrance {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(jobs) { job in
                            if job.id != jobs.first?.id { Hairline(palette: palette, vertical: true).frame(height: 11) }
                            row(job, own: identity.isOwn(job.user))
                        }
                    }
                    .padding(.horizontal, panelInset)
                }
                .scrollIndicators(.hidden).frame(height: 19)
                .mask(alignment: .trailing) {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 10)
                    }
                }
            } else {
                ScrollView {
                    let own = jobs.filter { identity.isOwn($0.user) }
                    let peers = own.isEmpty ? jobs : jobs.filter { !identity.isOwn($0.user) }
                    LazyVStack(spacing: 0) {
                        ForEach(own) { row($0, own: true) }
                        if !own.isEmpty, !peers.isEmpty { Hairline(palette: palette).padding(.horizontal, panelInset) }
                        ForEach(peers) { row($0, own: false) }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .background(palette.surface)
    }

    private func row(_ job: PendingJob, own: Bool) -> some View {
        let reason = Self.reasons[job.reason] ?? job.reason
        // Resources alone is not evidence of a stuck job; no source exposes pending age.
        let stuck = !entrance && scope == .cpu && Self.reasons[job.reason] != nil
        let limit = DurationText.compact(job.limitSeconds)
        return HStack(spacing: entrance ? 5 : 8) {
            if own, entrance { PlotMark(color: palette.own, hollow: true) }
            Text(job.user).font(palette.text(entrance ? 11 : 13, weight: own ? .semibold : .medium))
                .foregroundStyle(own ? palette.own : palette.primary).frame(width: entrance ? nil : 90, alignment: .leading)
                .accessibilityLabel(own ? "\(job.user), your job" : job.user)
            if entrance {
                palette.caption(job.name)
                palette.caption(reason, tint: palette.tertiary).accessibilityLabel(job.reason)
            } else {
                Text(job.name).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text(InspectorText.job(gpuRequests: job.gpuRequests, cpus: job.cpus, memoryMB: job.memoryMB) ?? "")
                    .frame(width: 75, alignment: .trailing)
                palette.caption(reason).minimumScaleFactor(0.88).frame(width: 96, alignment: .leading)
                    .accessibilityLabel(stuck ? "May be stuck: \(job.reason)" : job.reason)
                Text(DurationText.spaced(limit)).minimumScaleFactor(0.7).frame(width: 44, alignment: .trailing)
            }
        }
        .font(palette.text(12)).foregroundStyle(palette.secondary).lineLimit(1)
        .padding(.horizontal, entrance ? 0 : panelInset).frame(height: entrance ? nil : 28)
        .overlay(alignment: .leading) {
            if own, !entrance { Rectangle().fill(palette.own).frame(width: 2).accessibilityHidden(true) }
        }
        .accessibilityElement(children: .combine)
        .help("\(job.name) — \(job.reason) — limit \(limit)" + (stuck ? " · May be stuck" : ""))
    }

    private static let reasons = ["ReqNodeNotAvail": "Node unavailable", "PartitionConfig": "Partition config",
                                  "PartitionDown": "Partition down", "DependencyNeverSatisfied": "Unmet dependency"]
}

// MARK: - Diorama inspector

struct CityHUDModel: Equatable, Sendable {
    struct Meter: Equatable, Identifiable, Sendable {
        enum Kind: String, Sendable {
            case gpu = "GPU"
            case vram = "VRAM"
            case cpu = "CPU"
            case hostRAM = "Host RAM"
        }

        let kind: Kind
        let fraction: Double?
        let value: String

        var id: Kind { kind }
        var label: String { kind.rawValue }

        init(_ kind: Kind, allocated: Double?, total: Double?) {
            self.kind = kind
            guard let allocated, let total, total > 0 else {
                fraction = nil
                value = "—"
                return
            }
            fraction = allocated / total
            switch kind {
            case .vram, .hostRAM:
                value = "\(InspectorText.gibibytes(allocated)) / \(InspectorText.gibibytes(total)) G"
            case .gpu, .cpu:
                value = String(format: "%.0f / %.0f", allocated, total)
            }
        }

        init(_ kind: Kind, allocation: SchedulerAllocation?) {
            self.init(kind, allocated: allocation?.allocated.map(Double.init), total: allocation?.total.map(Double.init))
        }
    }

    struct JobRow: Identifiable, Equatable, Sendable {
        let id: String
        let user: String
        let name: String
        let requestText: String?
        let remainingText: String
        let timingDetail: String
        /// Elapsed time as a share of the wall-clock limit, not job completion.
        let progress: Double?
    }

    let nodeName: String
    let hardwareText: String
    let plotCaption: String?
    let plotDetail: String?
    let partitionText: String?
    let statusText: String
    let stateLabel: String
    let statusKey: NodeStatus
    let unavailabilityReason: String?
    let meters: [Meter]
    let ownJobs: [JobRow]
    let otherJobs: [JobRow]
    let command: String

    let isVacant: Bool

    init(
        plot: CityPlot,
        sshHost: String = "",
        identity: ClusterIdentity = ClusterIdentity(),
        telemetry: GPUNodeTelemetry? = nil
    ) {
        let node = plot.node
        let isGPU = node.kind == .gpu
        nodeName = node.name
        isVacant = plot.mode == .vacant
        hardwareText = InspectorText.hardware(node)
        partitionText = !isGPU && !node.partitions.isEmpty
            ? "Partition \(node.partitions.joined(separator: ", "))"
            : nil
        statusText = node.freeInText
        stateLabel = node.stateLabel
        let unknown = isGPU ? node.unknownGPUCount : 0
        statusKey = node.acceptsAllocations && unknown > 0
            ? (unknown == node.totalGPUCount ? .unknown : .partial) : node.status

        if isGPU, let resource = plot.gres {
            let use = Self.plotUseText(plot.mode)
            let position = plot.gpuCount > 1 ? "Plot \(plot.gpuIndex)/\(plot.gpuCount)" : "Plot"
            plotCaption = "\(position) · \(use) · \(plot.bindingConfidence.label)"
            let detail = switch plot.bindingConfidence {
            case .schedulerConfirmed: "Scheduler device index \(plot.gpuIndex - 1)."
            case .deterministicEstimate: "The scheduler reports a host assignment, not a physical GPU for this job."
            case .hostOnly: "Host capacity only. No job is bound to this device."
            }
            plotDetail = "\(resource.gpuType) · \(use)\n\(detail)"
        } else {
            plotCaption = nil
            plotDetail = nil
        }

        var meters: [Meter] = []
        if isGPU {
            meters.append(Meter(.gpu, allocated: Self.reportedGPUUsage(node).map(Double.init), total: Double(node.totalGPUCount)))
            if let reading = telemetry?.reading(for: plot) {
                meters.append(Meter(.vram, allocated: reading.memoryUsedMiB, total: reading.memoryTotalMiB))
            }
        }
        meters.append(Meter(.cpu, allocation: node.cpu))
        meters.append(Meter(.hostRAM, allocation: node.memoryMB))
        self.meters = meters

        var ownJobs: [JobRow] = []
        var otherJobs: [JobRow] = []
        for job in node.jobs {
            let isOwn = identity.isOwn(job.user)
            let row = JobRow(
                id: job.id,
                user: job.user,
                name: job.name,
                requestText: InspectorText.job(
                    gpuRequests: isGPU ? job.gpuRequests : nil,
                    cpus: job.cpus,
                    memoryMB: job.memoryMB,
                    includesGPUCores: isOwn
                ),
                remainingText: job.remainingSeconds.map(DurationText.compact) ?? "—",
                timingDetail: Self.jobTimingDetail(job, includesGPURequests: isGPU),
                progress: job.progress
            )
            if isOwn { ownJobs.append(row) } else { otherJobs.append(row) }
        }
        self.ownJobs = ownJobs
        self.otherJobs = otherJobs

        let remoteCommand: String
        if isGPU {
            remoteCommand = "sinfo -p gpu -N -h"
        } else {
            let nodeArgument = node.name.wholeMatch(of: #/[a-zA-Z0-9._-]+/#) != nil ? node.name : Self.shellQuote(node.name)
            remoteCommand = "sinfo -p normal -n \(nodeArgument) -N -h"
        }
        command = "ssh \(Self.shellQuote(sshHost)) \(Self.shellQuote(remoteCommand))"
        unavailabilityReason = switch node.status {
        case .drain: node.stateLabel
        case .unknown: node.state.isEmpty ? "Scheduler did not report a state" : "Unrecognized scheduler state: \(node.stateLabel)"
        default: nil
        }
    }

    private static func reportedGPUUsage(_ node: ClusterNode) -> Int? {
        guard node.status != .unknown else { return nil }
        var allocated = 0
        for resource in node.gres {
            guard let used = resource.used else { return nil }
            allocated += used
        }
        return allocated
    }

    private static func plotUseText(_ mode: CityMode) -> String {
        switch mode {
        case .vacant: "Vacant"
        case .lit, .half: "Allocated"
        case .closed: "Unavailable"
        case .unknown: "Usage unknown"
        }
    }

    /// Elapsed/limit is a wall-clock bound, not measured completion: the
    /// hover text labels the time-limit fraction explicitly.
    static func jobTimingDetail(_ job: ClusterJob, includesGPURequests: Bool = true) -> String {
        let elapsed = job.elapsedSeconds.map(DurationText.compact) ?? "Unknown time"
        let limit = job.limitSeconds.flatMap { $0 > 0 ? "\(DurationText.compact($0)) wall-clock limit" : nil }
        let timing = "\(elapsed) elapsed · \(limit ?? "no time limit reported")"
        guard includesGPURequests, let count = job.requestedGPUCount, count > 0 else { return timing }
        return "\(timing) · requests \(count) GPU\(count == 1 ? "" : "s")"
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

enum InspectorText {
    static func hardware(_ node: ClusterNode) -> String {
        if node.kind == .cpu {
            return cpu(cpus: node.cpu?.total, memoryMB: node.memoryMB?.total) ?? "CPU"
        }
        let label = shortGPUName(profile: node.profile, fallback: node.gpuType)
        return "\(node.gpuCount)× \(label)"
    }

    static func job(gpuRequests: [JobGPURequest]?, cpus: Int?, memoryMB: Int?, includesGPUCores: Bool = false) -> String? {
        var count = 0
        var label: String?
        for request in gpuRequests ?? [] where request.count > 0 {
            let type = request.type.map {
                shortGPUName(profile: GPUHardwareProfile.lookup($0).profile, fallback: $0)
            } ?? "GPU"
            label = count == 0 || label == type ? type : "GPU"
            count += request.count
        }
        if let label {
            let gpu = "\(count) \(label)"
            if includesGPUCores, let cpus, cpus > 0 { return "\(gpu) · \(cpus)c" }
            return gpu
        }
        return cpu(cpus: cpus, memoryMB: memoryMB)
    }

    private static func shortGPUName(profile: String, fallback: String) -> String {
        guard let tier = GPUTier(rawValue: profile), tier != .other else { return fallback }
        return tier.shortLabel
    }

    static func gibibytes(_ mib: Double) -> String {
        String(format: "%.0f", (mib / 1_024).rounded())
    }

    private static func cpu(cpus: Int?, memoryMB: Int?) -> String? {
        let cores = cpus.flatMap { $0 > 0 ? "\($0)c" : nil }
        let memory = memoryMB.flatMap { $0 > 0 ? "\(gibibytes(Double($0)))G" : nil }
        if let cores, let memory { return "\(cores) · \(memory)" }
        return cores ?? memory
    }
}

/// Hardware measurements and job-placement confidence are independent. Show
/// stale samples as last known; an absent slot is not the host average.
struct GPUTelemetrySummaryView: View {
    let snapshot: GPUTelemetrySnapshot
    let plot: CityPlot
    let palette: AppPalette
    let now: Date

    var body: some View {
        let node = snapshot.nodes[plot.node.name]
        let reading = node?.reading(for: plot)
        let sampledAt = reading == nil ? nil : snapshot.sampledAt
        let freshness = reading == nil ? GPUTelemetryFreshness.unavailable : snapshot.freshness(at: now)
        let status = Self.sampleStatusText(freshness: freshness, sampledAt: sampledAt, now: now)
        let sample = Self.compactSampleText(freshness: freshness, sampledAt: sampledAt, now: now, forInspector: true)
        let scope = reading?.isDeviceReading == true ? "GPU #\(plot.gpuIndex - 1)" : "Host"
        let utilization = reading?.utilizationPercent.map { String(format: "%.0f%% util", $0) }
        let measurements = Self.metricRows(reading, node: node)
        let sourceError = snapshot.readError
        let display = [reading == nil ? "No sample for this slot" : "\(scope) · \(sample)",
                       sourceError == nil ? nil : "Source unreadable", utilization]
            .compactMap { $0 } + measurements.map(\.value)
        let details = [status, utilization ?? "Utilization unavailable"]
            + measurements.map { "\($0.label): \($0.value)" }
            + (sourceError == nil ? [] : ["Source unreadable"])
        let help = ["\(plot.node.name) · \(scope) · \(plot.bindingConfidence.label)"]
            + details + [sourceError].compactMap { $0 }

        palette.caption(display.joined(separator: " · "),
                        tint: freshness == .fresh && sourceError == nil ? palette.secondary : palette.tertiary)
            .lineLimit(1).minimumScaleFactor(0.83).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Measured \(scope) telemetry for \(plot.node.name). \(details.joined(separator: ". "))")
            .help(help.joined(separator: "\n"))
    }

    static func tint(_ freshness: GPUTelemetryFreshness, palette: AppPalette, hasReadError: Bool = false) -> Color {
        if hasReadError { return palette.status(.unknown) }
        return switch freshness {
        case .fresh: palette.status(.idle)
        case .stale: palette.status(.partial)
        case .unavailable: palette.status(.unknown)
        }
    }

    /// Current reading versus a retained older one: the wording never claims
    /// "now" for a sample the reader could not confirm as current.
    static func sampleStatusText(
        freshness: GPUTelemetryFreshness,
        sampledAt: Date?,
        now: Date
    ) -> String {
        guard let sampledAt else { return "No sample time reported — measurement unknown" }
        let age = ageText(sampledAt: sampledAt, now: now)
        let status = switch freshness {
        case .fresh: "Current"
        case .stale: "Last known"
        case .unavailable: "Not current"
        }
        return "\(status) · sampled \(age)"
    }

    /// Row-sized age for the section header; the full sentence stays on hover.
    static func compactSampleText(
        freshness: GPUTelemetryFreshness,
        sampledAt: Date?,
        now: Date,
        forInspector: Bool = false
    ) -> String {
        guard let sampledAt else { return "No sample" }
        let age = ageText(sampledAt: sampledAt, now: now, spaced: forInspector)
        let separator = forInspector ? " " : " · "
        switch freshness {
        case .fresh: return "Live\(separator)\(age)"
        case .stale: return "Last known\(separator)\(age)"
        case .unavailable: return "Not current"
        }
    }

    /// Ages against the caller's timeline date, not the wall clock, so frozen
    /// and captured frames report the age their own frame represents.
    static func ageText(sampledAt: Date, now: Date, spaced: Bool = false) -> String {
        let seconds = now.timeIntervalSince(sampledAt)
        let compact = DurationText.compact(Int(abs(seconds)))
        let duration = spaced ? DurationText.spaced(compact) : compact
        return seconds < 0 ? "\(duration) ahead of this Mac's clock" : "\(duration) ago"
    }

    static func metricRows(_ slot: SlotTelemetry?, node: GPUNodeTelemetry?) -> [(label: String, value: String)] {
        guard let slot else { return [] }
        var rows: [(label: String, value: String)] = []
        if let power = slot.powerDrawWatts {
            rows.append(("Power", "\(power.formatted(.number.precision(.fractionLength(0)))) W"))
        } else if !slot.isDeviceReading, let node, let power = node.reportedPower {
            rows.append(("Reported power", String(format: "%.0f W (%d/%d GPUs)", power.watts, power.count, node.deviceCount)))
        }
        if !slot.isDeviceReading, let node {
            if node.isPartial { rows.append(("Utilization coverage", "\(node.reportingDeviceCount)/\(node.deviceCount) GPUs")) }
            if let memory = node.reportedMemory, memory.count < node.deviceCount {
                rows.append(("Reported VRAM", String(format: "%.0f%% VRAM (%d/%d GPUs)", 100 * memory.used / memory.total,
                                                     memory.count, node.deviceCount)))
            }
        }
        if let temperature = slot.temperatureCelsius {
            rows.append((slot.isDeviceReading ? "Temperature" : "Peak temp", String(format: "%.0f °C", temperature)))
        }
        return rows
    }
}

private struct UtilizationMeters: View {
    let meters: [CityHUDModel.Meter]
    let palette: AppPalette

    var body: some View {
        VStack(spacing: 5) {
            ForEach(meters) { meter in
                HStack(spacing: 8) {
                    Text(meter.kind == .hostRAM ? "RAM" : meter.label)
                        .foregroundStyle(palette.secondary)
                        .frame(width: 38, alignment: .leading)
                        .accessibilityLabel(meter.label)
                    MeterBar(fraction: meter.fraction ?? 0, tint: meter.kind == .gpu || meter.kind == .vram ? palette.gpu : palette.cpu,
                             track: palette.track)
                    Text(meter.value)
                        .foregroundStyle(palette.primary)
                        .lineLimit(1)
                        .frame(width: 83, alignment: .trailing)
                }
                .font(palette.text(11))
                .accessibilityElement(children: .combine)
            }
        }
    }

}

private struct JobList: View {
    let model: CityHUDModel
    let palette: AppPalette
    @Binding var showsOtherJobs: Bool

    private static let collapsedCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            jobs(model.ownJobs, isOwn: true)
            jobs(model.otherJobs, isOwn: false)
            if model.ownJobs.isEmpty, model.otherJobs.isEmpty {
                HStack { sectionTitle("Jobs"); Spacer(); palette.caption(noJobsText) }
            }
        }
    }

    @ViewBuilder
    private func jobs(_ rows: [CityHUDModel.JobRow], isOwn: Bool) -> some View {
        if !rows.isEmpty {
            let title = isOwn ? "Yours" : "Others"
            sectionTitle(title).accessibilityLabel(isOwn ? title : "\(title) (\(rows.count))")
            VStack(spacing: 0) {
                ForEach(rows.prefix(isOwn || showsOtherJobs ? rows.count : Self.collapsedCount)) {
                    jobRow($0, isOwn: isOwn)
                }
            }
            let hidden = rows.count - Self.collapsedCount
            if !isOwn, hidden > 0 {
                Button { showsOtherJobs.toggle() } label: {
                    palette.caption(showsOtherJobs ? "Show fewer" : "Show \(hidden) more")
                        .padding(.horizontal, 5).frame(height: 26)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        MicroLabel(title, palette: palette)
            .accessibilityAddTraits(.isHeader)
    }

    private func jobRow(_ job: CityHUDModel.JobRow, isOwn: Bool) -> some View {
        HStack(spacing: 4) {
            Text(isOwn ? job.name : "\(job.user) · \(job.name)")
                .font(palette.text(11, weight: isOwn ? .semibold : .regular))
                .foregroundStyle(isOwn ? palette.primary : palette.secondary)
                .accessibilityLabel(isOwn ? "You, \(job.name)" : "\(job.user), \(job.name)")
                .truncationMode(.middle)
                .minimumScaleFactor(0.84)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let request = job.requestText {
                Text(request)
                    .font(palette.text(10))
                    .foregroundStyle(palette.tertiary)
                    .lineLimit(1)
                    .help(request)
                    .frame(maxWidth: 83, alignment: .trailing)
                    .fixedSize()
            }
            MeterBar(fraction: job.progress ?? 0, tint: isOwn ? palette.own : palette.secondary, track: palette.track)
                .frame(width: 42)
            Text(DurationText.spaced(job.remainingText))
                .font(palette.text(11))
                .foregroundStyle(palette.secondary)
                .minimumScaleFactor(0.82)
                .frame(width: 31, alignment: .trailing)
                .accessibilityLabel(job.remainingText == "—" ? "Remaining time unknown" : "\(job.remainingText) wall-clock limit left")
        }
        .lineLimit(1)
        .frame(height: 26)
        .help("\(job.user) · \(job.name)\n\(job.timingDetail)")
        .accessibilityElement(children: .combine)
    }

    private var noJobsText: String {
        if model.isVacant { return "No jobs on this plot" }
        return switch model.statusKey {
        case .drain: "None reported"
        case .unknown: "Unknown"
        case .busy, .partial: "Not reported"
        case .idle: "None"
        }
    }
}

/// Measure the unscrolled jobs first, then give just that region the finite
/// viewport. A flex frame on the card would take the whole scene proposal.
private struct InspectorColumn: Layout {
    let maximumHeight: CGFloat
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews[0].sizeThatFits(.unspecified).width
        let regions = measure(width: width, subviews: subviews)
        return CGSize(width: width, height: regions.total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let regions = measure(width: bounds.width, subviews: subviews)
        func place(_ view: LayoutSubview, at y: CGFloat, height: CGFloat) {
            view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: bounds.width, height: height))
        }
        place(subviews[0], at: 0, height: regions.facts)
        place(subviews[1], at: regions.facts + spacing, height: regions.jobs)
        if let command = regions.command {
            place(subviews[2], at: regions.total - command, height: command)
        }
    }

    // Children are the fixed facts, the jobs viewport, and the optional command.
    private func measure(width: CGFloat, subviews: Subviews)
        -> (facts: CGFloat, jobs: CGFloat, command: CGFloat?, total: CGFloat)
    {
        let ideal = ProposedViewSize(width: width, height: nil)
        let facts = subviews[0].sizeThatFits(ideal).height
        let command = subviews.count == 3 ? subviews[2].sizeThatFits(ideal).height : nil
        let fixed = facts + spacing + (command.map { $0 + spacing } ?? 0)
        let jobs = min(subviews[1].sizeThatFits(ideal).height, max(0, maximumHeight - fixed))
        return (facts, jobs, command, fixed + jobs)
    }
}

struct CityHUDView: View {
    static let cardWidth: CGFloat = 272

    let plot: CityPlot
    let isStale: Bool
    var lastSuccessfulAt: Date? = nil
    let sshHost: String
    let palette: AppPalette
    let identity: ClusterIdentity
    let availableHeight: CGFloat
    var gpuTelemetry: GPUTelemetrySnapshot = .empty
    var showsSSHCommand = true // Public feeds do not supply a host to run the command against.
    var showsTelemetry = true
    var now = Date()
    let onDismiss: () -> Void

    @State private var showsOtherJobs = false

    var model: CityHUDModel {
        CityHUDModel(
            plot: plot,
            sshHost: sshHost,
            identity: identity,
            telemetry: showsTelemetry && plot.node.kind == .gpu && gpuTelemetry.freshness(at: now) == .fresh
                ? gpuTelemetry.nodes[plot.node.name] : nil
        )
    }

    var body: some View {
        let model = self.model
        InspectorColumn(maximumHeight: max(0, availableHeight - 44)) {
            VStack(alignment: .leading, spacing: 7) {
                header(model: model)
                if isStale { staleBanner }
                Hairline(palette: palette)
                UtilizationMeters(meters: model.meters, palette: palette)
                if plot.node.kind == .gpu, showsTelemetry {
                    GPUTelemetrySummaryView(snapshot: gpuTelemetry, plot: plot, palette: palette, now: now)
                }
                Hairline(palette: palette)
            }
            let jobs = JobList(model: model, palette: palette, showsOtherJobs: $showsOtherJobs)
            ViewThatFits(in: .vertical) {
                jobs.fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) { jobs }
            }
            if showsSSHCommand { copyButton(command: model.command) }
        }
        .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 11)
        .frame(width: Self.cardWidth)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .foregroundStyle(palette.primary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(model.nodeName) inspector")
        .onChange(of: plot.id) { showsOtherJobs = false }
    }

    private func header(model: CityHUDModel) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.nodeName)
                        .font(palette.display(20))
                        .layoutPriority(1)
                    Text(model.hardwareText)
                        .font(palette.text(12))
                        .foregroundStyle(palette.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .accessibilityLabel("Dismiss inspector")
                .padding(.trailing, -4)
            }
            statusLine(model)
            if let partition = model.partitionText {
                contextText(partition, help: partition)
            }
            if let caption = model.plotCaption, let detail = model.plotDetail {
                contextText(caption, help: detail)
            }
        }
    }

    private func statusLine(_ model: CityHUDModel) -> some View {
        let allocatedPrefix = "Allocated · "
        let allocated = model.statusText.hasPrefix(allocatedPrefix)
        let state = allocated ? "Allocated" : model.stateLabel
        let detail = allocated ? String(model.statusText.dropFirst(allocatedPrefix.count)) : model.statusText
        return HStack(spacing: 5) {
            PlotMark(color: palette.status(model.statusKey))
            Text(state).foregroundStyle(palette.primary).fixedSize()
            Text("· \(detail)").foregroundStyle(palette.secondary)
        }
        .font(palette.text(11))
        .lineLimit(1)
        .minimumScaleFactor(0.9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.stateLabel). \(model.statusText)")
        .help(model.unavailabilityReason ?? "\(model.stateLabel) · \(model.statusText)")
    }

    private func contextText(_ text: String, help: String) -> some View {
        palette.caption(text, tint: palette.tertiary).lineLimit(1).help(help)
    }

    private func copyButton(command: String) -> some View {
        AtlasCopyButton(command: command, accessibilityTitle: "Copy status command", palette: palette) { copied in
            HStack(spacing: 7) {
                Text(copied ? "Copied" : command)
                    .font(.system(size: 11, design: .monospaced))
                    .truncationMode(.middle)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .regular))
            }
            .foregroundStyle(palette.secondary)
            .padding(.horizontal, 7)
            .frame(height: 26)
        }
        .id(plot.id).background(palette.elevated, in: .rect(cornerRadius: 4)).help(command)
    }

    private var staleBanner: some View {
        let age = lastSuccessfulAt.map { GPUTelemetrySummaryView.ageText(sampledAt: $0, now: now, spaced: true) }
        return HStack(spacing: 5) {
            PlotMark(color: palette.status(.partial))
            palette.caption("Scheduler stale · \(age ?? "last update unknown")").lineLimit(1)
        }
    }
}

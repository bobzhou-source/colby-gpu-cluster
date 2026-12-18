import SwiftUI
import AppKit

enum AppTheme: String, CaseIterable, Identifiable {
    case system, graphite, blueprint, terminal
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    private struct Inks {
        let background, surface, elevated, rule, primary, secondary, tertiary, amber, gpu, cpu: UInt32
        let idle, partial, busy, drain, unknown: UInt32
        let divider, track: Double
        func palette(light: Self? = nil, mono: Bool = false) -> AppPalette {
            func color(_ key: KeyPath<Self, UInt32>, _ opacity: KeyPath<Self, Double>? = nil, alpha: Double = 1) -> Color {
                let darkAlpha = opacity.map { self[keyPath: $0] } ?? alpha
                guard let light else { return Color(hex: self[keyPath: key], alpha: darkAlpha) }
                return .adaptive(light: light[keyPath: key], dark: self[keyPath: key],
                                 lightAlpha: opacity.map { light[keyPath: $0] } ?? alpha, darkAlpha: darkAlpha)
            }
            return AppPalette(background: color(\.background), surface: color(\.surface), elevated: color(\.elevated), divider: color(\.rule, \.divider),
                primary: color(\.primary), secondary: color(\.secondary), tertiary: color(\.tertiary), accent: color(\.amber),
                gpu: color(\.gpu), cpu: color(\.cpu), track: color(\.rule, \.track), sceneChip: color(\.surface, alpha: 0.94),
                statusTones: .init(idle: color(\.idle), partial: color(\.partial), busy: color(\.busy), drain: color(\.drain), unknown: color(\.unknown)),
                displayDesign: mono ? .monospaced : .serif, textDesign: mono ? .monospaced : .default)
        }
    }
    private static let paper = Inks(background: 0xF4EFE4, surface: 0xFAF7EF, elevated: 0xEAE3D3, rule: 0x23222B,
        primary: 0x23222B, secondary: 0x6A665D, tertiary: 0x9A958A, amber: 0xA9650B, gpu: 0x3F5878, cpu: 0xA8614A,
        idle: 0x3F7560, partial: 0xB07C17, busy: 0xBF4A32, drain: 0x776F96, unknown: 0x8E897E, divider: 0.13, track: 0.10)
    private static let soot = Inks(background: 0x1D1C1B, surface: 0x262523, elevated: 0x31302D, rule: 0xEFEADF,
        primary: 0xEFEADF, secondary: 0xA8A398, tertiary: 0x77736B, amber: 0xE9B44C, gpu: 0x8FA6C4, cpu: 0xC98A72,
        idle: 0x74AD94, partial: 0xD9A441, busy: 0xD8705A, drain: 0x9C95B8, unknown: 0x8A867E, divider: 0.11, track: 0.10)
    private static let graphiteInk = soot.palette()
    private static let inks: [Self: AppPalette] = [.system: soot.palette(light: paper),
        .blueprint: Inks(background: 0x14263F, surface: 0x1A2F4C, elevated: 0x223A5A, rule: 0xDCE8F2,
        primary: 0xE8EFF5, secondary: 0x9DB2C7, tertiary: 0x6F87A0, amber: 0xF2C879, gpu: 0xBFD4E8, cpu: 0xE0A990,
        idle: 0x86C5B0, partial: 0xE3BE6A, busy: 0xE58F78, drain: 0xA9A6CF, unknown: 0x8296AB, divider: 0.16, track: 0.12).palette(),
        .terminal: Inks(background: 0x0F130F, surface: 0x151A14, elevated: 0x1D241B, rule: 0xC9E3B8,
        primary: 0xD3E8C4, secondary: 0x8FA583, tertiary: 0x62755A, amber: 0xE8B04A, gpu: 0xA9D18E, cpu: 0x7FB5A6,
        idle: 0x8CCB7A, partial: 0xD9B352, busy: 0xE0785C, drain: 0x8E9A8A, unknown: 0x6F7C69, divider: 0.14, track: 0.12).palette(mono: true)]
    var palette: AppPalette { Self.inks[self, default: Self.graphiteInk] }
}
struct StatusTones { let idle, partial, busy, drain, unknown: Color }
struct AppPalette {
    let background, surface, elevated, divider, primary, secondary, tertiary, accent, gpu, cpu, track, sceneChip: Color
    let statusTones: StatusTones, displayDesign: Font.Design, textDesign: Font.Design
    var own: Color { accent }
    var sceneForeground: Color { primary }
    func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight, design: displayDesign).monospacedDigit() }
    func text(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: textDesign).monospacedDigit() }
    func status(_ status: NodeStatus) -> Color {
        switch status {
        case .idle: statusTones.idle
        case .partial: statusTones.partial
        case .busy: statusTones.busy
        case .drain: statusTones.drain
        case .unknown: statusTones.unknown
        }
    }
    func ink(_ title: String, _ size: CGFloat, _ weight: Font.Weight, _ color: Color) -> Text { Text(title).font(text(size, weight: weight)).foregroundStyle(color) }
    func caption(_ title: String, size: CGFloat = 11, tint: Color? = nil) -> Text { ink(title, size, .regular, tint ?? secondary) }
}
extension Color {
    init(hex: UInt32, alpha: Double = 1) { self.init(nsColor: Self.rgb(hex, alpha: alpha)) }
    private static func rgb(_ hex: UInt32, alpha: Double) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    static func adaptive(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark, alpha: darkAlpha) : rgb(light, alpha: lightAlpha)
        })
    }
}

// MARK: - Atlas components
let panelInset: CGFloat = 14
extension View {
    func above(_ next: some View, alignment: HorizontalAlignment = .center, spacing: CGFloat = 0) -> some View {
        VStack(alignment: alignment, spacing: spacing) { TupleView((self, next)) }
    }
    func beside(_ next: some View, alignment: VerticalAlignment = .center, spacing: CGFloat? = 8, spacer: CGFloat? = nil) -> some View {
        HStack(alignment: alignment, spacing: spacing) {
            self
            if let spacer { Spacer(minLength: spacer) }
            next
        }
    }
    func betweenRules(_ palette: AppPalette) -> some View { palette.rule.above(self).above(palette.rule) }
    func atlasButton(_ palette: AppPalette) -> some View { buttonStyle(AtlasButtonStyle(palette: palette)) }
    func atlasBorder(_ palette: AppPalette) -> some View { overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) } }
    func atlasMono(_ size: CGFloat = 10.5) -> some View { font(.system(size: size, design: .monospaced)) }
    func atlasLabel(_ label: String) -> some View { accessibilityElement(children: .ignore).accessibilityLabel(label) }
    @ViewBuilder func atlasCell(_ width: CGFloat? = nil, _ alignment: Alignment = .leading) -> some View {
        if let width { frame(width: width, alignment: alignment) } else { frame(maxWidth: .infinity, alignment: alignment) }
    }
}
@MainActor extension AppPalette {
    var rule: Hairline { Hairline(palette: self) }
    var insetRule: some View { rule.padding(.horizontal, panelInset) }
    func micro(_ title: String, _ color: Color? = nil) -> MicroLabel { MicroLabel(title, palette: self, color: color) }
    func row<Content: View>(_ height: CGFloat?, spacing: CGFloat = 8, inset: CGFloat = panelInset, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: spacing, content: content).padding(.horizontal, inset).frame(height: height)
    }
    func badge<Content: View>(_ state: NodeStatus, spacing: CGFloat = 6, @ViewBuilder content: () -> Content) -> some View {
        PlotMark(color: status(state)).beside(content(), spacing: spacing)
    }
    func meter(_ fraction: Double?, _ tint: Color, own share: Double = 0) -> MeterBar {
        MeterBar(fraction: fraction ?? 0, tint: tint, track: track, ownFraction: share, ownTint: own)
    }
}
struct MicroLabel: View {
    let text: String, palette: AppPalette, color: Color?
    init(_ text: String, palette: AppPalette, color: Color? = nil) { (self.text, self.palette, self.color) = (text, palette, color) }
    var body: some View { palette.ink(text.uppercased(), 9.5, .semibold, color ?? palette.tertiary).tracking(0.8).lineLimit(1) }
}
struct Hairline: View {
    let palette: AppPalette
    var vertical = false
    var body: some View { Rectangle().fill(palette.divider).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1).accessibilityHidden(true) }
}
struct MeterBar: View {
    let fraction: Double, tint: Color, track: Color
    var ownFraction: Double = 0, ownTint: Color = .clear, height: CGFloat = 3
    var body: some View {
        GeometryReader { proxy in
            let used = min(max(fraction, 0), 1), own = min(max(ownFraction, 0), used)
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle().fill(tint).frame(width: proxy.size.width * used)
                if own > 0 { Rectangle().fill(ownTint).frame(width: proxy.size.width * own) }
            }
        }.frame(height: height).clipShape(.rect(cornerRadius: height / 2)).accessibilityHidden(true)
    }
}
struct PlotMark: View {
    let color: Color
    var size: CGFloat = 6, hollow = false
    var body: some View {
        let mark = RoundedRectangle(cornerRadius: 1.5)
        Group { if hollow { mark.strokeBorder(color, lineWidth: 1.2) } else { mark.fill(color) } }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
extension GraphicsContext {
    func atlasLine(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat, _ ink: Color, _ width: CGFloat, dash: [CGFloat] = []) {
        stroke(Path { $0.cityLine(.init(x: x, y: y), .init(x: endX, y: endY)) },
               with: .color(ink), style: StrokeStyle(lineWidth: width, dash: dash))
    }
    func atlasBox(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color, radius: CGFloat = 0) {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        fill(radius == 0 ? Path(rect) : Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
    }
}
func drawAtlasHatch(_ context: GraphicsContext, in band: CGRect, step: CGFloat, ink: Color, lineWidth: CGFloat, crossed: Bool = false) {
    var clipped = context, strokes = Path()
    clipped.clip(to: Path(band))
    for x in stride(from: band.minX - band.height, to: band.maxX, by: step) {
        strokes.cityLine(.init(x: x, y: band.maxY), .init(x: x + band.height, y: band.minY))
        if crossed { strokes.cityLine(.init(x: x, y: band.minY), .init(x: x + band.height, y: band.maxY)) }
    }
    clipped.stroke(strokes, with: .color(ink), lineWidth: lineWidth)
}
enum AppShellTimestampLabel { static let failurePrefix = "Failed ", successPrefix = "Last updated " }
@MainActor struct MenuBarStatusPresentation: Equatable {
    let text, symbolName, accessibilityLabel: String
    private static let checkingText = "Checking GPU availability"
    static let checking = Self(text: "—", symbolName: "building.2.fill", accessibilityLabel: checkingText)
}
extension MenuBarStatusPresentation {
    init(store: ClusterStore, now: Date = .now) {
        let hasCounts = store.hasLoaded && !store.snapshot.nodes.isEmpty, label: String
        text = hasCounts ? store.snapshot.menuBarAvailabilityText : "—"
        if let error = store.errorMessage {
            (symbolName, label) = ("exclamationmark.triangle", "GPU availability \(hasCounts ? "may be outdated" : "unavailable"): \(error)")
        } else if hasCounts, store.refreshState(at: now) == .stale { (symbolName, label) = ("clock.arrow.circlepath", "Last known GPU availability: \(text)") }
        else { (symbolName, label) = (Self.checking.symbolName, hasCounts ? text : Self.checkingText) }
        accessibilityLabel = store.statusPageFallbackMessage.map { "\(label) · \($0)" } ?? label
    }
}
struct MenuBarStatusLabel: View {
    let store: ClusterStore
    var body: some View {
        let status = store.menuBarStatus
        Image(systemName: status.symbolName).beside(Text(status.text).monospacedDigit(), spacing: 4).accessibilityLabel(status.accessibilityLabel)
    }
}
enum PanelViewMode: String, CaseIterable {
    case diorama, nodes, queue, router
    var title: String { rawValue.capitalized }
}
private extension NodeComputeKind {
    var title: String { rawValue.uppercased() }
}
struct PanelClock: TimelineSchedule {
    let isRunning: Bool
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        isRunning ? AnySequence(PeriodicTimelineSchedule(from: startDate, by: 1).entries(from: startDate, mode: mode)) : AnySequence(CollectionOfOne(startDate))
    }
}
struct AtlasButtonStyle: ButtonStyle {
    let palette: AppPalette
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, palette: palette) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration, palette: AppPalette
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        var body: some View {
            let active = enabled && (hovered || configuration.isPressed)
            configuration.label.background(active ? palette.elevated : .clear, in: .rect(cornerRadius: 4)).contentShape(Rectangle()).onHover { hovered = $0 }
        }
    }
}
struct AtlasCopyButton<Label: View>: View {
    let command: String, accessibilityTitle: String, palette: AppPalette
    @ViewBuilder let label: (Bool) -> Label
    @State private var copiedAt: Date?
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copiedAt = .now
        } label: { label(copiedAt != nil) }
            .atlasButton(palette).accessibilityLabel(copiedAt == nil ? accessibilityTitle : "Copied").task(id: copiedAt) {
                guard copiedAt != nil else { return }
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                copiedAt = nil
            }
    }
}
private struct PanelSegments<Value: Hashable>: View {
    let values: [Value], p: AppPalette, label: String
    @Binding var selection: Value
    var underline = false
    let title: (Value) -> String
    var body: some View {
        HStack(spacing: underline ? 12 : 4) {
            ForEach(values, id: \.self) { value in
                let selected = selection == value, ink = selected ? p.primary : underline ? p.secondary : p.tertiary
                Button { selection = value } label: {
                    p.ink(title(value), underline ? 12.5 : 11, selected ? .semibold : .medium, ink).overlay(alignment: .bottom) {
                        if selected, underline { Rectangle().fill(p.primary).frame(height: 1.5).offset(y: 2).accessibilityHidden(true) }
                    }.padding(.horizontal, underline ? 8 : 4).frame(height: underline ? 28 : 26)
                }.atlasButton(p).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

// MARK: - Panel lifecycle
struct MenuBarPanel: View {
    let store: ClusterStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var preferences: AppPreferences
    private struct PlotSelection { var selected: String?, focus: String? }
    @State private var plot = PlotSelection()
    @State private var resolvedSSHUser: (host: String, user: String?)?
    @State private var routerStore = RouterStore()
    @State private var cycle = RouterRefreshCycle()
    @State private var openRouter: OpenCityRouter
    @State private var visible = false
    private struct Request: Hashable { let path: String, query: RouterQuery?, observedAt: Date?, revision: Int }
    init(store: ClusterStore) {
        self.store = store
        preferences = store.preferences
        _openRouter = State(initialValue: OpenCityRouter { [preferences = store.preferences] in preferences.mode = .router })
    }
    private var p: AppPalette { preferences.appTheme.palette }
    private var source: ClusterSource { preferences.source }
    private var city: Bool { CityRenderBenchmark.liveDirectory != nil || preferences.mode == .diorama }
    // The first panel draw precedes AppKit's visibility notification. A
    // matching snapshot is already valid; only timers and requests need visibility.
    private var current: Bool { store.activeSource == nil || store.activeSource == source }
    private var socket: String? { preferences.refreshConfiguration.hubSource?.hubSocketPath }
    private func request(_ query: RouterQuery? = nil) -> Request? {
        guard visible, city || preferences.mode == .router, let socket, let revision = cycle.readyRevision else { return nil }
        if query != nil, city, !preferences.dioramaShowsRoute { return nil }
        return Request(path: socket, query: query, observedAt: current ? store.lastSuccessfulAt : nil, revision: revision)
    }
    private var cityRoute: CityRoute? {
        guard visible, city, preferences.dioramaShowsRoute, let socket, routerStore.answersFrom(socket),
              let estimate = routerStore.routing?.estimate, let query = routerStore.routedQuery else { return nil }
        return CityRoute(race: RouterRace(estimate: estimate, query: query), query: query)
    }
    private func refresh() {
        guard cycle.begin() else { return }
        Task { [source] in
            await store.refresh(source: source)
            cycle.finish()
        }
    }
    var body: some View {
        let host = ClusterIdentity.trimmed(preferences.sshHost), user = preferences.clusterUsername
        let lookup = visible && ClusterIdentity.trimmed(user).isEmpty ? host : "", route = request(preferences.routerQuery), ledger = request()
        let identity = ClusterIdentity(clusterUsername: user, sshHost: host, resolvedSSHUser: resolvedSSHUser?.host == host ? resolvedSSHUser?.user : nil)
        let data = PanelData(snapshot: current && store.hasLoaded ? store.snapshot : nil, identity: identity, p: p)
        VStack(spacing: 0) {
            ticking { header(data, at: $0) }
            ZStack(alignment: .bottom) {
                if city, data.empty { sceneMessage(loading: data.snapshot == nil) }
                CitySceneView(store: store, palette: p, isObscured: !city, selectedPlotID: $plot.selected, focusPlotID: $plot.focus,
                              identity: identity, route: cityRoute, canRoute: socket != nil, routerStore: routerStore, routerSocketPath: socket)
                    .environment(\.cityWindowVisible, visible).environment(\.openCityRouter, openRouter).id(source).allowsHitTesting(city).accessibilityHidden(!city)
                ZStack {
                    if !city {
                        p.rule.above(drawer(data).frame(maxWidth: .infinity, maxHeight: .infinity))
                            .background(p.surface).transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }.animation(.easeOut(duration: 0.22), value: city).allowsHitTesting(!city).accessibilityHidden(city)
            }.frame(minHeight: 360, maxHeight: .infinity).clipped()
            if city, data.waiting > 0 {
                ticking { data.queue($preferences.queueScope, entrance: true, lastKnown: current && store.refreshState(at: $0) == .stale) }
            }
            p.rule.above(footer)
        }.frame(width: 460, height: 600).background(p.background).foregroundStyle(p.primary).background(WindowVisibilityReader(isVisible: $visible))
        .task(id: route) { if let route, let query = route.query { await routerStore.route(query, socketPath: route.path) } }
        .task(id: ledger) { if let ledger { await routerStore.refreshHarness(socketPath: ledger.path) } }
        .task(id: lookup) {
            guard !lookup.isEmpty else { return }
            let user = await ClusterSSHUserCache.shared.username(for: lookup)
            if !Task.isCancelled { resolvedSSHUser = (lookup, user) }
        }.onChange(of: source) { plot = .init() }
    }
    private func ticking<Content: View>(@ViewBuilder _ content: @escaping (Date) -> Content) -> some View {
        TimelineView(PanelClock(isRunning: visible)) { content($0.date) }
    }
    @ViewBuilder private func drawer(_ data: PanelData) -> some View {
        switch preferences.mode {
        case .diorama: EmptyView()
        case .nodes: data.nodes { node in
            guard let id = CityAtlasLayout.firstPlotID(for: node) else { return }
            plot = .init(selected: id, focus: id)
            preferences.mode = .diorama
        }
        case .queue: data.queue($preferences.queueScope)
        case .router: ticking {
            RouterView(store: routerStore, socketPath: socket, sourceName: source.displayName, now: $0, palette: p,
                       preferences: preferences, onUseHub: { preferences.dataSourceKind = .hubSocket }, onRetry: refresh)
        }
        }
    }
    private func header(_ data: PanelData, at now: Date) -> some View {
        let stale = current && store.refreshState(at: now) == .stale, refreshing = visible && store.isRefreshing
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Colby cluster").font(p.display(17)).accessibilityLabel("Colby Cluster")
                Spacer(minLength: 10)
                if current {
                    // Changing freshness must not insert a new row and resize the
                    // native camera, both raster planes and every HUD constraint.
                    let transport = store.activeTransportBadge
                    let badge = transport == "Hub Live" ? "Hub · live" : transport ?? ""
                    let hidden = transport == nil && !(city && stale)
                    let warning = store.isCachedSnapshot ? "Cached snapshot · last known" : "Last known · data may be outdated"
                    let age = store.lastSuccessfulAt.map { DurationText.age(from: $0, to: now) }
                    let label = transport == nil ? warning : badge + (stale ? " · last known" : "")
                    let text = label + (age.map { " · " + $0 } ?? "")
                    let help = stale ? warning + (age.map { " · \(AppShellTimestampLabel.successPrefix)\($0) ago" } ?? "") : text
                    let health: NodeStatus = store.errorMessage != nil ? .busy : stale ? .partial : .idle
                    p.badge(health) { p.caption(text).lineLimit(1) }.help(help)
                        .frame(width: hidden ? 0 : nil).clipped().accessibilityHidden(hidden).allowsHitTesting(!hidden)
                        .accessibilityLabel(transport.map { $0 + (stale ? " · " + help : age.map { " · " + $0 } ?? "") } ?? help)
                }
                Button(action: refresh) {
                    Group {
                        if refreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").font(.system(size: 14)) }
                    }.foregroundStyle(p.secondary).frame(width: 28, height: 28)
                }.atlasButton(p).disabled(refreshing).accessibilityLabel(refreshing ? "Refreshing cluster state" : "Refresh cluster state").help("Refresh cluster state")
            }.padding(.leading, panelInset).padding(.trailing, panelInset - 5).frame(height: 37)
                .above(p.insetRule).above(data.totals).background(p.surface).above(p.rule)
            if current { ribbons(stale: stale && !city, now: now) }
        }
    }
    @ViewBuilder private func ribbons(stale: Bool, now: Date) -> some View {
        let failure = store.errorMessage, warning = store.isCachedSnapshot ? "Cached snapshot · last known" : "Last known · data may be outdated"
        let age = { (date: Date?, prefix: String) in date.map { " · \(prefix)\(DurationText.age(from: $0, to: now)) ago" } ?? "" }
        let entries = [failure, store.statusPageFallbackMessage, store.snapshot.partialSnapshotRibbonText, stale ? warning : nil].compactMap { $0 }
        if let title = entries.first {
            let failed = failure == nil ? "" : age(store.lastErrorAt, AppShellTimestampLabel.failurePrefix)
            let updated = stale ? age(store.lastSuccessfulAt, AppShellTimestampLabel.successPrefix) : ""
            p.badge(failure == nil ? .partial : .busy) {
                Text(title).font(p.text(11.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if entries.count > 1 { p.caption("+\(entries.count - 1) more").fixedSize() }
            }.padding(.horizontal, panelInset).frame(height: 25).above(p.rule).background(p.elevated)
                .accessibilityElement(children: .combine).help(([title + failed] + entries.dropFirst()).joined(separator: "\n") + updated)
        }
    }
    private func sceneMessage(loading: Bool) -> some View {
        VStack(spacing: loading ? 12 : 8) {
            if loading { ProgressView().above(p.caption("Surveying the province via \(source.displayName)", size: 12), spacing: 12) }
            else {
                Text(store.errorMessage == nil ? "No nodes reported" : "Couldn't survey the province").font(p.display(17))
                p.caption(store.errorMessage ?? "No cluster nodes were reported via \(source.displayName).", size: 12).lineLimit(3)
                Button(action: refresh) {
                    Text(store.isRefreshing ? "Retrying…" : "Retry").font(p.text(12, weight: .medium)).padding(.horizontal, 8).frame(minHeight: 26)
                }.atlasButton(p).disabled(store.isRefreshing)
            }
        }.multilineTextAlignment(.center).padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity).background(p.background)
    }
    private var footer: some View {
        HStack {
            SettingsLink { Image(systemName: "gear").frame(width: 28, height: 28) }.accessibilityLabel("Settings").help("Settings")
            Spacer()
            PanelSegments(values: PanelViewMode.allCases, p: p, label: "Panel view", selection: $preferences.mode, underline: true, title: \.title)
            Spacer()
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power").frame(width: 28, height: 28) }.accessibilityLabel("Quit Colby GPU Cluster").help("Quit Colby GPU Cluster")
        }.atlasButton(p).font(.system(size: 13)).foregroundStyle(p.secondary).padding(.horizontal, panelInset - 5).frame(height: 36).background(p.surface)
    }
}
/// Snapshot-derived values stay outside the ticking clock. A zero share still records known presence.
@MainActor private struct PanelData {
    let snapshot: ClusterSnapshot?, identity: ClusterIdentity, p: AppPalette, gpu: [PendingJob], cpu: [PendingJob]
    private var shares: [String: Int] = [:], ownGPU = 0, ownCPU = 0
    private let blockers: [String: QueueLedger.FullNodeBlocker]
    var waiting: Int { gpu.count + cpu.count }
    var published: Bool { snapshot?.queuePublished == true || waiting > 0 }
    var empty: Bool { snapshot?.nodes.isEmpty != false && snapshot?.cpuNodes.isEmpty != false }
    subscript(scope: NodeComputeKind) -> [PendingJob] { scope == .gpu ? gpu : cpu }
    init(snapshot: ClusterSnapshot?, identity: ClusterIdentity, p: AppPalette) {
        (self.snapshot, self.identity, self.p) = (snapshot, identity, p)
        let gpuJobs = snapshot?.gpuPending ?? []
        (gpu, cpu) = (gpuJobs, snapshot?.allCPUPending ?? [])
        blockers = if let snapshot, !gpuJobs.isEmpty {
            Dictionary(QueueLedger.fullNodeBlockers(snapshot: snapshot, gpu: gpuJobs).lazy.map { ($0.jobID, $0) }, uniquingKeysWith: { first, _ in first })
        } else { [:] }
        for node in [snapshot?.nodes ?? [], snapshot?.cpuNodes ?? []].joined() {
            let cores = node.kind == .cpu, allocated = cores ? node.cpu?.allocated ?? 0 : node.allocatedGPUCount
            var share: Int?
            for job in node.jobs where identity.isOwn(job.user) {
                let count = cores ? (job.nodeList == node.name ? job.cpus : nil) : job.requestedGPUCount, used = share ?? 0
                share = used + min(max(0, count ?? 0), max(0, allocated - used))
            }
            guard let share else { continue }
            shares[node.name] = share
            if cores { ownCPU += share } else { ownGPU += share }
        }
    }
    var totals: some View {
        let own = gpu.contains { identity.isOwn($0.user) } || cpu.contains { identity.isOwn($0.user) }
        let label = published ? "Queue, \(gpu.count) GPU and \(cpu.count) CPU jobs waiting" : "Queue not reported"
        return HStack(spacing: 0) {
            ForEach(NodeComputeKind.allCases, id: \.self, content: capacity)
            column("Waiting", published ? waiting : nil, published ? "\(gpu.count) gpu · \(cpu.count) cpu" : "Not reported",
                   label + (own ? ". You have a job waiting" : ""), queueHelp, own) { Color.clear.frame(height: 3).accessibilityHidden(true) }
        }.frame(height: 49)
    }
    private func column<Detail: View>(_ title: String, _ value: Int?, _ subtitle: String?, _ label: String, _ help: String, _ highlight: Bool = false,
                        @ViewBuilder detail: () -> Detail) -> some View {
        let number = Text(value?.formatted() ?? "—").font(p.display(21)).layoutPriority(1).foregroundStyle(highlight ? p.own : value == nil ? p.secondary : p.primary)
        let amount = number.beside(subtitle.map { p.caption($0, size: 12) }, alignment: .firstTextBaseline, spacing: 5).lineLimit(1).minimumScaleFactor(0.88)
        return p.micro(title).above(amount, alignment: .leading, spacing: 2).above(detail(), alignment: .leading, spacing: 2)
            .atlasCell().padding(.horizontal, panelInset).atlasLabel(label).help(help)
    }
    @ViewBuilder private func capacity(_ kind: NodeComputeKind) -> some View {
        let cores = kind == .cpu, totals = cores ? snapshot?.cpuCoreTotals : nil, unknown = cores ? 0 : snapshot?.unknownGPUs ?? 0
        let total = cores ? totals?.total ?? 0 : snapshot?.totalGPUs ?? 0, used = cores ? totals?.allocated ?? 0 : snapshot?.busyCount ?? 0
        let free = cores ? totals.map { $0.total - $0.allocated } : snapshot?.freeGPUs
        let label = free.map { "\($0) free / \(total)" + (unknown > 0 ? ", \(unknown) unknown" : "") } ?? "not reported"
        let fraction = { (n: Int) in total > 0 ? Double(n) / Double(total) : 0 }
        column(cores ? "Cores free" : "GPUs free", free, free.map { _ in "/\(total.formatted())" }, "\(kind.title), \(label)", cores ? cpuHelp : gpuHelp) {
            p.meter(fraction(used), cores ? p.cpu : p.gpu, own: fraction(cores ? ownCPU : ownGPU)).overlay(alignment: .trailing) {
                if unknown > 0, total > 0 {
                    Canvas { context, size in
                        let width = size.width * min(1, fraction(unknown))
                        let band = CGRect(x: size.width - width, y: 0, width: width, height: size.height)
                        drawAtlasHatch(context, in: band, step: 4, ink: p.status(.unknown), lineWidth: 1)
                    }.accessibilityHidden(true)
                }
            }
        }
        Hairline(palette: p, vertical: true).frame(height: 36)
    }
    private var gpuHelp: String {
        var counts: [String: (used: Int, total: Int, unknown: Int)] = [:]
        for r in (snapshot?.nodes ?? []).lazy.flatMap(\.gres) {
            let old = counts[r.gpuType] ?? (used: 0, total: 0, unknown: 0)
            counts[r.gpuType] = (old.used + (r.used ?? 0), old.total + r.count, old.unknown + (r.used == nil ? r.count : 0))
        }
        let summary = counts.sorted { $0.key < $1.key }.map { type, count in
            if count.unknown > 0, count.unknown == count.total { return "\(type) unknown" }
            return "\(type) \(count.used)/\(count.total)" + (count.unknown > 0 ? " (\(count.unknown) unknown)" : "")
        }.joined(separator: " · ")
        let details = summary.isEmpty ? "GPU nodes not in this snapshot" : summary
        return snapshot?.topologyFingerprint.map { "\(details)\nTopology SHA-256: \($0)" } ?? details
    }
    private var cpuHelp: String {
        guard let nodes = snapshot?.cpuNodes, !nodes.isEmpty else { return "CPU nodes not in this snapshot" }
        return nodes.prefix(6).map { "\($0.name): \($0.cpu?.text ?? "—") cores allocated" }.joined(separator: "\n")
    }
    private var queueHelp: String {
        let qualifier = snapshot?.jobsScope.map { $0 == "cluster_queue" ? "" : " visible" } ?? ""
        let visibility = published ? "\(gpu.count) GPU · \(cpu.count) CPU\(qualifier) pending" : "Queue not reported"
        guard let leases = snapshot?.leases else { return visibility }
        let counts = leases.reduce(into: [String: Int]()) { $0[$1.state, default: 0] += 1 }
        let states = counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        return "\(visibility)\n\(counted(leases.count, "harness lease"))" + (states.isEmpty ? "" : " · \(states)")
    }
    func nodes(onSelect: @escaping (ClusterNode) -> Void) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) { ForEach(NodeComputeKind.allCases, id: \.self) { section($0, onSelect) } }.padding(.bottom, 6)
        }
    }
    private func section(_ kind: NodeComputeKind, _ select: @escaping (ClusterNode) -> Void) -> some View {
        let cores = kind == .cpu, nodes = (cores ? snapshot?.cpuNodes ?? [] : snapshot?.nodes ?? []).sorted {
            let lhs = cores ? 0 : GPUTier.rank(for: $0.profile), rhs = cores ? 0 : GPUTier.rank(for: $1.profile)
            return lhs == rhs ? ClusterNode.nameOrder($0, $1) : lhs < rhs
        }
        let counts = cores ? (snapshot?.cpuCoreTotals.map { "\(($0.total - $0.allocated).formatted()) of \($0.total.formatted()) cores free" }
            ?? "— cores free") : "\(snapshot?.freeGPUs ?? 0) of \(snapshot?.totalGPUs ?? 0) free"
        return Section {
            if nodes.isEmpty { p.caption("No \(kind.title) nodes reported", size: 12).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.horizontal, panelInset) }
            ForEach(nodes) { nodeRow($0, select) }
        } header: {
            p.micro("\(kind.title) nodes").beside(p.caption(counts), spacing: nil, spacer: 8).frame(height: 29).above(p.rule)
                .padding(.horizontal, panelInset).background(p.surface).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        }
    }
    private func nodeRow(_ node: ClusterNode, _ select: @escaping (ClusterNode) -> Void) -> some View {
        let cores = node.kind == .cpu, allocated = cores ? node.cpu?.allocated : node.allocatedGPUCount, total = cores ? node.cpu?.total : node.totalGPUCount
        let status: NodeStatus = !cores && node.status != .drain && node.unknownGPUCount > 0 && node.unknownGPUCount == total ? .unknown : node.status
        let available = status != .unknown && status != .drain, own = shares[node.name], denominator = max(0, total ?? 0)
        let fraction = denominator > 0 && available ? allocated.map { Double($0) / Double(denominator) } : nil
        let value = fraction == nil ? "—" : "\(allocated ?? 0)/\(denominator)\(cores ? "c" : "")"
        return Button { select(node) } label: {
            p.badge(status, spacing: 8) {
                Text(node.name).font(p.text(13, weight: .semibold)).atlasCell(43)
                p.caption(InspectorText.hardware(node), size: 12).atlasCell()
                p.caption(own == nil ? "" : "you", tint: p.own).atlasCell(24, .trailing).accessibilityHidden(own == nil)
                Group {
                    if available { p.meter(fraction, cores ? p.cpu : p.gpu, own: fraction == nil ? 0 : Double(own ?? 0) / Double(denominator)) }
                    else { p.caption(status == .drain ? "Draining" : "Unknown", tint: p.status(status)) }
                }.atlasCell(110)
                p.caption(value, size: 12).atlasCell(64, .trailing)
            }.lineLimit(1).opacity(available ? 1 : 0.6).padding(.horizontal, panelInset).frame(height: 30)
        }.atlasButton(p).accessibilityHint("\(node.stateLabel). Show this node in the diorama.").help("\(node.stateLabel) · \(node.freeInText)")
    }
    private static let reasons = ["ReqNodeNotAvail": "Node unavailable", "PartitionConfig": "Partition config",
                                  "PartitionDown": "Partition down", "DependencyNeverSatisfied": "Unmet dependency"]
    func queue(_ selection: Binding<NodeComputeKind>, entrance: Bool = false, lastKnown: Bool = false) -> some View {
        let scope = selection.wrappedValue, jobs = self[scope]
        return VStack(alignment: .leading, spacing: 0) {
            if entrance { p.rule }
            p.row(entrance ? 26 : 34, spacing: entrance ? 7 : 10) {
                p.micro("Waiting")
                if lastKnown { p.caption("last known") }
                if entrance { Spacer(minLength: 8) }
                PanelSegments(values: NodeComputeKind.allCases, p: p, label: "Queue scope", selection: selection) { "\($0.title) \(self[$0].count)" }
                if !entrance { Spacer(minLength: 8) }
                if !entrance, published { p.caption("\(jobs.count.formatted()) \(jobs.count == 1 ? "job" : "jobs")") }
            }
            if !entrance { p.insetRule }
            if jobs.isEmpty {
                let text = published ? "No \(scope.title) jobs waiting" : "Queue not reported"
                if entrance { p.caption(text).padding(.horizontal, panelInset).frame(height: 19) }
                else { p.caption(text + ".", size: 12).frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else if entrance {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(jobs) { job in
                            if job.id != jobs.first?.id { Hairline(palette: p, vertical: true).frame(height: 11) }
                            row(job, identity.isOwn(job.user), scope, entrance: true)
                        }
                    }.padding(.horizontal, panelInset)
                }.scrollIndicators(.hidden).frame(height: 19).mask(alignment: .trailing) {
                    Rectangle().beside(LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 10), spacing: 0)
                }
            } else {
                ScrollView {
                    let own = jobs.filter { identity.isOwn($0.user) }, peers = own.isEmpty ? jobs : jobs.filter { !identity.isOwn($0.user) }
                    LazyVStack(spacing: 0) {
                        ForEach(own) { row($0, true, scope) }
                        if !own.isEmpty, !peers.isEmpty { p.insetRule }
                        ForEach(peers) { row($0, false, scope) }
                    }.padding(.vertical, 4)
                }
            }
        }.background(p.surface)
    }
    private func row(_ job: PendingJob, _ own: Bool, _ scope: NodeComputeKind, entrance: Bool = false) -> some View {
        let reason = Self.reasons[job.reason], stuck = !entrance && scope == .cpu && reason != nil, limit = DurationText.compact(job.limitSeconds)
        let blocker = scope == .gpu ? blockers[job.id] : nil
        return VStack(alignment: .leading, spacing: 0) {
            p.row(entrance ? nil : 28, spacing: entrance ? 5 : 8, inset: entrance ? 0 : panelInset) {
                if own, entrance { PlotMark(color: p.own, hollow: true) }
                p.ink(job.user, entrance ? 11 : 13, own ? .semibold : .medium, own ? p.own : p.primary)
                    .frame(width: entrance ? nil : 90, alignment: .leading).accessibilityLabel(own ? "\(job.user), your job" : job.user)
                if entrance {
                    p.caption(job.name).frame(maxWidth: blocker == nil ? nil : 92, alignment: .leading)
                    if let blocker { QueueBlockerReadout(blocker: blocker, palette: p).fixedSize() }
                    else { p.caption(reason ?? job.reason, tint: p.tertiary).accessibilityLabel(job.reason) }
                } else {
                    Text(job.name).truncationMode(.middle).atlasCell()
                    Text(InspectorText.job(gpuRequests: job.gpuRequests, cpus: job.cpus, memoryMB: job.memoryMB) ?? "").atlasCell(75, .trailing)
                    p.caption(reason ?? job.reason).minimumScaleFactor(0.88).atlasCell(96).accessibilityLabel(stuck ? "May be stuck: \(job.reason)" : job.reason)
                    Text(DurationText.spaced(limit)).minimumScaleFactor(0.7).atlasCell(44, .trailing)
                }
            }.font(p.text(12)).foregroundStyle(p.secondary).lineLimit(1)
            if !entrance, let blocker { QueueBlockerReadout(blocker: blocker, palette: p).padding(.horizontal, panelInset).padding(.bottom, 4) }
        }.overlay(alignment: .leading) {
            if own, !entrance { Rectangle().fill(p.own).frame(width: 2).accessibilityHidden(true) }
        }.accessibilityElement(children: .combine).help("\(job.name) — \(job.reason) — limit \(limit)" + (stuck ? " · May be stuck" : ""))
    }
}

struct QueueBlockerReadout: View {
    let blocker: QueueLedger.FullNodeBlocker, palette: AppPalette
    var body: some View {
        palette.caption(blocker.text, tint: palette.primary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .help("\(blocker.host) · \(blocker.text)")
    }
}

// MARK: - Diorama inspector
struct CityHUDModel {
    struct Meter: Identifiable {
        enum Kind: String { case gpu = "GPU", vram = "VRAM", cpu = "CPU", hostRAM = "Host RAM" }
        let kind: Kind, fraction: Double?, value: String
        var id: Kind { kind }
        var label: String { kind.rawValue }
        init(_ kind: Kind, allocated: Double?, total: Double?) {
            self.kind = kind
            if let allocated, let total, total > 0 {
                fraction = allocated / total
                value = kind == .vram || kind == .hostRAM ? "\(InspectorText.gibibytes(allocated)) / \(InspectorText.gibibytes(total)) GB"
                    : String(format: "%.0f / %.0f", allocated, total)
            } else { (fraction, value) = (nil, "—") }
        }
        init(_ kind: Kind, allocation: SchedulerAllocation?) { self.init(kind, allocated: allocation?.allocated.map(Double.init), total: allocation?.total.map(Double.init)) }
    }
    struct JobRow: Identifiable {
        let id, user, name: String, requestText: String?, remainingText: String, timingDetail: String, progress: Double?
    }
    private static let uses: [CityMode: String] = [.vacant: "Vacant", .closed: "Unavailable", .unknown: "Usage unknown"]
    let nodeName, hardwareText, statusText, stateLabel, command: String
    let plotContext: (caption: String, detail: String)?, partitionText: String?, unavailabilityReason: String?, statusKey: NodeStatus
    let meters: [Meter], ownJobs: [JobRow], otherJobs: [JobRow], isVacant: Bool
    init(plot: CityPlot, sshHost: String, identity: ClusterIdentity, telemetry: GPUNodeTelemetry?) {
        let node = plot.node, gpu = node.kind == .gpu, unknown = gpu ? node.unknownGPUCount : 0
        (nodeName, hardwareText, statusText, stateLabel, isVacant) = (node.name, InspectorText.hardware(node), node.freeInText, node.stateLabel, plot.mode == .vacant)
        partitionText = !gpu && !node.partitions.isEmpty ? "Partition \(node.partitions.joined(separator: ", "))" : nil
        statusKey = node.acceptsAllocations && unknown > 0 ? (unknown == node.totalGPUCount ? .unknown : .partial) : node.status
        if gpu, let resource = plot.gres {
            let use = Self.uses[plot.mode, default: "Allocated"]
            let position = plot.gpuCount > 1 ? "Plot \(plot.gpuIndex)/\(plot.gpuCount)" : "Plot"
            let detail = switch plot.bindingConfidence {
            case .schedulerConfirmed: "Scheduler device index \(plot.gpuIndex - 1)."
            case .deterministicEstimate: "The scheduler reports a host assignment, not a physical GPU for this job."
            case .hostOnly: "Host capacity only. No job is bound to this device."
            }
            plotContext = ("\(position) · \(use) · \(plot.bindingConfidence.label)", "\(resource.gpuType) · \(use)\n\(detail)")
        } else { plotContext = nil }
        var usage: [Meter] = [], own: [JobRow] = [], peers: [JobRow] = []
        if gpu {
            let count: Int? = node.status == .unknown ? nil : node.gres.reduce(0 as Int?) { sum, item in sum.flatMap { total in item.used.map { total + $0 } } }
            usage.append(Meter(.gpu, allocated: count.map(Double.init), total: Double(node.totalGPUCount)))
            if let slot = telemetry?.reading(for: plot) { usage.append(Meter(.vram, allocated: slot.memoryUsedMiB, total: slot.memoryTotalMiB)) }
        }
        usage.append(Meter(.cpu, allocation: node.cpu))
        usage.append(Meter(.hostRAM, allocation: node.memoryMB))
        for job in node.jobs {
            let mine = identity.isOwn(job.user)
            let request = InspectorText.job(gpuRequests: gpu ? job.gpuRequests : nil, cpus: job.cpus, memoryMB: job.memoryMB, includesGPUCores: mine)
            let row = JobRow(id: job.id, user: job.user, name: job.name, requestText: request, remainingText: job.remainingSeconds.map(DurationText.compact) ?? "—",
                             timingDetail: Self.jobTimingDetail(job, includesGPURequests: gpu), progress: job.progress)
            if mine { own.append(row) } else { peers.append(row) }
        }
        (meters, ownJobs, otherJobs) = (usage, own, peers)
        func quote(_ value: String) -> String { "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'" }
        let safeNode = node.name.wholeMatch(of: #/[a-zA-Z0-9._-]+/#) != nil ? node.name : quote(node.name)
        let remote = gpu ? "sinfo -p gpu -N -h" : "sinfo -p normal -n \(safeNode) -N -h"
        command = "ssh \(quote(sshHost)) \(quote(remote))"
        unavailabilityReason = switch node.status {
        case .drain: node.stateLabel
        case .unknown: node.state.isEmpty ? "Scheduler did not report a state" : "Unrecognized scheduler state: \(node.stateLabel)"
        default: nil
        }
    }
    static func jobTimingDetail(_ job: ClusterJob, includesGPURequests: Bool = true) -> String {
        let limit = job.limitSeconds.positive.map { "\(DurationText.compact($0)) wall-clock limit" }
        let timing = "\(job.elapsedSeconds.map(DurationText.compact) ?? "Unknown time") elapsed · \(limit ?? "no time limit reported")"
        guard includesGPURequests, let count = job.requestedGPUCount.positive else { return timing }
        return "\(timing) · requests \(counted(count, "GPU"))"
    }
}
enum InspectorText {
    static func hardware(_ node: ClusterNode) -> String {
        node.kind == .cpu ? cpu(node.cpu?.total, node.memoryMB?.total) ?? "CPU" : "\(node.gpuCount)× \(short(node.profile, node.gpuType))"
    }
    static func job(gpuRequests: [JobGPURequest]?, cpus: Int?, memoryMB: Int?, includesGPUCores: Bool = false) -> String? {
        var count = 0, label: String?
        for request in gpuRequests ?? [] where request.count > 0 {
            let type = request.type.map { short(GPUHardwareProfile.lookup($0).profile, $0) } ?? "GPU"
            label = count == 0 || label == type ? type : "GPU"
            count += request.count
        }
        guard let label else { return cpu(cpus, memoryMB) }
        return "\(count) \(label)" + (includesGPUCores ? cores(cpus).map { " · \($0)" } ?? "" : "")
    }
    private static func short(_ profile: String, _ fallback: String) -> String {
        GPUTier(rawValue: profile).flatMap { $0 == .other ? nil : $0.shortLabel } ?? fallback
    }
    static func gibibytes(_ mib: Double) -> String { String(format: "%.0f", (mib / 1024).rounded()) }
    private static func cores(_ count: Int?) -> String? { count.positive.map { "\($0)c" } }
    private static func cpu(_ cpus: Int?, _ memoryMB: Int?) -> String? {
        let memory = memoryMB.positive.map { "\(gibibytes(Double($0)))G" }
        guard let cores = cores(cpus) else { return memory }
        return memory.map { "\(cores) · \($0)" } ?? cores
    }
}
struct GPUTelemetrySummaryView: View {
    let snapshot: GPUTelemetrySnapshot, plot: CityPlot, palette: AppPalette, now: Date
    var body: some View {
        let node = snapshot.nodes[plot.node.name], reading = node?.reading(for: plot), sampledAt = reading == nil ? nil : snapshot.sampledAt
        let freshness = reading == nil ? GPUTelemetryFreshness.unavailable : snapshot.freshness(at: now), error = snapshot.readError
        let status = Self.sampleStatusText(freshness: freshness, sampledAt: sampledAt, now: now)
        let sample = Self.compactSampleText(freshness: freshness, sampledAt: sampledAt, now: now, forInspector: true)
        let scope = reading?.isDeviceReading == true ? "GPU #\(plot.gpuIndex - 1)" : "Host", metrics = Self.metricRows(reading, node: node)
        let utilization = reading?.utilizationPercent.map { String(format: "%.0f%% util", $0) }, warning = error == nil ? nil : "Source unreadable"
        let display = [reading == nil ? "No sample for this slot" : "\(scope) · \(sample)", warning, utilization].compactMap { $0 } + metrics.map(\.value)
        let details = [status, utilization ?? "Utilization unavailable"] + metrics.map { "\($0.label): \($0.value)" } + [warning].compactMap { $0 }
        let help = ["\(plot.node.name) · \(scope) · \(plot.bindingConfidence.label)"] + details + [error].compactMap { $0 }
        palette.caption(display.joined(separator: " · "), tint: freshness == .fresh && error == nil ? palette.secondary : palette.tertiary)
            .lineLimit(1).minimumScaleFactor(0.83).atlasCell().help(help.joined(separator: "\n"))
            .accessibilityLabel("Measured \(scope) telemetry for \(plot.node.name). \(details.joined(separator: ". "))")
    }
    static func tint(_ freshness: GPUTelemetryFreshness, palette: AppPalette, hasReadError: Bool = false) -> Color {
        palette.status(hasReadError || freshness == .unavailable ? .unknown : freshness == .fresh ? .idle : .partial)
    }
    static func sampleStatusText(freshness: GPUTelemetryFreshness, sampledAt: Date?, now: Date) -> String {
        guard let sampledAt else { return "No sample time reported — measurement unknown" }
        return "\(freshness == .fresh ? "Current" : freshness == .stale ? "Last known" : "Not current") · sampled \(ageText(sampledAt: sampledAt, now: now))"
    }
    static func compactSampleText(freshness: GPUTelemetryFreshness, sampledAt: Date?, now: Date, forInspector: Bool = false) -> String {
        guard let sampledAt else { return "No sample" }
        guard freshness != .unavailable else { return "Not current" }
        return (freshness == .fresh ? "Live" : "Last known") + (forInspector ? " " : " · ") + ageText(sampledAt: sampledAt, now: now, spaced: forInspector)
    }
    static func ageText(sampledAt: Date, now: Date, spaced: Bool = false) -> String {
        let seconds = now.timeIntervalSince(sampledAt), compact = DurationText.compact(Int(abs(seconds)))
        return (spaced ? DurationText.spaced(compact) : compact) + (seconds < 0 ? " ahead of this Mac's clock" : " ago")
    }
    static func metricRows(_ slot: SlotTelemetry?, node: GPUNodeTelemetry?) -> [(label: String, value: String)] {
        guard let slot else { return [] }
        var rows: [(String, String)] = []
        if let watts = slot.powerDrawWatts { rows.append(("Power", "\(watts.formatted(.number.precision(.fractionLength(0)))) W")) }
        if !slot.isDeviceReading, let node {
            if slot.powerDrawWatts == nil, let power = node.reportedPower { rows.append(("Reported power", String(format: "%.0f W (%d/%d GPUs)", power.watts, power.count, node.deviceCount))) }
            if node.isPartial { rows.append(("Utilization coverage", "\(node.reportingDeviceCount)/\(node.deviceCount) GPUs")) }
            if let m = node.reportedMemory, m.count < node.deviceCount {
                rows.append(("Reported VRAM", String(format: "%.0f%% VRAM (%d/%d GPUs)", 100 * m.used / m.total, m.count, node.deviceCount)))
            }
        }
        if let temp = slot.temperatureCelsius { rows.append((slot.isDeviceReading ? "Temperature" : "Peak temp", String(format: "%.0f °C", temp))) }
        return rows
    }
}
private struct InspectorColumn: Layout {
    let maximumHeight: CGFloat
    private func measure(_ width: CGFloat, _ views: Subviews) -> (facts: CGFloat, jobs: CGFloat, command: CGFloat, total: CGFloat) {
        let ideal = ProposedViewSize(width: width, height: nil), facts = views[0].sizeThatFits(ideal).height
        let command = views.count == 3 ? views[2].sizeThatFits(ideal).height : 0, fixed = facts + 8 + (views.count == 3 ? command + 8 : 0)
        let jobs = min(views[1].sizeThatFits(ideal).height, max(0, maximumHeight - fixed))
        return (facts, jobs, command, fixed + jobs)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews[0].sizeThatFits(.unspecified).width
        return CGSize(width: width, height: measure(width, subviews).total)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(bounds.width, subviews)
        var y = bounds.minY
        for i in subviews.indices {
            let h = i == 0 ? sizes.facts : i == 1 ? sizes.jobs : sizes.command
            subviews[i].place(at: .init(x: bounds.minX, y: y), anchor: .topLeading, proposal: .init(width: bounds.width, height: h))
            y += h + 8
        }
    }
}
struct CityHUDView: View {
    static let cardWidth: CGFloat = 272
    let plot: CityPlot, isStale: Bool
    var lastSuccessfulAt: Date?
    let sshHost: String, palette: AppPalette, identity: ClusterIdentity, availableHeight: CGFloat
    var gpuTelemetry: GPUTelemetrySnapshot = .empty, showsSSHCommand = true, showsTelemetry = true, now = Date.now
    var activity: String?
    var blocker: QueueLedger.FullNodeBlocker?
    var scheduler: ClusterSnapshot?
    let onDismiss: () -> Void
    @State private var expanded = false
    private var p: AppPalette { palette }
    var body: some View {
        let telemetry = showsTelemetry && plot.node.kind == .gpu, fresh = telemetry && gpuTelemetry.freshness(at: now) == .fresh
        let model = CityHUDModel(plot: plot, sshHost: sshHost, identity: identity, telemetry: fresh ? gpuTelemetry.nodes[plot.node.name] : nil), jobs = jobList(model)
        InspectorColumn(maximumHeight: max(0, availableHeight - 44)) {
            VStack(alignment: .leading, spacing: 7) {
                header(model)
                if isStale {
                    let age = lastSuccessfulAt.map { GPUTelemetrySummaryView.ageText(sampledAt: $0, now: now, spaced: true) }
                    p.badge(.partial, spacing: 5) { p.caption("Scheduler stale · \(age ?? "last update unknown")").lineLimit(1) }
                }
                p.rule.above(VStack(spacing: 5) { ForEach(model.meters, content: meter) }, alignment: .leading, spacing: 7)
                if let activity { p.caption(activity, tint: p.primary).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                if let blocker { QueueBlockerReadout(blocker: blocker, palette: p) }
                if telemetry { GPUTelemetrySummaryView(snapshot: gpuTelemetry, plot: plot, palette: p, now: now) }
                p.rule
            }
            ViewThatFits(in: .vertical) {
                jobs.fixedSize(horizontal: false, vertical: true)
                ScrollView { jobs }
            }
            if showsSSHCommand { copy(model.command) }
        }.padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 11).frame(width: Self.cardWidth)
            .background(p.surface, in: .rect(cornerRadius: 8, style: .continuous)).shadow(color: .black.opacity(0.22), radius: 14, y: 6).foregroundStyle(p.primary)
            .accessibilityElement(children: .contain).accessibilityLabel("\(model.nodeName) inspector").onChange(of: plot.id) { expanded = false }
    }
    private func header(_ model: CityHUDModel) -> some View {
        let prefix = "Allocated · ", allocated = model.statusText.hasPrefix(prefix), detail = allocated ? String(model.statusText.dropFirst(prefix.count)) : model.statusText
        return VStack(alignment: .leading, spacing: 3) {
            let close = Button(action: onDismiss) { Image(systemName: "xmark").font(.system(size: 13)).foregroundStyle(p.secondary).frame(width: 26, height: 26) }
            Text(model.nodeName).font(p.display(20)).layoutPriority(1).beside(p.caption(model.hardwareText, size: 12), alignment: .firstTextBaseline)
                .lineLimit(1).beside(close.atlasButton(p).accessibilityLabel("Dismiss inspector").padding(.trailing, -4), spacing: 6, spacer: 0)
            p.badge(model.statusKey, spacing: 5) {
                Text(allocated ? "Allocated" : model.stateLabel).foregroundStyle(p.primary).fixedSize()
                Text("· \(detail)").foregroundStyle(p.secondary)
            }.font(p.text(11)).lineLimit(1).minimumScaleFactor(0.9).atlasLabel("\(model.stateLabel). \(model.statusText)")
                .help(model.unavailabilityReason ?? "\(model.stateLabel) · \(model.statusText)")
            if let partition = model.partitionText { p.caption(partition, tint: p.tertiary).lineLimit(1).help(partition) }
            if let context = model.plotContext { p.caption(context.caption, tint: p.tertiary).lineLimit(1).help(context.detail) }
        }
    }
    private func meter(_ item: CityHUDModel.Meter) -> some View {
        HStack(spacing: 8) {
            p.caption(item.kind == .hostRAM ? "RAM" : item.label).atlasCell(38).accessibilityLabel(item.label)
            p.meter(item.fraction, item.kind == .gpu || item.kind == .vram ? p.gpu : p.cpu)
            Text(item.value).lineLimit(1).minimumScaleFactor(0.85).atlasCell(91, .trailing)
        }.font(p.text(11)).accessibilityElement(children: .combine)
    }
    private func deepRows() -> [String] {
        var lines = [String]()
        func row(_ title: String, _ pieces: String?...) {
            let values = pieces.compactMap { $0 }
            if !values.isEmpty { lines.append(title + "  " + values.joined(separator: " · ")) }
        }
        if showsTelemetry, gpuTelemetry.freshness(at: now) == .fresh,
           let host = gpuTelemetry.nodes[plot.node.name], host.reading(for: plot)?.isDeviceReading == true,
           let d = host.device(at: plot.gpuIndex - 1) {
            func bandwidth(_ tx: Double?, _ rx: Double?, _ label: String) -> String? {
                guard tx != nil || rx != nil else { return nil }
                return String(format: "%.1f GB/s ", ((tx ?? 0) + (rx ?? 0)) / 1e9) + label
            }
            let i = plot.gpuIndex - 1, peers = host.peers?.count { $0.a == i || $0.b == i }
            row("Interconnect", bandwidth(d.nvlinkTxBps, d.nvlinkRxBps, "NVLink"), bandwidth(host.fabricTxBps, host.fabricRxBps, "fabric"),
                peers.map { counted($0, "peer") })
            let mask = d.throttleMask ?? 0
            row("Clock", d.clockMHz.map { Int($0).formatted() + (d.clockMaxMHz.map { " / " + Int($0).formatted() } ?? "") + " MHz" },
                mask & 0x60 != 0 ? "thermal" : nil, mask & 4 != 0 ? "power cap" : nil, mask & 0x88 != 0 ? "hardware slowdown" : nil)
            if let ecc = d.eccUncorrected, ecc > 0 { row("ECC", "\(Int(ecc)) uncorrected") }
            if let type = d.archetype ?? d.apps?.max(by: { ($0.usedMiB ?? 0) < ($1.usedMiB ?? 0) })?.archetype {
                let name = switch type { case .serve: "serving"; case .train: "training"; case .eval: "evaluating"; case .other: "other" }
                row("Workload", name)
            }
        }
        for job in plot.node.jobs where job.holdsAllocation {
            if let e = job.efficiency {
                if let rss = e.rssMB, let request = e.reqMemMB { row("Memory", String(format: "%.1f of %.1f GB requested", rss / 1024, request / 1024)) }
                row("CPU", e.cpuEfficiency.map { String(format: "%.0f %% efficient", $0 * 100) })
                row("Disk", e.diskWriteBps.map { String(format: "%.1f MB/s write", $0 / 1e6) },
                    e.diskReadBps.map { String(format: "%.1f MB/s read", $0 / 1e6) })
                row("Restarts", e.restarts.map(String.init))
            }
            let lease = scheduler?.leases?.first { $0.jobID == job.id }
            if let lease {
                row("Stage", lease.stage, lease.lastExitCode.map { $0 == 0 ? "passed" : "failed (exit \($0))" }
                    ?? lease.stageProgress.map { String(format: "%.0f %%", $0 * 100) })
            }
            if let edge = scheduler?.pending.lazy.flatMap({ DependencyEdge.parse($0.dependency) }).first(where: { $0.jobID == job.id }) {
                row("Successor", "queued (\(edge.kind.rawValue))")
            } else if lease?.successorJobID != nil { row("Successor", "queued") }
        }
        return lines
    }
    private func jobList(_ model: CityHUDModel) -> some View {
        let rows = deepRows()
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(rows.indices, id: \.self) { i in
                p.caption(rows[i], tint: p.primary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            jobs(model.ownJobs, own: true)
            jobs(model.otherJobs, own: false)
            if model.ownJobs.isEmpty, model.otherJobs.isEmpty {
                let caption = p.caption(model.isVacant ? "No jobs on this plot" : Self.emptyJobs[model.statusKey, default: "Not reported"])
                p.micro("Jobs").accessibilityAddTraits(.isHeader).beside(caption, spacing: nil, spacer: 8)
            }
        }
    }
    private static let emptyJobs: [NodeStatus: String] = [.drain: "None reported", .unknown: "Unknown", .idle: "None"]
    @ViewBuilder private func jobs(_ rows: [CityHUDModel.JobRow], own: Bool) -> some View {
        if !rows.isEmpty {
            let title = own ? "Yours" : "Others", hidden = rows.count - 3
            p.micro(title).accessibilityAddTraits(.isHeader).accessibilityLabel(own ? title : "\(title) (\(rows.count))")
            VStack(spacing: 0) { ForEach(rows.prefix(own || expanded ? rows.count : 3)) { job($0, own) } }
            if !own, hidden > 0 {
                Button { expanded.toggle() } label: { p.caption(expanded ? "Show fewer" : "Show \(hidden) more").padding(.horizontal, 5).frame(height: 26) }.atlasButton(p)
            }
        }
    }
    private func job(_ job: CityHUDModel.JobRow, _ own: Bool) -> some View {
        HStack(spacing: 4) {
            p.ink(own ? job.name : "\(job.user) · \(job.name)", 11, own ? .semibold : .regular, own ? p.primary : p.secondary)
                .accessibilityLabel(own ? "You, \(job.name)" : "\(job.user), \(job.name)").truncationMode(.middle).minimumScaleFactor(0.84).atlasCell()
            if let request = job.requestText { p.caption(request, size: 10, tint: p.tertiary).lineLimit(1).help(request).frame(maxWidth: 83, alignment: .trailing).fixedSize() }
            p.meter(job.progress, own ? p.own : p.secondary).frame(width: 42)
            p.caption(DurationText.spaced(job.remainingText)).minimumScaleFactor(0.82).atlasCell(31, .trailing)
                .accessibilityLabel(job.remainingText == "—" ? "Remaining time unknown" : "\(job.remainingText) wall-clock limit left")
        }.lineLimit(1).frame(height: 26).help("\(job.user) · \(job.name)\n\(job.timingDetail)").accessibilityElement(children: .combine)
    }
    private func copy(_ command: String) -> some View {
        AtlasCopyButton(command: command, accessibilityTitle: "Copy status command", palette: p) { copied in
            let icon = Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 13, weight: .regular))
            Text(copied ? "Copied" : command).atlasMono(11).truncationMode(.middle).lineLimit(1).beside(icon, spacing: 7, spacer: 0)
                .padding(.horizontal, 7).frame(height: 26).foregroundStyle(p.secondary)
        }.id(plot.id).background(p.elevated, in: .rect(cornerRadius: 4)).help(command)
    }
}

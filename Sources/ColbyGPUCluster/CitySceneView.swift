import AppKit
import SwiftUI

enum CityBubbleTiming {
    static let lifetime: TimeInterval = 4
    static let fadeDuration: TimeInterval = 0.5
    static func opacity(shownAt: Date, now: Date) -> Double {
        let age = now.timeIntervalSince(shownAt)
        guard age >= 0, age < lifetime else { return 0 }
        return min(1, max(0, (lifetime - age) / fadeDuration))
    }
}
enum CityTooltipLayout {
    static func plate(anchoredAt point: CGPoint, canvasSize: CGSize, avoiding hud: [CGRect] = [],
                      measure: (CGFloat) -> CGSize) -> CGRect? {
        let screen = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 4, dy: 4)
        guard screen.width > 14, screen.height >= 22 else { return nil }
        var regions = [screen]
        for obstacle in hud {
            let blocked = obstacle.insetBy(dx: -4, dy: -4)
            regions = regions.flatMap { region -> [CGRect] in
                let cut = region.intersection(blocked)
                guard !cut.isEmpty else { return [region] }
                return [
                    CGRect(x: region.minX, y: region.minY, width: cut.minX - region.minX, height: region.height),
                    CGRect(x: cut.maxX, y: region.minY, width: region.maxX - cut.maxX, height: region.height),
                    CGRect(x: region.minX, y: region.minY, width: region.width, height: cut.minY - region.minY),
                    CGRect(x: region.minX, y: cut.maxY, width: region.width, height: region.maxY - cut.maxY),
                ].filter { $0.width > 14 && $0.height >= 22 }
            }
        }
        var best: CGRect?
        var bestCost = CGFloat.infinity
        var measurements: [CGFloat: CGSize] = [:]
        for region in regions {
            let width = min(380, region.width)
            let size = measurements[width] ?? measure(width)
            measurements[width] = size
            guard size.width <= region.width, size.height <= region.height else { continue }
            for below in [false, true] {
                let x = min(max(region.minX, point.x + 8), region.maxX - size.width)
                let desiredY = below ? point.y + 8 : point.y - size.height - 4
                let y = min(max(region.minY, desiredY), region.maxY - size.height)
                let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
                let dx = max(rect.minX - point.x, point.x - rect.maxX, 0)
                let dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
                let coversAnchor = rect.insetBy(dx: -2, dy: -2).contains(point)
                let cost = hypot(dx, dy) + (rect.maxY <= point.y - 4 ? 0 : 8)
                    + (coversAnchor ? 36 : 0) + (below ? 0.5 : 0)
                if cost < bestCost { bestCost = cost; best = rect }
            }
        }
        return best
    }
}

private final class HoverState { var point: CGPoint? }

private enum TooltipObstacles: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static let space = "city-tooltip-hud"
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    func avoidsCityTooltip() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: TooltipObstacles.self,
                    value: [proxy.frame(in: .named(TooltipObstacles.space))])
                    .allowsHitTesting(false)
            }
        }
    }

    func cityChrome(at alignment: Alignment) -> some View {
        background(CitySceneScrollOccluder()).avoidsCityTooltip()
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    func cityTab(_ palette: AppPalette, radius: CGFloat = 6) -> some View {
        let plate = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(palette.sceneChip, in: plate)
            .overlay(plate.strokeBorder(palette.sceneForeground.opacity(0.16), lineWidth: 0.5))
    }
}

enum CityTooltipStyle {
    static let foreground = Foreground.paper
    enum Foreground {
        case paper
        var color: Color { CalmCityStyle.paper.color }
    }
}

enum CityRenderPolicies {
    static func shadowCasterCount(buildingCount: Int, band _: ZoomBand) -> Int {
        max(0, buildingCount)
    }
    static func canDrawWaterShimmer(_ river: [(CGFloat, CGFloat)]) -> Bool { river.count >= 2 }
    nonisolated(unsafe) static var viewportCulling = true
}

enum CityDensity {
    static let stageCount = 10
    static func stage(progress: Double?) -> Int {
        guard let progress, progress.isFinite, progress > 0 else { return 0 }
        return Int(min(1, progress) * Double(stageCount))
    }
    static func stage(for node: ClusterNode) -> Int {
        let progressStage = stage(progress: node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.progress).max())
        return progressStage.clamped(to: CityRuntimeEra(node: node).stages)
    }
    static func isRevealed(_ revealStage: Int, at stage: Int) -> Bool {
        revealStage <= stage
    }
    static func revealStage(index: Int, baseline: Int, total: Int) -> Int {
        guard index >= baseline, total > baseline else { return 0 }
        let extras = total - baseline
        return 1 + ((index - baseline) * stageCount) / extras
    }
    static func visibleTierCount(revealStage: Int, tierCount: Int, stage: Int) -> Int {
        guard tierCount > 0 else { return 0 }
        guard revealStage > 0 else { return tierCount }
        guard stage >= revealStage else { return 0 }
        let steps = min(tierCount - 1, stageCount - revealStage)
        guard steps > 0 else { return tierCount }
        let progressed = min(stage - revealStage, steps)
        return 1 + (progressed * (tierCount - 1)) / steps
    }
}
enum CityRuntimeEra: Int, CaseIterable, Comparable, Hashable, Sendable {
    case idle, kickoff, settling, campus, thriving, citadel
    init(elapsedSeconds: Int?) {
        guard let seconds = elapsedSeconds, seconds > 0 else {
            self = .idle
            return
        }
        switch seconds {
        case ..<600: self = .kickoff
        case ..<3_600: self = .settling
        case ..<14_400: self = .campus
        case ..<43_200: self = .thriving
        default: self = .citadel
        }
    }
    init(node: ClusterNode) {
        var era: CityRuntimeEra?
        for job in node.jobs where job.state == "RUNNING" {
            era = max(era ?? .kickoff, CityRuntimeEra(elapsedSeconds: job.elapsedSeconds))
        }
        self = era ?? .idle
    }
    static func longestRuntime(of node: ClusterNode) -> Int? {
        node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.elapsedSeconds).max()
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var title: String {
        switch self {
        case .idle: "Idle"
        case .kickoff: "Kickoff"
        case .settling: "Settling"
        case .campus: "Campus"
        case .thriving: "Thriving"
        case .citadel: "Citadel"
        }
    }
    var stages: ClosedRange<Int> {
        switch self {
        case .idle: 0...CityDensity.stageCount
        case .kickoff: 0...3
        case .settling: 2...5
        case .campus: 4...7
        case .thriving: 6...9
        case .citadel: 8...CityDensity.stageCount
        }
    }
    static func label(for node: ClusterNode) -> String? {
        let era = CityRuntimeEra(node: node)
        guard era != .idle else { return nil }
        guard let seconds = longestRuntime(of: node), seconds > 0 else { return era.title }
        return "\(DurationText.compact(seconds)) · \(era.title)"
    }
}
enum CityWindows {
    static func runningJobPressure(for node: ClusterNode) -> Double {
        if node.kind == .cpu { return CivicActivity.fraction(for: node.cpu) ?? 0 }
        let activeJobs = node.jobs.count { $0.state == "RUNNING" }
        return min(1, Double(activeJobs) / Double(max(1, node.totalGPUCount)))
    }
}

enum WindowVisibilityState {
    nonisolated(unsafe) static var captureOverride: Bool?
}

struct CityScenePublication {
    let date: Date
    let palette: CityPaletteFrame
    let skySample: CityPalette.Sample
    let sky: CityWorldDirector.Sky
    let frame: CityFrameState
    let densityStages: [String: Int]
    @MainActor
    init(director: CityWorldSimulation, scape: CityScape, paths: CitySceneStaticPaths,
         date: Date, band: ZoomBand, reduceMotion: Bool, preview: CitySceneChoice?) {
        self.date = date
        let day = preview?.dayFraction, showcase = preview?.showcase, demo = preview == .demoCycle
        palette = CityPalette.frame(date: date, demo: demo, dayFraction: day)
        skySample = day == nil ? CityPalette.skySample(date: date, demo: demo) : palette.sample
        sky = director.worldSky(scape: scape, date: date, mood: director.mood, sample: palette.sample,
                                showcase: showcase, reduceMotion: reduceMotion)
        densityStages = director.effectiveStages(at: date)
        frame = director.frame(scape: scape, staticPaths: paths, date: date, band: band,
                               reduceMotion: reduceMotion, construction: director.activeDensityTransitions(at: date),
                               sample: palette.sample, fantasyShowcase: showcase, sky: sky)
    }
}
struct CityCameraFlight: Equatable {
    static let duration: TimeInterval = 0.28
    let from: CityCamera
    let to: CityCamera
    let start: Date
    func camera(at date: Date) -> CityCamera {
        let t = CGFloat(date.timeIntervalSince(start) / Self.duration)
        guard t > 0 else { return from }
        guard t < 1 else { return to }
        let blend = t * t * (3 - 2 * t)
        return CityCamera(
            scale: from.scale + (to.scale - from.scale) * blend,
            translation: CGSize(
                width: from.translation.width + (to.translation.width - from.translation.width) * blend,
                height: from.translation.height + (to.translation.height - from.translation.height) * blend
            )
        )
    }
}

struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool
    func makeNSView(context: Context) -> Tracker {
        let view = Tracker()
        view.visibility = $isVisible
        return view
    }
    func updateNSView(_ view: Tracker, context: Context) { view.visibility = $isVisible }

    final class Tracker: NSView {
        var visibility: Binding<Bool>?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(publish),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            publish()
        }

        @objc private func publish() {
            let visible = WindowVisibilityState.captureOverride ?? (window?.occlusionState.contains(.visible) == true)
            if visibility?.wrappedValue != visible { visibility?.wrappedValue = visible }
        }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

extension EnvironmentValues {
    @Entry var cityWindowVisible: Bool = true
    @Entry var openCityRouter: OpenCityRouter? = nil
}

/// Stable action from the panel; the scene's route input carries only data.
@MainActor
final class OpenCityRouter {
    private let open: () -> Void

    init(_ open: @escaping () -> Void) { self.open = open }
    func callAsFunction() { open() }
}

private struct CitySceneHubInputs: Equatable {
    let router: RouterState?
    let harness: HarnessLeaseStatus?
    let board: BoardBrief?
    let events: [HubWatchEvent]
    @MainActor
    init(store: ClusterStore, routerStore: RouterStore?, socketPath: String?) {
        if let socketPath, let routerStore, routerStore.answersFrom(socketPath) {
            router = routerStore.routerError == nil ? routerStore.routing : nil
            harness = routerStore.leases
            board = routerStore.board
        } else {
            router = nil
            harness = nil
            board = nil
        }
        events = store.hubEvents
    }
}
private struct CitySceneDataIngress: View {
    let store: ClusterStore
    let routerStore: RouterStore?
    let routerSocketPath: String?
    let isLive: Bool
    let onSnapshot: (ClusterSnapshot) -> Void
    let onSignals: () -> Void
    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: store.snapshot) { _, snapshot in
                if isLive { onSnapshot(snapshot) }
            }
            .onChange(of: isLive ? CitySceneHubInputs(store: store, routerStore: routerStore, socketPath: routerSocketPath) : nil) {
                if isLive { onSignals() }
            }
            .task(id: isLive ? store.gpuTelemetry : nil) {
                guard isLive else { return }
                let telemetry = store.gpuTelemetry
                onSignals()
                guard let sampledAt = telemetry.sampledAt, telemetry.readError == nil else { return }
                for boundary in [sampledAt.addingTimeInterval(-GPUTelemetrySnapshot.futureTolerance),
                                 sampledAt.addingTimeInterval(GPUTelemetrySnapshot.freshWindow + 0.001)] {
                    let delay = boundary.timeIntervalSinceNow
                    guard delay > 0 else { continue }
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled else { return }
                    onSignals()
                }
            }
    }
}

enum CitySceneChoice: String, CaseIterable {
    case live = "Live", demoCycle = "Demo Cycle", carcosa = "Carcosa & Yellow King", cthulhu = "Cthulhu Abyss"
    case godzilla = "Godzilla Thermal", golem = "Moss Golem Rebirth", meteor = "Meteor Handoff & Outbreak"
    case decay = "Vacant Decay", shroud = "Disconnected Shroud", queue = "Targeted 4g Queue & Skybridge"

    var showcase: CityFantasyShowcase? {
        switch self {
        case .carcosa: .yellowKing
        case .cthulhu: .cthulhu
        case .godzilla: .kaijuBeam
        default: nil
        }
    }
    var dayFraction: Double? {
        switch self {
        case .live, .demoCycle: nil
        case .carcosa, .shroud: 0.84
        case .cthulhu, .godzilla: 0.76
        default: 0.53
        }
    }
}

@MainActor final class CityScenePreview {
    let choice: CitySceneChoice
    let director = CityWorldSimulation()
    private var startedAt: Date?
    private let prior: ClusterSnapshot?
    private var snapshot: ClusterSnapshot
    private var promoted = false
    var pollingInterval: TimeInterval { choice == .meteor && !promoted ? 1 : 15 }

    init(_ choice: CitySceneChoice, date: Date = .now) {
        self.choice = choice
        var prior: ClusterSnapshot?
        switch choice {
        case .live: preconditionFailure("Live is not a preview")
        case .demoCycle: snapshot = CityRenderHarness.demoSnapshot(date: date)
        case .decay: snapshot = CityRenderHarness.vacantSnapshot(date: date)
        case .carcosa, .cthulhu, .godzilla, .golem, .meteor, .shroud, .queue:
            let recipe = switch choice {
            case .carcosa: "stage"
            case .cthulhu, .godzilla: "backlog"
            case .golem: "rebirth"
            case .meteor: "meteor"
            case .shroud: "shroud"
            default: "avenue"
            }
            snapshot = try! CityRenderHarness.replay(recipe, at: date, prior: &prior)
        }
        self.prior = prior
    }

    func observation(at date: Date) -> ClusterSnapshot {
        if choice == .meteor, !promoted, let prior, let startedAt,
           date.timeIntervalSince(startedAt) >= CityWorldDirector.handoffDelay {
            promoted = CityRenderHarness.promoteHandoff(&snapshot, prior: prior)
        }
        return stamped(snapshot, at: choice == .shroud ? date.addingTimeInterval(-190) : date)
    }

    func seed(scape: CityScape, at date: Date, identity: ClusterIdentity) {
        guard startedAt == nil else { return }
        startedAt = date
        guard let prior else { return }
        let previous = stamped(prior, at: date.addingTimeInterval(-12))
        director.reconcile(scape: scape.updatingActivity(from: previous), date: previous.generatedAt,
                           reduceMotion: true, identity: identity,
                           observation: .init(snapshot: previous, telemetry: previous.telemetry ?? .empty))
    }

    private func stamped(_ input: ClusterSnapshot, at date: Date) -> ClusterSnapshot {
        var result = input
        result.generatedAt = date
        result.telemetry?.sampledAt = date
        return result
    }
}

@MainActor final class CitySceneSelection: ObservableObject {
    let liveDirector: CityWorldSimulation
    @Published private(set) var preview: CityScenePreview?
    var choice: CitySceneChoice { preview?.choice ?? .live }
    var director: CityWorldSimulation { preview?.director ?? liveDirector }

    init(liveDirector: CityWorldSimulation, initialScene: CitySceneChoice = .live) {
        self.liveDirector = liveDirector
        select(initialScene)
    }

    func select(_ choice: CitySceneChoice) {
        guard self.choice != choice else { return }
        preview = choice == .live ? nil : CityScenePreview(choice)
    }
}

struct CitySceneView: View {
    @Environment(\.cityWindowVisible) private var isWindowVisible
    @StateObject private var selection: CitySceneSelection
    @State private var previewPlotID: String?
    private let liveWorld: (CityWorldSimulation) -> CitySceneWorld

    init(
        store: ClusterStore, palette: AppPalette, isObscured: Bool = false,
        selectedPlotID: Binding<String?> = .constant(nil), focusPlotID: Binding<String?> = .constant(nil),
        identity: ClusterIdentity = ClusterIdentity(), route: CityRoute? = nil, canRoute: Bool = false,
        routerStore: RouterStore? = nil, routerSocketPath: String? = nil, initialScene: CitySceneChoice = .live
    ) {
        _selection = StateObject(wrappedValue: CitySceneSelection(
            liveDirector: CityWorldSimulation(defaults: WindowVisibilityState.captureOverride == nil ? .standard : nil),
            initialScene: initialScene))
        liveWorld = { director in
            CitySceneWorld(store: store, palette: palette, isObscured: isObscured, selectedPlotID: selectedPlotID,
                           focusPlotID: focusPlotID, identity: identity, route: route, canRoute: canRoute,
                           routerStore: routerStore, routerSocketPath: routerSocketPath, director: director)
        }
    }

    var body: some View {
        var live = liveWorld(selection.liveDirector)
        let obscured = live.isObscured
        live.isObscured = obscured || selection.preview != nil
        return ZStack(alignment: .bottomTrailing) {
            live.opacity(selection.preview == nil ? 1 : 0)
                .allowsHitTesting(selection.preview == nil).accessibilityHidden(selection.preview != nil)
            if let preview = selection.preview {
                CitySceneWorld(store: live.store, palette: live.palette, isObscured: obscured,
                               selectedPlotID: $previewPlotID, identity: ClusterIdentity(clusterUsername: "qzhou29", localUsername: ""),
                               director: selection.director, preview: preview)
                    .background(live.palette.background).id(preview.choice)
            }
            if !obscured, isWindowVisible {
                Picker("City scene", selection: Binding(get: { selection.choice }, set: selectScene)) {
                    ForEach(CitySceneChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small)
                .frame(width: selection.choice == .live ? 68 : 198)
                .padding(3).background(live.palette.surface, in: RoundedRectangle(cornerRadius: 7))
                .help("City scene · previews use sample data")
                .background(CitySceneScrollOccluder()).padding(.trailing, 10).padding(.bottom, 34)
            }
        }
    }

    private func selectScene(_ choice: CitySceneChoice) {
        guard choice != selection.choice else { return }
        previewPlotID = nil
        selection.select(choice)
    }

    static func framedWorldBounds(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CGRect {
        if staticPaths.matchesFramedScape(scape) { return staticPaths.framedWorldBounds }
        return scape.plots.lazy.map(CitySceneStaticPaths.renderBounds)
            .reduce(staticPaths.projectedGroundBounds) { $0.union($1) }
    }
}

private struct CitySceneWorld: View {
    let store: ClusterStore
    let palette: AppPalette
    var isObscured: Bool
    let preview: CityScenePreview?
    let director: CityWorldSimulation
    @Binding var selectedPlotID: String?
    @Binding var focusPlotID: String?
    let identity: ClusterIdentity
    let route: CityRoute?
    let canRoute: Bool
    let routerStore: RouterStore?
    let routerSocketPath: String?

    init(
        store: ClusterStore, palette: AppPalette, isObscured: Bool = false,
        selectedPlotID: Binding<String?> = .constant(nil), focusPlotID: Binding<String?> = .constant(nil),
        identity: ClusterIdentity = ClusterIdentity(), route: CityRoute? = nil, canRoute: Bool = false,
        routerStore: RouterStore? = nil, routerSocketPath: String? = nil,
        director: CityWorldSimulation, preview: CityScenePreview? = nil
    ) {
        self.store = store
        self.director = director
        self.preview = preview
        self.palette = palette
        self.isObscured = isObscured
        self._selectedPlotID = selectedPlotID
        self._focusPlotID = focusPlotID
        self.identity = identity
        self.route = route
        self.canRoute = canRoute
        self.routerStore = routerStore
        self.routerSocketPath = routerSocketPath
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.cityWindowVisible) private var isWindowVisible
    @Environment(\.openCityRouter) private var openRouter

    @State private var publication: CityScenePublication?
    @State private var publicationSource: SceneInput?
    @State private var isSleeping = false
    @State private var camera = CityCamera(scale: 1, translation: .zero)
    @State private var cameraFlight: CityCameraFlight?
    @State private var band: ZoomBand = .province
    @State private var fittedCamera: CityCamera?
    @State private var lastDragTranslation: CGSize?
    @State private var lastMagnification: CGFloat?
    @State private var viewportSize = CGSize.zero
    @State private var hover = HoverState()
    @State private var tooltipHUD: [CGRect] = []
    @State private var hitSink = CitySceneHitSink()
    @State private var scrollZoomHoldUntil: Date?
    @FocusState private var isSceneFocused: Bool
    @State private var bubble: CityWhyBubble?
    @State private var layout: RetainedWorld?
    @State private var worldBuildGate = CityWorldBuildGate()
    @State private var worldBuildTask: Task<Void, Never>?
    @State private var pendingWorld: PendingWorld?
    @State private var baseCoordinator = CityBaseRenderCoordinator()

    private var worldBounds: CGRect { layout?.paths.framedWorldBounds ?? .null }
    private enum SceneInput: Equatable { case live(ClusterSource), preview }
    private var source: SceneInput { preview == nil ? .live(store.activeSource ?? store.preferences.source) : .preview }
    private var requestedSource: SceneInput { preview == nil ? .live(store.preferences.source) : .preview }

    private struct RetainedWorld {
        var scape: CityScape
        let paths: CitySceneStaticPaths
        var content: ContentKey
    }

    private struct PendingWorld {
        let snapshot: ClusterSnapshot
        let content: ContentKey
        let source: SceneInput
    }
    private struct ContentKey: Equatable {
        var geometry: String
        var nodes, cpuNodes: [ClusterNode]
        var pending, cpuPending: [PendingJob]
        init(_ snapshot: ClusterSnapshot) {
            geometry = CityScape.geometrySignature(of: snapshot)
            nodes = snapshot.nodes
            cpuNodes = snapshot.cpuNodes
            pending = snapshot.pending
            cpuPending = snapshot.cpuPending
        }
        func hasSameNodes(as other: Self) -> Bool {
            nodes == other.nodes && cpuNodes == other.cpuNodes
        }
    }

    private var isSceneLive: Bool {
        guard !isSleeping, isWindowVisible, !isObscured else { return false }
        if preview != nil { return true }
        guard store.hasLoaded, source == requestedSource else { return false }
        let snapshot = store.snapshot
        return !snapshot.nodes.isEmpty || !snapshot.cpuNodes.isEmpty
    }
    private var isSceneInteracting: Bool {
        lastDragTranslation != nil || lastMagnification != nil || cameraFlight != nil
            || (scrollZoomHoldUntil.map { $0 > .now } ?? false)
    }
    private var cadence: TimeInterval { reduceMotion ? 1 : 1 / 12 }


    var body: some View {
        let live = isSceneLive, source = requestedSource
        GeometryReader { proxy in
            Group {
                if let publication, let layout, publicationSource == source, self.source == source {
                    sceneLayers(publication, layout: layout, viewport: proxy.size, live: live)
                } else if live, preview != nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Color.clear }
            }
            .onChange(of: proxy.size, initial: true) { _, size in
                viewportSize = size
                if live { fitCameraIfNeeded() }
                consumeFocusCommand()
            }
        }
        .background(ScrollWheelZoomCapture { location, dy in
            guard isSceneLive, layout != nil, viewportSize.width > 0, viewportSize.height > 0 else { return false }
            scrollZoomHoldUntil = .now.addingTimeInterval(0.25)
            zoom(by: exp(-dy * 0.01), anchor: location, viewport: viewportSize)
            return true
        })
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            isSleeping = true
            director.interruptObservations()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            isSleeping = false
        }
        .onChange(of: preview == nil ? store.lastErrorAt : nil) { _, failure in
            if failure != nil { director.interruptObservations() }
        }
        .onChange(of: live ? source : nil, initial: true) { last, next in
            resetInteraction(focused: next != nil)
            if last != nil { suspendScene() }
            if next != nil {
                let date = Date()
                ingestSnapshot(preview?.observation(at: date) ?? store.snapshot, at: date)
                fitCameraIfNeeded()
            }
        }
        .background {
            if preview == nil {
                CitySceneDataIngress(store: store, routerStore: routerStore,
                                     routerSocketPath: routerSocketPath, isLive: live) {
                    ingestSnapshot($0, at: .now)
                } onSignals: { reconcileSimulation(at: .now) }
            }
        }
        .task(id: live ? preview?.choice : nil) {
            guard live, let preview, preview.choice != .shroud else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(preview.pollingInterval)) } catch { break }
                let date = Date()
                ingestSnapshot(preview.observation(at: date), at: date)
            }
        }
        .task(id: live && layout != nil ? cadence : nil) {
            guard live, layout != nil else { return }
            let step = Duration.seconds(cadence), clock = ContinuousClock()
            var next = clock.now + step
            while !Task.isCancelled {
                do { try await clock.sleep(until: next) } catch { break }
                guard !Task.isCancelled else { break }
                publishSimulation(at: .now)
                next += step
                if next <= clock.now { next = clock.now + step }
            }
        }
        .task(id: live ? director.nextWorldBoundary : nil) {
            guard live, let boundary = director.nextWorldBoundary else { return }
            if await waitUntil(boundary) { reconcileSimulation(at: .now) }
        }
        .task(id: scrollZoomHoldUntil) {
            guard let until = scrollZoomHoldUntil, await waitUntil(until), scrollZoomHoldUntil == until else { return }
            scrollZoomHoldUntil = nil
        }
        .task(id: cameraFlight?.start) {
            guard let flight = cameraFlight else { return }
            while !Task.isCancelled, cameraFlight == flight {
                let now = Date()
                camera = flight.camera(at: now)
                updateBand()
                if now.timeIntervalSince(flight.start) >= CityCameraFlight.duration {
                    cameraFlight = nil
                    break
                }
                do { try await Task.sleep(for: .seconds(1.0 / 60)) } catch { break }
            }
        }
        .onChange(of: identity) { if live { reconcileSimulation(at: .now) } }
        .onChange(of: live ? focusPlotID : nil) { consumeFocusCommand() }
        .onDisappear {
            resetInteraction(focused: false)
            suspendScene()
        }
        .allowsHitTesting(live).accessibilityHidden(!live).clipped()
    }

    private func waitUntil(_ date: Date) async -> Bool {
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
        return !Task.isCancelled
    }

    private func sceneLayers(
        _ world: CityScenePublication, layout: RetainedWorld, viewport: CGSize, live: Bool
    ) -> some View {
        let scape = layout.scape, staticPaths = layout.paths
        let date = world.date
        let mood = world.frame.mood
        let refreshState: SnapshotRefreshState = preview.map { $0.choice == .shroud ? .stale : .fresh } ?? store.refreshState(at: date)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey.make(
            geometrySignature: layout.content.geometry, viewport: viewport, displayScale: displayScale,
            paletteBucket: world.palette.key, camera: camera, band: band, storm: mood.tier == .storm,
            content: CityBaseLayerPolicy.contentBounds(staticPaths: staticPaths),
            roadConditionID: world.frame.roadCondition?.id
        )
        let plate = baseCoordinator.displayFrame(for: key, visible: visible)
        let interacting = live && isSceneInteracting
        let demand = live ? CityBaseDemand(desired: key, visible: visible, scale: camera.scale,
                                           displayed: plate, interacting: interacting, fit: fittedCamera?.scale) : nil
        return ZStack(alignment: .bottomTrailing) {
            if !CityBaseLayerPolicy.hidesBackdrop(plate: plate, visible: visible, paths: staticPaths) {
                CityBackdropPaper(sample: world.skySample, doomsday: world.sky.omens.doomsday).equatable()
                CityBackdropView(
                    scape: scape, staticPaths: staticPaths, geometrySignature: layout.content.geometry,
                    sample: world.skySample, date: date, tier: mood.tier, wind: mood.wind,
                    cloudTravel: world.frame.cloudTravel, reduceMotion: reduceMotion,
                    shootingStars: world.sky.stars, omens: world.sky.omens
                )
                .equatable()
            }
            if let plate {
                let view = CityRenderer.impactCamera(camera, size: viewport, band: band, incidents: world.frame.directives.incidents,
                                                     reduceMotion: reduceMotion, interacting: interacting)
                CityCachedBaseCanvas(frame: plate, camera: view, displayScale: displayScale).equatable()
                if interacting {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
                        overlay(world, layout: layout, at: tick.date, interacting: true, refreshState: refreshState)
                    }
                } else {
                    overlay(world, layout: layout, at: date, interacting: false, refreshState: refreshState)
                }
            }
            interactionSurface(scape, viewport: viewport, date: date)
            if live, let id = selectedPlotID, let plot = scape.plots.first(where: { $0.id == id }) {
                hud(for: plot, isStale: refreshState == .stale || refreshState == .unavailable,
                    now: date, viewportHeight: viewport.height - 24, frame: world.frame).cityChrome(at: .topTrailing)
            } else if live, preview == nil, selectedPlotID == nil {
                sceneStateChip(refreshState: refreshState, empty: scape.plots.isEmpty).cityChrome(at: .topLeading)
            } else if live, preview?.choice == .queue, selectedPlotID == nil,
                      let plot = scape.plots.first(where: { $0.node.name == "n15" }),
                      let blocker = world.frame.directives.telemetry.ledger.fullNodeBlocker(for: plot) {
                QueueBlockerReadout(blocker: blocker, palette: palette).padding(6)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 5)).cityChrome(at: .topLeading)
            }
            zoomControls.avoidsCityTooltip().padding(10).background(CitySceneScrollOccluder())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if live, canRoute, selectedPlotID == nil { routeChip.cityChrome(at: .topTrailing) }
        }
        .coordinateSpace(.named(TooltipObstacles.space))
        .onPreferenceChange(TooltipObstacles.self) { [hud = $tooltipHUD] in hud.wrappedValue = $0 }
        .onAppear { isSceneFocused = live }
        .onChange(of: demand, initial: true) { _, demand in
            guard let demand else { baseCoordinator.cancel(); return }
            requestBase(demand, layout: layout, roadCondition: world.frame.roadCondition)
        }
    }

    private func interactionSurface(_ scape: CityScape, viewport: CGSize, date: Date) -> some View {
        Color.clear.contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(point) = phase, lastDragTranslation == nil { hover.point = point }
                else { hover.point = nil }
            }
            .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                let prev = lastDragTranslation ?? .zero
                hover.point = nil
                lastDragTranslation = value.translation
                pan(by: CGSize(width: value.translation.width - prev.width,
                               height: value.translation.height - prev.height))
            }.onEnded { _ in lastDragTranslation = nil })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                let anchor = CGPoint(x: value.startAnchor.x * viewport.width, y: value.startAnchor.y * viewport.height)
                let factor = value.magnification / (lastMagnification ?? 1)
                lastMagnification = value.magnification
                zoom(by: factor, anchor: anchor, viewport: viewport)
            }.onEnded { _ in lastMagnification = nil })
            .simultaneousGesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { tap in
                switch tap {
                case let .first(value):
                    switch hitSink.target(at: value.location) {
                    case let .plot(id), let .civicIsland(id):
                        if let plot = scape.plots.first(where: { $0.id == id }) {
                            selectedPlotID = id
                            focus(on: plot, viewport: viewportSize, animated: !reduceMotion)
                        }
                    case nil: resetFromControl()
                    default: break
                    }
                case let .second(value): handleTap(at: value.location, date: date)
                }
            })
            .focusable().focused($isSceneFocused)
            .onKeyPress(keys: [.escape, "+", "=", "-", "0"]) { press in
                switch press.key {
                case .escape where selectedPlotID != nil: selectedPlotID = nil
                case .escape, "0": resetFromControl()
                case "-": zoomFromControl(by: 1 / 1.4)
                default: zoomFromControl(by: 1.4)
                }
                return .handled
            }
    }

    private func overlay(_ world: CityScenePublication, layout: RetainedWorld, at date: Date,
                         interacting: Bool, refreshState: SnapshotRefreshState) -> some View {
        let renderer = CityRenderer(scape: layout.scape, staticPaths: layout.paths, reduceMotion: reduceMotion,
                                    densityStages: world.densityStages, isInteracting: interacting)
        return Canvas { [camera, band, selectedPlotID, bubble, tooltipHUD, hoverPoint = hover.point] context, size in
            renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: world.palette.sample,
                                     palette: palette, camera: camera, band: band, frame: world.frame,
                                     refreshState: refreshState, hoverPoint: hoverPoint, selectedPlotID: selectedPlotID,
                                     bubble: bubble, route: route, hitSink: hitSink, tooltipHUD: tooltipHUD)
        }
    }
    private func publishSimulation(at date: Date) {
        guard isSceneLive, let layout, pendingWorld == nil, publicationSource == requestedSource,
              director.previousObservation != nil else { return }
        publication = CityScenePublication(director: director, scape: layout.scape, paths: layout.paths, date: date,
                                           band: band, reduceMotion: reduceMotion, preview: preview?.choice)
    }
    private func resetInteraction(focused: Bool) {
        lastDragTranslation = nil
        lastMagnification = nil
        isSceneFocused = focused
        scrollZoomHoldUntil = nil
        hover.point = nil
        bubble = nil
        cameraFlight = nil
    }
    private func suspendScene() {
        director.interruptObservations()
        cancelWorldBuild()
        baseCoordinator.cancel()
    }
    private func ingestSnapshot(_ snapshot: ClusterSnapshot, at date: Date) {
        guard isSceneLive, rebuildScapeIfNeeded(snapshot: snapshot) else { return }
        reconcileSimulation(at: date, snapshot: snapshot)
        consumeFocusCommand()
    }
    private func fitCameraIfNeeded() {
        guard let layout, !layout.scape.plots.isEmpty, viewportSize.width > 0, viewportSize.height > 0 else { return }
        let fit = cameraFit(viewport: viewportSize)
        if fittedCamera == nil || fittedCamera == camera {
            camera = fit
            updateBand()
        }
        fittedCamera = fit
    }
    private func reconcileSimulation(at date: Date, snapshot: ClusterSnapshot? = nil) {
        guard isSceneLive, let layout, pendingWorld == nil else { return }
        if let preview {
            guard let snapshot = snapshot ?? director.previousObservation?.snapshot else { return }
            preview.seed(scape: layout.scape, at: date, identity: identity)
            director.reconcile(scape: layout.scape, date: date, reduceMotion: reduceMotion, identity: identity,
                               observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        } else if case let .live(cluster) = source {
            if snapshot == nil {
                guard publicationSource == source, director.previousObservation?.snapshot == store.snapshot else { return }
            }
            let hub = CitySceneHubInputs(store: store, routerStore: routerStore, socketPath: routerSocketPath)
            let observation = WorldObservation(snapshot: snapshot ?? store.snapshot, telemetry: store.gpuTelemetry,
                                               harness: hub.harness, board: hub.board, hubEvents: hub.events, router: hub.router)
            director.reconcile(scape: layout.scape, date: date, reduceMotion: reduceMotion, identity: identity,
                               observation: observation, clusterID: cluster.identity)
            if store.isCachedSnapshot || store.errorMessage != nil { director.interruptObservations() }
        }
        publicationSource = source
        publishSimulation(at: date)
    }
    private func consumeFocusCommand() {
        guard let layout, isSceneLive, pendingWorld == nil,
              viewportSize.width > 0, viewportSize.height > 0, let id = focusPlotID else { return }
        focusPlotID = nil
        guard let plot = layout.scape.plots.first(where: { $0.id == id }) else { return }
        selectedPlotID = id
        focus(on: plot, viewport: viewportSize, animated: !reduceMotion)
    }
    private func requestBase(_ demand: CityBaseDemand, layout: RetainedWorld, roadCondition: CityRoadCondition?) {
        let key = demand.key
        let request = CityGroundPlateRequest(scape: layout.scape, staticPaths: layout.paths,
                                             sample: CityPalette.sample(for: key.paletteBucket),
                                             key: key, cameraScale: demand.scale, roadCondition: roadCondition)
        baseCoordinator.request(key: key, delay: demand.delay) { CityGroundPlate.render(request) }
    }
    private func updateBand() {
        let nextBand = ZoomBand.next(from: band, scale: camera.scale)
        guard nextBand != band else { return }
        band = nextBand
    }
    func hud(for plot: CityPlot, isStale: Bool = false, now: Date = Date(), viewportHeight: CGFloat = 600, frame: CityFrameState) -> CityHUDView {
        let blocker = frame.directives.telemetry.ledger.fullNodeBlocker(for: plot)
        let gpuTelemetry = preview == nil ? store.gpuTelemetry : frame.telemetry
        return CityHUDView(
            plot: plot,
            isStale: isStale,
            lastSuccessfulAt: preview == nil ? store.lastSuccessfulAt : now,
            sshHost: preview == nil ? (store.activeSource?.sshHost ?? "") : "",
            palette: palette,
            identity: identity,
            availableHeight: viewportHeight,
            gpuTelemetry: gpuTelemetry,
            showsSSHCommand: preview == nil && store.activeSource?.usesSSH == true && !store.isStatusPageFallback,
            showsTelemetry: !gpuTelemetry.isEmpty,
            now: now,
            activity: frame.activityText(for: plot.id, includesQueue: blocker == nil),
            blocker: blocker,
            onDismiss: { selectedPlotID = nil }
        )
    }
    private func zoomFromControl(by factor: CGFloat) {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }
        zoom(
            by: factor,
            anchor: CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2),
            viewport: viewportSize
        )
    }
    private func resetFromControl() {
        selectedPlotID = nil
        resetCamera(viewport: viewportSize, animated: !reduceMotion)
    }
    @ViewBuilder
    private func sceneStateChip(refreshState: SnapshotRefreshState, empty: Bool) -> some View {
        let warning = palette.status(.partial)
        switch refreshState {
        case .unavailable where store.lastErrorAt != nil || store.lastSuccessfulAt != nil:
            chip("No data", "Check connection, then retry from the menu bar", "exclamationmark.triangle", warning)
        case .refreshing where empty:
            chip("Surveying", "Loading district data", "antenna.radiowave.left.and.right", palette.accent)
        case .stale:
            VStack(alignment: .leading, spacing: 2) {
                chip("Last known", "Data may be outdated", "clock.arrow.circlepath", warning)
                if let date = store.lastSuccessfulAt {
                    (Text(AppShellTimestampLabel.successPrefix) + Text(date, style: .relative))
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.sceneForeground.opacity(0.8)).padding(.leading, 2)
                }
            }
        default: EmptyView()
        }
    }

    private func chip(_ title: String, _ detail: String, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(palette.text(11, weight: .semibold))
            palette.caption(detail, tint: palette.sceneForeground.opacity(0.72)).lineLimit(1)
        }
        .foregroundStyle(palette.sceneForeground).padding(.horizontal, 8).padding(.vertical, 5)
        .cityTab(palette, radius: 5).accessibilityElement(children: .combine)
    }

    private func tabRule(width: CGFloat, height: CGFloat) -> some View {
        Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: width, height: height)
    }

    private var zoomControls: some View {
        VStack(spacing: 0) {
            tabButton("plus", help: "Zoom in") { zoomFromControl(by: 1.4) }
            tabRule(width: 14, height: 0.5)
            tabButton("minus", help: "Zoom out") { zoomFromControl(by: 1 / 1.4) }
            tabRule(width: 14, height: 0.5)
            tabButton("viewfinder", help: "Fit city", action: resetFromControl)
        }
        .cityTab(palette)
    }

    private func tabButton(_ icon: String, help: String, label: String? = nil,
                           size: CGFloat = 10, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium))
                .foregroundStyle(tint ?? palette.sceneForeground.opacity(0.86))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(label ?? help)
    }

    private var routeChip: some View {
        let shown = store.preferences.dioramaShowsRoute
        let ink = palette.sceneForeground
        return HStack(spacing: 0) {
            tabButton("scope", help: shown ? "Hide the Smart Router's route" : "Show the Smart Router's route",
                      label: "Route overlay", size: 11, tint: shown ? CalmCityStyle.marigold.color : ink.opacity(0.6)) {
                store.preferences.dioramaShowsRoute.toggle()
            }
            .accessibilityValue(shown ? "On" : "Off")
            if shown, let route, let openRouter {
                tabRule(width: 0.5, height: 14)
                Button(action: { openRouter() }) {
                    HStack(spacing: 5) {
                        Text(route.question).foregroundStyle(ink.opacity(0.72))
                        Image(systemName: "arrow.right").font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(ink.opacity(0.5))
                        Text(route.pick).font(palette.text(11, weight: .semibold))
                        Text(route.finish).foregroundStyle(ink.opacity(0.72))
                    }
                    .font(palette.text(11)).foregroundStyle(ink).lineLimit(1)
                    .padding(.leading, 7).padding(.trailing, 9).frame(height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Open the Router: where this job would finish first")
                .accessibilityLabel("Route \(route.question) to \(route.pick), done in \(route.finish)")
            }
        }
        .fixedSize().cityTab(palette)
    }
    private func rebuildScapeIfNeeded(snapshot: ClusterSnapshot) -> Bool {
        let content = ContentKey(snapshot)
        guard var retained = layout, retained.content.geometry == content.geometry else {
            pendingWorld = PendingWorld(snapshot: snapshot, content: content, source: source)
            buildNextWorld()
            return false
        }
        cancelWorldBuild()
        if retained.content != content {
            if !retained.content.hasSameNodes(as: content) {
                retained.scape = retained.scape.updatingActivity(from: snapshot)
            }
            retained.content = content
            layout = retained
        }
        return true
    }

    private func cancelWorldBuild() {
        guard pendingWorld != nil else { return }
        _ = worldBuildGate.begin()
        pendingWorld = nil
    }
    private func buildNextWorld() {
        guard worldBuildTask == nil, let request = pendingWorld else { return }
        let generation = worldBuildGate.begin()
        worldBuildTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                CityWorldBuild.build(snapshot: request.snapshot, generation: generation,
                                     geometrySignature: request.content.geometry)
            }.value
            worldBuildTask = nil
            if worldBuildGate.accepts(generation), let pendingWorld, isSceneLive,
               pendingWorld.source == request.source, pendingWorld.content.geometry == request.content.geometry {
                applyWorldBuild(result, request: pendingWorld, original: request.content)
            }
            if isSceneLive { buildNextWorld() }
        }
    }
    private func applyWorldBuild(_ result: CityWorldBuildResult, request: PendingWorld, original: ContentKey) {
        let scape = original.hasSameNodes(as: request.content)
            ? result.scape : result.scape.updatingActivity(from: request.snapshot)
        layout = RetainedWorld(scape: scape, paths: result.staticPaths, content: request.content)
        hitSink.beginFrame(camera: camera)
        director.installAgentSystem(result.agentSystem, for: result.staticPaths)
        pendingWorld = nil
        if let selectedPlotID, !scape.plots.contains(where: { $0.id == selectedPlotID }) { self.selectedPlotID = nil }
        fitCameraIfNeeded()
        reconcileSimulation(at: .now, snapshot: request.snapshot)
        focusPreview(in: scape)
        consumeFocusCommand()
    }
    private func focusPreview(in scape: CityScape) {
        guard let choice = preview?.choice, let frame = publication?.frame, let fit = fittedCamera else { return }
        let fantasy = frame.fantasy
        let point: CGPoint? = switch choice {
        case .carcosa: fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + 6) }
        case .cthulhu: fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 10) }
        case .godzilla: frame.kaiju.strikeFocus
        case .golem: fantasy.golem.recoverySite.map { IsoProjection.project($0.x - 8, $0.y, 5) }
        case .meteor: fantasy.meteors.first.map { first in
            let last = fantasy.meteors.last ?? first
            return IsoProjection.project((first.site.x + last.site.x) / 2, (first.site.y + last.site.y) / 2, 4) }
        case .queue: frame.directives.telemetry.links.first.flatMap { link in
            guard let a = scape.plots.first(where: { $0.id == link.sourcePlotID }),
                  let b = scape.plots.first(where: { $0.id == link.destinationPlotID }) else { return nil }
            return IsoProjection.project((a.footprint.midX + b.footprint.midX) / 2, (a.footprint.midY + b.footprint.midY) / 2, 5) }
        default: nil
        }
        guard let point else { return }
        let scale = max(fit.scale, min(1.5, viewportSize.width / (choice == .meteor ? 650 : 360)))
        camera = CityCamera(scale: scale, translation: CGSize(width: viewportSize.width / 2 - point.x * scale,
                                                             height: viewportSize.height / 2 - point.y * scale))
        camera.clampTranslation(worldScreenBounds: worldBounds, viewport: viewportSize)
        updateBand()
    }
    private func cameraFit(viewport: CGSize) -> CityCamera {
        CityCamera.fitting(worldScreenBounds: worldBounds, in: viewport,
                           margin: 24, labelInset: 30)
    }
    private func pan(by delta: CGSize) {
        editCamera(in: viewportSize) {
            $0.translation.width += delta.width
            $0.translation.height += delta.height
        }
    }
    private func zoom(by factor: CGFloat, anchor: CGPoint, viewport: CGSize) {
        editCamera(in: viewport) { $0.zoom(by: factor, anchor: anchor, fittedScale: fittedCamera?.scale) }
    }
    private func editCamera(in viewport: CGSize, edit: (inout CityCamera) -> Void) {
        interruptCameraFlight()
        var next = camera
        edit(&next)
        next.clampTranslation(worldScreenBounds: worldBounds, viewport: viewport)
        camera = next
        updateBand()
    }
    private func focus(on plot: CityPlot, viewport: CGSize, animated: Bool) {
        let targetScale = plot.isCivic ? CGFloat(1.8) : max(3.5, camera.scale).clamped(to: CityCamera.scaleRange)
        let clearWidth = max(viewport.width - CityHUDView.cardWidth - 12, viewport.width * 0.35)
        let deck = publication?.frame.sitePoses[plot.id]?.deckZ ?? 0
        let projectedCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, deck)
        var target = CityCamera(
            scale: targetScale,
            translation: CGSize(
                width: clearWidth / 2 - projectedCenter.x * targetScale,
                height: viewport.height / 2 - projectedCenter.y * targetScale
            )
        )
        target.clampTranslation(worldScreenBounds: worldBounds, viewport: viewport)
        moveCamera(to: target, animated: animated)
    }
    private func handleTap(at point: CGPoint, date: Date) {
        guard let layout else { return }
        guard let entity = hitSink.entity(at: point), let target = entity.hitTarget else {
            bubble = nil
            selectedPlotID = nil
            return
        }
        switch target {
        case .plot, .civicIsland, .tree:
            bubble = nil
        default:
            bubble = CityWhyBubble(target: target, entityID: entity.id, shownAt: date)
        }
        switch target {
        case let .agent(id):
            let agents = director.agentSystem(scape: layout.scape, staticPaths: layout.paths)
            guard let agent = agents.frames.first(where: { $0.id == id }) else { return }
            agents.react(
                near: CGPoint(x: agent.x, y: agent.y),
                radius: 0.3,
                kind: agent.archetype == .corgi ? .corgiLeap : .cheer,
                at: date
            )
        case .kaiju:
            director.triggerKaijuRoar(at: date)
        case .titan:
            director.triggerTitanWink(at: date)
        case .ufo:
            director.triggerUFOInvestigate(at: date)
        case .balloon:
            director.triggerBalloonBurner(at: date)
        case .ferry:
            director.triggerFerryHorn(at: date)
        case let .campground(index):
            director.triggerCampfireStoke(index: index, at: date)
        case let .picnic(id):
            director.triggerCorgiJoy(plotID: id, at: date)
        case let .commuteCar(id), let .queuedCar(id):
            director.triggerCarHonk(carID: id, at: date)
        case let .tree(x, y, z, bloomingCherry):
            director.triggerLeafBurst(x: x, y: y, z: z, bloomingCherry: bloomingCherry, at: date)
        case let .plot(id), let .civicIsland(id):
            director.triggerPlotPulse(plotID: id, at: date)
            selectedPlotID = id
        case .duck, .worksGate, .activity, .fantasy, .telemetryProp, .telemetryLink,
             .ferryPier, .ferryTicketBooth, .abyssMonolith:
            break // Their click bubbles follow the painted entity.
        }
    }
    private func resetCamera(viewport: CGSize, animated: Bool) {
        let target = cameraFit(viewport: viewport)
        fittedCamera = target
        moveCamera(to: target, animated: animated)
    }
    private func moveCamera(to target: CityCamera, animated: Bool) {
        let date = Date()
        let current = cameraFlight?.camera(at: date) ?? camera
        cameraFlight = animated && target != current ? CityCameraFlight(from: current, to: target, start: date) : nil
        if cameraFlight == nil {
            camera = target
            updateBand()
        }
    }
    private func interruptCameraFlight() {
        guard let flight = cameraFlight else { return }
        camera = flight.camera(at: .now)
        cameraFlight = nil
        updateBand()
    }
}
func paletteDayFraction(date: Date, demo: Bool, calendar: Calendar = .current) -> Double {
    if demo {
        return (date.timeIntervalSinceReferenceDate / 90).truncatingRemainder(dividingBy: 1)
    }
    let local = date.timeIntervalSinceReferenceDate + Double(calendar.timeZone.secondsFromGMT(for: date))
    let days = local / 86_400
    return days - floor(days)
}
struct CitySceneScrollOccluder: NSViewRepresentable {
    func makeNSView(context: Context) -> CitySceneScrollOccluderView {
        CitySceneScrollOccluderView()
    }
    func updateNSView(_ nsView: CitySceneScrollOccluderView, context: Context) {}
}
final class CitySceneScrollOccluderView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
@MainActor
enum CitySceneScrollZoom {
    static func occluderContains(_ locationInWindow: NSPoint, in root: NSView) -> Bool {
        if let occluder = root as? CitySceneScrollOccluderView {
            let local = occluder.convert(locationInWindow, from: nil)
            if !occluder.isHiddenOrHasHiddenAncestor, occluder.bounds.contains(local) {
                return true
            }
        }
        for subview in root.subviews where occluderContains(locationInWindow, in: subview) {
            return true
        }
        return false
    }
    static func shouldZoom(
        eventWindow: NSWindow?,
        sceneWindow: NSWindow?,
        locationInScene: CGPoint,
        sceneBounds: CGRect,
        locationInWindow: NSPoint,
        contentView: NSView?
    ) -> Bool {
        guard eventWindow === sceneWindow, sceneWindow != nil else { return false }
        guard sceneBounds.contains(locationInScene) else { return false }
        if let contentView, occluderContains(locationInWindow, in: contentView) {
            return false
        }
        return true
    }
}
private struct CityBackdropPaper: View, Equatable {
    let sample: CityPalette.Sample
    let doomsday: Bool
    var body: some View {
        Canvas { context, size in
            CityRenderer.drawBackdropPaper(context: &context, size: size, sample: sample, doomsday: doomsday)
        }
    }
}
private struct CityCachedBaseCanvas: View, Equatable {
    let frame: CityBaseFrame
    let camera: CityCamera
    let displayScale: CGFloat
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.frame.image === rhs.frame.image && lhs.camera == rhs.camera && lhs.displayScale == rhs.displayScale
    }
    var body: some View {
        Canvas { context, _ in
            let exact = CityBaseLayerPolicy.samplesOneToOne(pixelScale: frame.pixelScale, cameraScale: camera.scale,
                                                            displayScale: displayScale)
            let image = context.resolve(Image(decorative: frame.image, scale: 1).interpolation(exact ? .none : .medium))
            context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: frame.projectedRect, camera: camera))
        }
    }
}
struct CityBackdropView: View, Equatable {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let geometrySignature: String
    let sample: CityPalette.Sample
    let date: Date
    let tier: WeatherTier
    let wind: Double
    let cloudTravel: Double
    let reduceMotion: Bool
    var shootingStars: [CityFantasyFrame.ShootingStar] = []
    var omens: CitySkyOmens
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.geometrySignature == rhs.geometrySignature
            && lhs.shootingStars == rhs.shootingStars
            && lhs.omens == rhs.omens
            && lhs.sample == rhs.sample
            && lhs.date == rhs.date
            && lhs.tier == rhs.tier
            && lhs.wind == rhs.wind
            && lhs.cloudTravel == rhs.cloudTravel
            && lhs.reduceMotion == rhs.reduceMotion
    }
    var body: some View {
        Canvas { context, size in
            CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: reduceMotion)
                .drawBackdropSky(
                    context: &context,
                    size: size,
                    sample: sample,
                    date: date,
                    tier: tier,
                    wind: wind,
                    cloudTravel: cloudTravel,
                    shootingStars: shootingStars, omens: omens
                )
        }
    }
}
private struct ScrollWheelZoomCapture: NSViewRepresentable {
    let onScroll: (CGPoint, CGFloat) -> Bool
    func makeNSView(context: Context) -> ScrollView {
        let view = ScrollView()
        view.onScroll = onScroll
        return view
    }
    func updateNSView(_ nsView: ScrollView, context: Context) {
        nsView.onScroll = onScroll
    }
    final class ScrollView: NSView {
        override var isFlipped: Bool { true }
        var onScroll: ((CGPoint, CGFloat) -> Bool)?
        nonisolated(unsafe) private var scrollMonitor: Any?
        private weak var monitoredWindow: NSWindow?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if scrollMonitor != nil, monitoredWindow === window { return }
            removeScrollMonitor()
            guard let window else { return }
            monitoredWindow = window
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard let self else { return event }
                return self.handleScroll(event) ? nil : event
            }
        }
        deinit {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        }
        override func scrollWheel(with event: NSEvent) {
            if scrollMonitor == nil, handleScroll(event) {
                return
            }
            super.scrollWheel(with: event)
        }
        private func handleScroll(_ event: NSEvent) -> Bool {
            let location = convert(event.locationInWindow, from: nil)
            guard CitySceneScrollZoom.shouldZoom(
                eventWindow: event.window,
                sceneWindow: window,
                locationInScene: location,
                sceneBounds: bounds,
                locationInWindow: event.locationInWindow,
                contentView: window?.contentView
            ) else { return false }
            return onScroll?(location, event.scrollingDeltaY) ?? false
        }
        private func removeScrollMonitor() {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
            monitoredWindow = nil
        }
    }
}
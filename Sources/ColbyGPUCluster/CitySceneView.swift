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
                // Overlap the strips at their corners so a plate can use the
                // full width above or below a card, or its full height beside it.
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

private enum CityTooltipHUD: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static let coordinateSpace = "city-tooltip-hud"

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
}

private extension View {
    func avoidsCityTooltip() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: CityTooltipHUD.self,
                                       value: [proxy.frame(in: .named(CityTooltipHUD.coordinateSpace))])
                    .allowsHitTesting(false)
            }
        }
    }
}

enum CityTooltipStyle {
    enum Foreground: Equatable {
        case paper
        var color: Color { CalmCityStyle.paper.color }
    }
    static let foreground = Foreground.paper
}

enum StreetFixtureCompositeLayer: Equatable {
    case groundLightPools
    case depthSortedGeometry
}

enum CityRenderPolicies {
    static func shadowCasterCount(buildingCount: Int, band _: ZoomBand) -> Int {
        max(0, buildingCount)
    }
    static let streetFixtureCompositeOrder: [StreetFixtureCompositeLayer] = [
        .groundLightPools,
        .depthSortedGeometry,
    ]
    static func canDrawWaterShimmer(_ river: [(CGFloat, CGFloat)]) -> Bool { river.count >= 2 }

    /// Viewport culling of the live overlay (render plan, ground tiles).
    /// Off, every object is issued and the canvas clip alone trims it: the
    /// reference that culled frames must match pixel for pixel.
    /// Written only by tests, before rendering on the main thread.
    nonisolated(unsafe) static var viewportCulling = true
}

enum CityScapeUpdatePlan: Equatable {
    case unchanged
    case activityOnly
    case fullBuild
}

/// The geometry signature is the only rebuild key. Keep the COW node arrays
/// intact: visual buckets cannot decide whether job and resource facts changed.
struct CityScapeContent: Equatable {
    let geometry: String
    let nodes: [ClusterNode]
    let cpuNodes: [ClusterNode]
    let pending: [PendingJob]
    let cpuPending: [PendingJob]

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

enum CityScapeUpdatePolicy {
    static func plan(current: CityScapeContent?, next: CityScapeContent) -> CityScapeUpdatePlan {
        guard current != next else { return .unchanged }
        return current?.geometry == next.geometry ? .activityOnly : .fullBuild
    }
}

/// Job progress selects which parts of the retained maximum layout are built.
enum CityDensity {
    static let stageCount = 10

    /// Unbounded or unknown wall times stay at the baseline.
    static func stage(progress: Double?) -> Int {
        guard let progress, progress.isFinite, progress > 0 else { return 0 }
        return Int(min(1, progress) * Double(stageCount))
    }

    /// Runtime selects the maturity band; wall progress picks a stage within it.
    static func stage(for node: ClusterNode) -> Int {
        let progressStage = stage(progress: node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.progress).max())
        return progressStage.clamped(to: CityRuntimeEra(node: node).stages)
    }

    static func isRevealed(_ revealStage: Int, at stage: Int) -> Bool {
        revealStage <= stage
    }

    /// Spread optional elements across stages, leaving the baseline intact.
    static func revealStage(index: Int, baseline: Int, total: Int) -> Int {
        guard index >= baseline, total > baseline else { return 0 }
        let extras = total - baseline
        return 1 + ((index - baseline) * stageCount) / extras
    }

    /// Baseline buildings are complete; newer ones rise over consecutive stages.
    static func visibleTierCount(revealStage: Int, tierCount: Int, stage: Int) -> Int {
        guard tierCount > 0 else { return 0 }
        guard revealStage > 0 else { return tierCount }
        guard stage >= revealStage else { return 0 }
        let steps = min(tierCount - 1, stageCount - revealStage)
        guard steps > 0 else { return tierCount }
        let progressed = min(stage - revealStage, steps)
        return 1 + (progressed * (tierCount - 1)) / steps
    }

    /// Job-derived target stages for GPU plots; civic massing is permanent.
    static func targetStages(scape: CityScape) -> [String: Int] {
        scape.plots.reduce(into: [:]) { stages, plot in
            guard !plot.isCivic else { return }
            stages[plot.id] = plot.mode == .lit ? stage(for: plot.node) : 0
        }
    }
}

/// Elapsed runtime of a site's oldest running job, independent of its wall-time limit.
enum CityRuntimeEra: Int, CaseIterable, Comparable, Hashable, Sendable {
    case idle, kickoff, settling, campus, thriving, citadel

    /// Elapsed seconds of one job. `nil` and non-positive values are idle.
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

    /// The era of the node's oldest RUNNING job, on GPU and CPU nodes alike.
    /// A running job whose elapsed time is unknown or zero counts as a
    /// kickoff, so a live node never reads as idle.
    init(node: ClusterNode) {
        var era: CityRuntimeEra?
        for job in node.jobs where job.state == "RUNNING" {
            era = max(era ?? .kickoff, CityRuntimeEra(elapsedSeconds: job.elapsedSeconds))
        }
        self = era ?? .idle
    }

    /// Longest elapsed time among the node's RUNNING jobs.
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

    /// Progress-only fixtures without a known runtime can use the full range.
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

    /// Tooltip suffix such as `18.2h · Citadel`.
    static func label(for node: ClusterNode) -> String? {
        let era = CityRuntimeEra(node: node)
        guard era != .idle else { return nil }
        guard let seconds = longestRuntime(of: node), seconds > 0 else { return era.title }
        return "\(DurationText.compact(seconds)) · \(era.title)"
    }
}

/// Scheduler participation, not measured compute utilization.
enum CityWindows {
    static func runningJobPressure(for node: ClusterNode) -> Double {
        if node.kind == .cpu { return CivicActivity.fraction(for: node.cpu) ?? 0 }
        let activeJobs = node.jobs.count { $0.state == "RUNNING" }
        return min(1, Double(activeJobs) / Double(max(1, node.totalGPUCount)))
    }
}

// MARK: - Live scene

private final class HoverState {
    var point: CGPoint?
}

struct WindowVisibilityState: Sendable {
    /// Capture harnesses host the panel in a window the session may never
    /// composite (locked or sleeping display); they pin visibility here.
    nonisolated(unsafe) static var captureOverride: Bool?

    private(set) var isVisible = true

    mutating func update(occlusionState: NSWindow.OcclusionState) {
        isVisible = Self.captureOverride ?? occlusionState.contains(.visible)
    }

    /// Off every window, nothing is on screen.
    mutating func detach() {
        isVisible = Self.captureOverride ?? false
    }
}

enum CityRenderUpdatePolicy: Equatable {
    case liveTimelines
    case frozenCanvases

    init(isWindowVisible: Bool, isObscured: Bool = false, hasData: Bool = true) {
        self = isWindowVisible && !isObscured && hasData ? .liveTimelines : .frozenCanvases
    }
}

enum CitySceneRenderPolicy {
    static let interactionCadence: TimeInterval = 1 / 60
    static let scrollZoomHold: TimeInterval = 0.25

    static func liveCadence(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 1 : 1 / 12
    }

    static func sceneCadence(reduceMotion: Bool, interacting: Bool) -> TimeInterval {
        interacting ? interactionCadence : liveCadence(reduceMotion: reduceMotion)
    }
}

/// A clock tick publishes all inputs that must move together. No SwiftUI
/// redraw, hit test, or camera change can step traffic or the crowd.
struct CityScenePublication {
    let date: Date
    let palette: CityPaletteFrame
    let skySample: CityPalette.Sample
    let sky: CityWorldDirector.Sky
    let frame: CityFrameState
    let densityStages: [String: Int]

    @MainActor
    init(director: CityWorldSimulation, scape: CityScape, paths: CitySceneStaticPaths,
         date: Date, band: ZoomBand, reduceMotion: Bool, demo: Bool) {
        self.date = date
        palette = CityPalette.frame(date: date, demo: demo)
        skySample = CityPalette.skySample(date: date, demo: demo)
        sky = director.worldSky(scape: scape, date: date, mood: director.mood, sample: palette.sample,
                                showcase: nil, reduceMotion: reduceMotion)
        densityStages = director.effectiveStages(at: date)
        frame = director.frame(scape: scape, staticPaths: paths, date: date, band: band,
                               reduceMotion: reduceMotion, construction: director.activeDensityTransitions(at: date),
                               sample: palette.sample, sky: sky)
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

    func makeCoordinator() -> Coordinator {
        Coordinator(isVisible: $isVisible)
    }

    func makeNSView(context: Context) -> VisibilityTrackingView {
        let view = VisibilityTrackingView()
        view.onWindowChanged = { [weak coordinator = context.coordinator] window in
            coordinator?.observe(window: window)
        }
        return view
    }

    func updateNSView(_ view: VisibilityTrackingView, context: Context) {
        context.coordinator.isVisible = $isVisible
    }

    @MainActor
    final class Coordinator: NSObject {
        var isVisible: Binding<Bool>
        private var state = WindowVisibilityState()
        private weak var window: NSWindow?

        init(isVisible: Binding<Bool>) {
            self.isVisible = isVisible
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func observe(window: NSWindow?) {
            NotificationCenter.default.removeObserver(self)
            self.window = window
            guard let window else {
                // Detached, the view gets no further occlusion notices; it must not go on reading as visible.
                state.detach()
                publishVisibility()
                return
            }
            updateVisibility(for: window)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(occlusionStateDidChange),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
        }

        @objc private func occlusionStateDidChange() {
            guard let window else { return }
            updateVisibility(for: window)
        }

        private func updateVisibility(for window: NSWindow) {
            state.update(occlusionState: window.occlusionState)
            publishVisibility()
        }

        private func publishVisibility() {
            if isVisible.wrappedValue != state.isVisible { isVisible.wrappedValue = state.isVisible }
        }
    }

    final class VisibilityTrackingView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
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
            // A failed refresh retains the last ranking in the Router tab,
            // but it is not a live wait estimate for the map.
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

/// Keep raw feed publications in an inert observer, outside the tracked
/// simulation properties and the Canvas rendering path.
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

struct CitySceneView: View {
    let store: ClusterStore
    let palette: AppPalette
    let isObscured: Bool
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
        routerStore: RouterStore? = nil, routerSocketPath: String? = nil
    ) {
        self.store = store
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

    private var cityCycleDemo: Bool { store.preferences.cityCycleDemo }
    @State private var director = CityWorldSimulation(defaults: WindowVisibilityState.captureOverride == nil ? .standard : nil)
    @State private var publication: CityScenePublication?
    @State private var publicationSource: ClusterSource?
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
    private var source: ClusterSource { store.activeSource ?? store.preferences.source }

    private struct RetainedWorld {
        var scape: CityScape
        let paths: CitySceneStaticPaths
        var content: CityScapeContent
    }

    private struct PendingWorld {
        let snapshot: ClusterSnapshot
        let content: CityScapeContent
        let source: ClusterSource
    }

    func hud(for plot: CityPlot, isStale: Bool = false, now: Date = Date(), viewportHeight: CGFloat = 600) -> CityHUDView {
        CityHUDView(
            plot: plot,
            isStale: isStale,
            lastSuccessfulAt: store.lastSuccessfulAt,
            sshHost: store.activeSource?.sshHost ?? "",
            palette: palette,
            identity: identity,
            availableHeight: viewportHeight,
            gpuTelemetry: store.gpuTelemetry,
            showsSSHCommand: store.activeSource?.usesSSH == true && !store.isStatusPageFallback,
            showsTelemetry: !store.gpuTelemetry.isEmpty,
            now: now,
            onDismiss: { selectedPlotID = nil }
        )
    }

    private var isSceneLive: Bool {
        guard !isSleeping, store.hasLoaded, store.activeSource == nil || store.activeSource == store.preferences.source else {
            return false
        }
        return CityRenderUpdatePolicy(isWindowVisible: isWindowVisible, isObscured: isObscured,
                                      hasData: !store.snapshot.nodes.isEmpty || !store.snapshot.cpuNodes.isEmpty) == .liveTimelines
    }

    private var isSceneInteracting: Bool {
        lastDragTranslation != nil || lastMagnification != nil || cameraFlight != nil
            || (scrollZoomHoldUntil.map { $0 > Date() } ?? false)
    }

    var body: some View {
        let live = isSceneLive
        let source = store.preferences.source
        GeometryReader { proxy in
            Group {
                if let publication, let layout, publicationSource == source, self.source == source {
                    sceneLayers(publication, layout: layout, viewport: proxy.size, live: live)
                } else {
                    Color.clear
                }
            }
            .onChange(of: proxy.size, initial: true) { _, size in
                viewportSize = size
                if live {
                    fitCameraIfNeeded()
                    consumeFocusCommand()
                }
            }
        }
        .background(ScrollWheelZoomCapture { location, deltaY in
            guard isSceneLive, layout != nil, viewportSize.width > 0, viewportSize.height > 0 else { return false }
            scrollZoomHoldUntil = Date().addingTimeInterval(CitySceneRenderPolicy.scrollZoomHold)
            zoom(by: exp(-deltaY * 0.01), anchor: location, viewport: viewportSize)
            return true
        })
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            isSleeping = true
            director.interruptObservations()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            isSleeping = false
        }
        .onChange(of: store.lastErrorAt) { _, failure in
            if failure != nil { director.interruptObservations() }
        }
        .onChange(of: live ? source : nil, initial: true) { last, next in
            resetInteraction(focused: next != nil)
            if last != nil { suspendScene() }
            if next != nil {
                ingestSnapshot(store.snapshot, at: .now)
                fitCameraIfNeeded()
            }
        }
        .task(id: live && layout != nil ? CitySceneRenderPolicy.liveCadence(reduceMotion: reduceMotion) : nil) {
            guard live, layout != nil else { return }
            // A monotonic cadence, with wall-epoch timestamps shared by
            // scheduler events. Never replay missed ticks on wake.
            let cadence = Duration.seconds(CitySceneRenderPolicy.liveCadence(reduceMotion: reduceMotion))
            let clock = ContinuousClock()
            var next = clock.now + cadence
            while !Task.isCancelled {
                do { try await clock.sleep(until: next) } catch { return }
                guard !Task.isCancelled else { return }
                publishSimulation(at: .now)
                next += cadence
                if next <= clock.now { next = clock.now + cadence }
            }
        }
        .background {
            CitySceneDataIngress(store: store, routerStore: routerStore, routerSocketPath: routerSocketPath, isLive: isSceneLive) {
                ingestSnapshot($0, at: .now)
            } onSignals: {
                reconcileSimulation(at: .now)
            }
        }
        .task(id: isSceneLive ? director.nextLeaseBoundary : nil) {
            guard isSceneLive, let boundary = director.nextLeaseBoundary else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                reconcileSimulation(at: .now)
            } catch {
                // The scene froze or a newer lease observation replaced this deadline.
            }
        }
        .onChange(of: identity) { _, _ in
            if isSceneLive { reconcileSimulation(at: .now) }
        }
        .onChange(of: live ? focusPlotID : nil) { _, id in
            if id != nil { consumeFocusCommand() }
        }
        .task(id: cameraFlight?.start) {
            guard let flight = cameraFlight else { return }
            while !Task.isCancelled, cameraFlight == flight {
                let now = Date()
                camera = flight.camera(at: now)
                updateBand()
                if now.timeIntervalSince(flight.start) >= CityCameraFlight.duration {
                    cameraFlight = nil
                    return
                }
                do { try await Task.sleep(for: .seconds(CitySceneRenderPolicy.interactionCadence)) } catch { return }
            }
        }
        .task(id: scrollZoomHoldUntil) {
            guard let until = scrollZoomHoldUntil else { return }
            let remaining = until.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled, scrollZoomHoldUntil == until else { return }
            scrollZoomHoldUntil = nil
        }
        .onDisappear {
            resetInteraction(focused: false)
            suspendScene()
        }
        .allowsHitTesting(live)
        .accessibilityHidden(!live)
        .clipped()
    }

    private func sceneLayers(
        _ world: CityScenePublication, layout: RetainedWorld, viewport: CGSize, live: Bool
    ) -> some View {
        let scape = layout.scape, staticPaths = layout.paths
        let date = world.date
        let mood = world.frame.mood
        let refreshState = store.refreshState(at: date)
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
                CityCachedBaseCanvas(frame: plate, camera: camera, displayScale: displayScale).equatable()
                if interacting {
                    TimelineView(.animation(minimumInterval: CitySceneRenderPolicy.sceneCadence(
                        reduceMotion: reduceMotion, interacting: true
                    ))) { tick in
                        overlay(world, layout: layout, at: tick.date, interacting: true, refreshState: refreshState)
                    }
                } else {
                    overlay(world, layout: layout, at: date, interacting: false, refreshState: refreshState)
                }
            }
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case let .active(point):
                        guard lastDragTranslation == nil else { return }
                        hover.point = point
                    case .ended:
                        hover.point = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                    hover.point = nil
                    // Incremental deltas compose with concurrent zooms.
                    let prev = lastDragTranslation ?? .zero
                    lastDragTranslation = value.translation
                    pan(by: CGSize(width: value.translation.width - prev.width, height: value.translation.height - prev.height))
                }.onEnded { _ in lastDragTranslation = nil })
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    let anchor = CGPoint(x: value.startAnchor.x * viewport.width, y: value.startAnchor.y * viewport.height)
                    let factor = value.magnification / (lastMagnification ?? 1)
                    lastMagnification = value.magnification
                    zoom(by: factor, anchor: anchor, viewport: viewport)
                }.onEnded { _ in lastMagnification = nil })
                .simultaneousGesture(
                    SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture(count: 1)).onEnded { result in
                        switch result {
                        case let .first(value):
                            switch hitSink.target(at: value.location) {
                            case let .plot(id), let .civicIsland(id):
                                guard let plot = scape.plots.first(where: { $0.id == id }) else { return }
                                selectedPlotID = id
                                focus(on: plot, viewport: viewportSize, animated: !reduceMotion)
                            case nil:
                                selectedPlotID = nil
                                resetCamera(viewport: viewportSize, animated: !reduceMotion)
                            default:
                                break
                            }
                        case let .second(value):
                            handleTap(at: value.location, date: date)
                        }
                    }
                )
                .focusable()
                .focused($isSceneFocused)
                .onKeyPress(.escape) {
                    if selectedPlotID != nil { selectedPlotID = nil } else { resetCamera(viewport: viewportSize, animated: !reduceMotion) }
                    return .handled
                }
                .onKeyPress("+") { zoomFromControl(by: 1.4); return .handled }
                .onKeyPress("=") { zoomFromControl(by: 1.4); return .handled }
                .onKeyPress("-") { zoomFromControl(by: 1 / 1.4); return .handled }
                .onKeyPress("0") { resetFromControl(); return .handled }
            if live, let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
                hud(for: selectedPlot, isStale: refreshState == .stale || refreshState == .unavailable,
                    now: date, viewportHeight: viewport.height)
                    .background(CitySceneScrollOccluder())
                    .avoidsCityTooltip()
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if live, selectedPlotID == nil {
                sceneStateChip(refreshState: refreshState, empty: scape.plots.isEmpty)
                    .background(CitySceneScrollOccluder())
                    .avoidsCityTooltip()
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // Bottom-leading keeps the controls clear of the top-trailing
            // inspector regardless of how tall its job list grows.
            zoomControls
                .background(CitySceneScrollOccluder())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if live, canRoute, selectedPlotID == nil {
                routeChip
            }
        }
        .coordinateSpace(.named(CityTooltipHUD.coordinateSpace))
        .onPreferenceChange(CityTooltipHUD.self) { [hud = $tooltipHUD] in hud.wrappedValue = $0 }
        .onAppear { isSceneFocused = live }
        .onChange(of: demand, initial: true) { _, demand in
            guard let demand else { baseCoordinator.cancel(); return }
            requestBase(demand, layout: layout, roadCondition: world.frame.roadCondition)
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
        guard isSceneLive, let layout, pendingWorld == nil, publicationSource == store.preferences.source,
              director.previousObservation != nil else { return }
        publication = CityScenePublication(director: director, scape: layout.scape, paths: layout.paths, date: date,
                                           band: band, reduceMotion: reduceMotion, demo: cityCycleDemo)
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
        // A signal callback may run before the snapshot callback on the
        // same run loop turn. Never reconcile a new feed with old plots.
        if snapshot == nil {
            guard publicationSource == source, director.previousObservation?.snapshot == store.snapshot else { return }
        }
        let snapshot = snapshot ?? store.snapshot
        let hub = CitySceneHubInputs(store: store, routerStore: routerStore, socketPath: routerSocketPath)
        let observation = WorldObservation(snapshot: snapshot, telemetry: store.gpuTelemetry,
                                           harness: hub.harness, board: hub.board, hubEvents: hub.events, router: hub.router)
        publicationSource = source
        director.reconcile(scape: layout.scape, date: date, reduceMotion: reduceMotion, identity: identity,
                           observation: observation, clusterID: source.identity)
        if store.isCachedSnapshot || store.errorMessage != nil { director.interruptObservations() }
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

    @ViewBuilder
    private func sceneStateChip(refreshState: SnapshotRefreshState, empty: Bool) -> some View {
        switch refreshState {
        case .unavailable:
            if store.lastErrorAt != nil || store.lastSuccessfulAt != nil {
                chipLabel(
                    title: "No data",
                    detail: "Check connection, then retry from the menu bar",
                    symbol: "exclamationmark.triangle",
                    tint: palette.status(.partial)
                )
            }
        case .refreshing where empty:
            chipLabel(
                title: "Surveying",
                detail: "Loading district data",
                symbol: "antenna.radiowave.left.and.right",
                tint: palette.accent
            )
        case .stale:
            VStack(alignment: .leading, spacing: 2) {
                chipLabel(
                    title: "Last known",
                    detail: "Data may be outdated",
                    symbol: "clock.arrow.circlepath",
                    tint: palette.status(.partial)
                )
                if let lastSuccessfulAt = store.lastSuccessfulAt {
                    (Text(AppShellTimestampLabel.successPrefix) + Text(lastSuccessfulAt, style: .relative))
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.sceneForeground.opacity(0.8))
                        .padding(.leading, 2)
                }
            }
        case .fresh, .refreshing:
            EmptyView()
        }
    }

    private func chipLabel(
        title: String,
        detail: String,
        symbol: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(palette.text(11, weight: .semibold))
            Text(detail)
                .font(palette.text(11))
                .foregroundStyle(palette.sceneForeground.opacity(0.72))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(palette.sceneForeground)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .modifier(CitySceneTab(palette: palette, radius: 5))
        .accessibilityElement(children: .combine)
    }

    /// The router's answer as one line on a paper tab: the glyph hides or
    /// shows the stakes, the text opens the Router on the same question.
    private var routeChip: some View {
        let shown = store.preferences.dioramaShowsRoute
        return HStack(spacing: 0) {
            Button {
                store.preferences.dioramaShowsRoute.toggle()
            } label: {
                Image(systemName: "scope")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(shown ? CalmCityStyle.marigold.color : palette.sceneForeground.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(shown ? "Hide the Smart Router's route" : "Show the Smart Router's route")
            .accessibilityLabel("Route overlay")
            .accessibilityValue(shown ? "On" : "Off")
            if shown, let route, let openRouter {
                Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 0.5, height: 14)
                Button(action: { openRouter() }) {
                    HStack(spacing: 5) {
                        Text(route.question)
                            .foregroundStyle(palette.sceneForeground.opacity(0.72))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(palette.sceneForeground.opacity(0.5))
                        Text(route.pick)
                            .font(palette.text(11, weight: .semibold))
                        Text(route.finish)
                            .foregroundStyle(palette.sceneForeground.opacity(0.72))
                    }
                    .font(palette.text(11))
                    .foregroundStyle(palette.sceneForeground)
                    .lineLimit(1)
                    .padding(.leading, 7)
                    .padding(.trailing, 9)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the Router: where this job would finish first")
                .accessibilityLabel("Route \(route.question) to \(route.pick), done in \(route.finish)")
            }
        }
        .fixedSize()
        .modifier(CitySceneTab(palette: palette))
        .background(CitySceneScrollOccluder())
        .avoidsCityTooltip()
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    @ViewBuilder
    private var zoomControls: some View {
        // A small drafting key: three plain glyphs on one paper tab, ruled
        // apart by hairlines. No material, no capsule.
        VStack(spacing: 0) {
            zoomControlButton(symbol: "plus", label: "Zoom in") {
                zoomFromControl(by: 1.4)
            }
            Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 14, height: 0.5)
            zoomControlButton(symbol: "minus", label: "Zoom out") {
                zoomFromControl(by: 1 / 1.4)
            }
            Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 14, height: 0.5)
            zoomControlButton(symbol: "viewfinder", label: "Fit city") {
                resetFromControl()
            }
        }
        .modifier(CitySceneTab(palette: palette))
        .avoidsCityTooltip()
        .padding(10)
    }

    private func zoomControlButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.sceneForeground.opacity(0.86))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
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

    private func rebuildScapeIfNeeded(snapshot: ClusterSnapshot) -> Bool {
        let content = CityScapeContent(snapshot)
        switch CityScapeUpdatePolicy.plan(current: layout?.content, next: content) {
        case .unchanged:
            // A superseding snapshot can return to the applied geometry.
            cancelWorldBuild()
            return true
        case .activityOnly:
            cancelWorldBuild()
            if var layout {
                if !layout.content.hasSameNodes(as: content) { layout.scape = layout.scape.updatingActivity(from: snapshot) }
                layout.content = content
                self.layout = layout
            }
            return true
        case .fullBuild:
            startWorldBuild(snapshot: snapshot, content: content)
            return false
        }
    }

    private func cancelWorldBuild() {
        guard pendingWorld != nil else { return }
        _ = worldBuildGate.begin()
        pendingWorld = nil
    }

    private func startWorldBuild(snapshot: ClusterSnapshot, content: CityScapeContent) {
        pendingWorld = PendingWorld(snapshot: snapshot, content: content, source: source)
        buildNextWorld()
    }

    /// A detached build owns its worker slot until it finishes. Polls only
    /// replace the next request, even when the running build is superseded.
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

    private func applyWorldBuild(_ result: CityWorldBuildResult, request: PendingWorld, original: CityScapeContent) {
        let scape = original.hasSameNodes(as: request.content)
            ? result.scape : result.scape.updatingActivity(from: request.snapshot)
        layout = RetainedWorld(scape: scape, paths: result.staticPaths, content: request.content)
        hitSink.beginFrame(camera: camera)
        director.installAgentSystem(result.agentSystem, for: result.staticPaths)
        pendingWorld = nil
        // A full rebuild can retire per-GPU plot IDs; clear any retired selection.
        if let selectedPlotID, !scape.plots.contains(where: { $0.id == selectedPlotID }) { self.selectedPlotID = nil }
        fitCameraIfNeeded()
        reconcileSimulation(at: .now, snapshot: request.snapshot)
        consumeFocusCommand()
    }

    private func cameraFit(viewport: CGSize) -> CityCamera {
        CityCamera.fitting(worldScreenBounds: worldBounds, in: viewport,
                           margin: 24, labelInset: 30)
    }

    static func framedWorldBounds(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CGRect {
        if staticPaths.matchesFramedScape(scape) { return staticPaths.framedWorldBounds }
        return scape.plots.lazy.map(CitySceneStaticPaths.renderBounds)
            .reduce(staticPaths.projectedGroundBounds) { $0.union($1) }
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
private struct CitySceneTab: ViewModifier {
    let palette: AppPalette
    var radius: CGFloat = 6

    func body(content: Content) -> some View {
        let plate = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(palette.sceneChip, in: plate)
            .overlay(plate.strokeBorder(palette.sceneForeground.opacity(0.16), lineWidth: 0.5))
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

/// Marks HUD chrome that sits above the diorama so scroll-wheel zoom
/// leaves inspector lists, zoom keys, and the route chip alone.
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

/// Sky, stars, and cloud banks. Inputs exclude the camera so pan and zoom
/// do not re-evaluate this canvas.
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

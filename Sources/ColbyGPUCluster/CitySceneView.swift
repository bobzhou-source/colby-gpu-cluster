import AppKit
import SwiftUI

enum CityBubbleTiming {
    static let lifetime: TimeInterval = 4, fadeDuration: TimeInterval = 0.5
    static func opacity(shownAt: Date, now: Date) -> Double { let age = now.timeIntervalSince(shownAt)
        guard age >= 0, age < lifetime else { return 0 }
        return min(1, max(0, (lifetime - age) / fadeDuration)) } }
enum CityTooltipLayout {
    static func plate(anchoredAt point: CGPoint, canvasSize: CGSize, avoiding hud: [CGRect] = [], measure: (CGFloat) -> CGSize) -> CGRect? {
        let screen = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 4, dy: 4)
        guard screen.width > 14, screen.height >= 22 else { return nil }
        var regions = [screen]
        for obstacle in hud { let blocked = obstacle.insetBy(dx: -4, dy: -4)
            regions = regions.flatMap { region -> [CGRect] in
                let cut = region.intersection(blocked)
                guard !cut.isEmpty else { return [region] }
                return [
                    CGRect(x: region.minX, y: region.minY, width: cut.minX - region.minX, height: region.height),
                    CGRect(x: cut.maxX, y: region.minY, width: region.maxX - cut.maxX, height: region.height),
                    CGRect(x: region.minX, y: region.minY, width: region.width, height: cut.minY - region.minY),
                    CGRect(x: region.minX, y: cut.maxY, width: region.width, height: region.maxY - cut.maxY),
                ].filter { $0.width > 14 && $0.height >= 22 } } }
        var best: CGRect?
        var bestCost = CGFloat.infinity, measurements: [CGFloat: CGSize] = [:]
        for region in regions {
            let width = min(380, region.width), size = measurements[width] ?? measure(width)
            measurements[width] = size
            guard size.width <= region.width, size.height <= region.height else { continue }
            for below in [false, true] { let x = min(max(region.minX, point.x + 8), region.maxX - size.width)
                let desiredY = below ? point.y + 8 : point.y - size.height - 4, y = min(max(region.minY, desiredY), region.maxY - size.height)
                let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
                let dx = max(rect.minX - point.x, point.x - rect.maxX, 0), dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
                let coversAnchor = rect.insetBy(dx: -2, dy: -2).contains(point), cost = hypot(dx, dy) + (rect.maxY <= point.y - 4 ? 0 : 8)
                    + (coversAnchor ? 36 : 0) + (below ? 0.5 : 0)
                if cost < bestCost { bestCost = cost; best = rect } } }
        return best } }
private final class HoverState { var point: CGPoint? }

private enum TooltipObstacles: PreferenceKey {
    static let defaultValue: [CGRect] = [], space = "city-tooltip-hud"
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) } }
private extension View {
    func avoidsCityTooltip() -> some View {
        background { GeometryReader { proxy in
            Color.clear.preference(key: TooltipObstacles.self, value: [proxy.frame(in: .named(TooltipObstacles.space))])
                .allowsHitTesting(false) } } }
    func cityChrome(at alignment: Alignment) -> some View {
        background(CitySceneScrollOccluder()).avoidsCityTooltip()
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment) }
    func cityTab(_ palette: AppPalette, radius: CGFloat = 6) -> some View {
        let plate = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(palette.sceneChip, in: plate)
            .overlay(plate.strokeBorder(palette.sceneForeground.opacity(0.16), lineWidth: 0.5)) } }
enum CityRenderPolicies {
    static func canDrawWaterShimmer(_ river: [(CGFloat, CGFloat)]) -> Bool { river.count >= 2 } }
enum CityDensity {
    static let stageCount = 10
    static func stage(progress: Double?) -> Int { guard let progress, progress.isFinite, progress > 0 else { return 0 }
        return Int(min(1, progress) * Double(stageCount)) }
    static func stage(for node: ClusterNode) -> Int {
        let progressStage = stage(progress: node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.progress).max())
        return progressStage.clamped(to: CityRuntimeEra(node: node).stages) }
    static func isRevealed(_ revealStage: Int, at stage: Int) -> Bool { revealStage <= stage }
    static func revealStage(index: Int, baseline: Int, total: Int) -> Int { guard index >= baseline, total > baseline else { return 0 }
        let extras = total - baseline
        return 1 + ((index - baseline) * stageCount) / extras }
    static func visibleTierCount(revealStage: Int, tierCount: Int, stage: Int) -> Int { guard tierCount > 0 else { return 0 }
        guard revealStage > 0 else { return tierCount }
        guard stage >= revealStage else { return 0 }
        let steps = min(tierCount - 1, stageCount - revealStage)
        guard steps > 0 else { return tierCount }
        let progressed = min(stage - revealStage, steps)
        return 1 + (progressed * (tierCount - 1)) / steps } }
enum CityRuntimeEra: Int, CaseIterable, Comparable, Hashable, Sendable {
    case idle, kickoff, settling, campus, thriving, citadel
    init(elapsedSeconds: Int?) { guard let seconds = elapsedSeconds, seconds > 0 else { self = .idle; return }
        self = switch seconds {
        case ..<600: .kickoff
        case ..<3_600: .settling
        case ..<14_400: .campus
        case ..<43_200: .thriving
        default: .citadel } }
    init(node: ClusterNode) { self.init(elapsedSeconds: Self.runningSeconds(of: node).map { max(1, $0) }) }
    private static func runningSeconds(of node: ClusterNode) -> Int? {
        node.jobs.lazy.filter { $0.state == "RUNNING" }.map { $0.elapsedSeconds ?? 0 }.max() }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var title: String { switch self {
        case .idle: "Idle"; case .kickoff: "Kickoff"
        case .settling: "Settling"; case .campus: "Campus"
        case .thriving: "Thriving"; case .citadel: "Citadel" } }
    var stages: ClosedRange<Int> { switch self {
        case .idle: 0...CityDensity.stageCount; case .kickoff: 0...3
        case .settling: 2...5; case .campus: 4...7
        case .thriving: 6...9; case .citadel: 8...CityDensity.stageCount } }
    static func label(for node: ClusterNode) -> String? { guard let seconds = runningSeconds(of: node) else { return nil }
        let era = CityRuntimeEra(elapsedSeconds: max(1, seconds))
        return seconds > 0 ? "\(DurationText.compact(seconds)) · \(era.title)" : era.title } }
enum WindowVisibilityState {
    nonisolated(unsafe) static var captureOverride: Bool? }
/// The live simulation is transferred once into a serial consumer. Ingress,
/// taps, suspension and ticks share one FIFO. Never queue a backlog of frames:
/// while a tick runs only the newest presentation time is useful.
@MainActor final class CitySceneDriver {
    private typealias Command = @Sendable (CityWorldSimulation) -> Void
    private let inbox: AsyncStream<Command>.Continuation
    private var generation = 0, busy = false
    private var pending: (@MainActor () -> Void)?
    private(set) var previousObservation: WorldObservation?

    init(_ world: sending CityWorldSimulation) {
        previousObservation = world.previousObservation
        let (commands, inbox) = AsyncStream<Command>.makeStream()
        self.inbox = inbox
        Task.detached(priority: .userInitiated) {
            for await command in commands { command(world) }
        }
    }
    deinit { inbox.finish() }
    func enqueue(_ command: @escaping @Sendable (CityWorldSimulation) -> Void) { inbox.yield(command) }
    func endPresentation() {
        generation &+= 1
        pending = nil
        enqueue { $0.endPresentation() }
    }
    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool, identity: ClusterIdentity = .init(),
                   observation: WorldObservation, clusterID: String = "fixture") {
        generation &+= 1
        pending = nil
        previousObservation = observation
        enqueue { $0.reconcile(scape: scape, date: date, reduceMotion: reduceMotion, identity: identity,
                              observation: observation, clusterID: clusterID) }
    }
    func submit(_ make: @escaping @Sendable (CityWorldSimulation) -> CityScenePublication,
                deliver: @escaping @MainActor @Sendable (CityScenePublication) -> Void) {
        if busy {
            pending = { [weak self] in self?.submit(make, deliver: deliver) }
            return
        }
        busy = true
        enqueue { [weak self, generation] world in
            let frame = make(world)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if generation == self.generation { deliver(frame) }
                self.busy = false
                let next = self.pending
                self.pending = nil
                next?()
            }
        }
    }
}

// A single immutable hand-off. A publication contains the field, actors,
// collision bins and plans. Raster and display-link consumers only need a
// reference; copying their aggregate on every tick churns thousands of retains.
final class CityScenePublication: Sendable {
    let nextWorldBoundary: Date?
    let date: Date, palette: CityPaletteFrame, skySample: CityPalette.Sample, frame: CityFrameState, densityStages: [String: Int]
    init(director: CityWorldSimulation, scape: CityScape, paths: CitySceneStaticPaths,
         date: Date, band: ZoomBand, reduceMotion: Bool, preview: CitySceneChoice?, lod: CrowdLOD? = nil) {
        self.date = date
        let day = preview?.dayFraction, showcase = preview?.showcase, demo = preview == .demoCycle
        palette = CityPalette.frame(date: date, demo: demo, beat: director.beat(at: date), dayFraction: day)
        skySample = day == nil ? CityPalette.skySample(date: date, demo: demo, beat: director.beat(at: date)) : palette.sample
        densityStages = director.stages
        frame = director.frame(scape: scape, staticPaths: paths, date: date, band: band, lod: lod,
                               reduceMotion: reduceMotion, sample: palette.sample, fantasyShowcase: showcase, demo: demo || day != nil)
        nextWorldBoundary = director.nextWorldBoundary
    }
}
struct CityCameraFlight: Equatable {
    static let duration: TimeInterval = 0.28
    let from, to: CityCamera, start: Date
    func camera(at date: Date) -> CityCamera { let t = CGFloat(date.timeIntervalSince(start) / Self.duration)
        guard t > 0 else { return from }
        guard t < 1 else { return to }
        let blend = t * t * (3 - 2 * t)
        return CityCamera(scale: from.scale + (to.scale - from.scale) * blend,
            translation: CGSize(width: from.translation.width + (to.translation.width - from.translation.width) * blend,
                                height: from.translation.height + (to.translation.height - from.translation.height) * blend)) } }
struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool
    func makeNSView(context: Context) -> Tracker { let view = Tracker()
        view.visibility = $isVisible
        return view }
    func updateNSView(_ view: Tracker, context: Context) { view.visibility = $isVisible }
    final class Tracker: NSView {
        var visibility: Binding<Bool>?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(publish),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window) }
            publish() }
        @objc private func publish() {
            let visible = WindowVisibilityState.captureOverride ?? (window?.occlusionState.contains(.visible) == true)
            if visibility?.wrappedValue != visible { visibility?.wrappedValue = visible } }
        deinit { NotificationCenter.default.removeObserver(self) } } }

extension EnvironmentValues {
    @Entry var cityWindowVisible: Bool = true
    @Entry var openCityRouter: OpenCityRouter? = nil }
/// Stable action from the panel; the scene's route input carries only data.
@MainActor
final class OpenCityRouter {
    private let open: () -> Void

    init(_ open: @escaping () -> Void) { self.open = open }
    func callAsFunction() { open() } }
private struct CitySceneHubInputs: Equatable {
    let router: RouterState?, harness: HarnessLeaseStatus?, board: BoardBrief?, events: [HubWatchEvent]
    @MainActor init(store: ClusterStore, routerStore: RouterStore?, socketPath: String?) {
        events = store.hubEvents
        guard let socketPath, let routerStore, routerStore.answersFrom(socketPath) else { (router, harness, board) = (nil, nil, nil); return }
        (router, harness, board) = (routerStore.routerError == nil ? routerStore.routing : nil, routerStore.leases, routerStore.board) } }
private struct CitySceneDataIngress: View {
    let store: ClusterStore, isLive: Bool, hub: () -> CitySceneHubInputs, onSnapshot: (ClusterSnapshot) -> Void, onSignals: () -> Void
    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: store.snapshot) { _, snapshot in if isLive { onSnapshot(snapshot) } }
            // Resume ingests the entire observation once. Only subsequent
            // signal changes need their own reconciliation.
            .onChange(of: isLive ? hub() : nil) { previous, next in
                if previous != nil, next != nil { onSignals() } }
            .onChange(of: store.gpuTelemetry) { if isLive { onSignals() } }
            .task(id: isLive ? store.gpuTelemetry : nil) { guard isLive else { return }
                let telemetry = store.gpuTelemetry
                guard let sampledAt = telemetry.sampledAt, telemetry.readError == nil else { return }
                for boundary in [sampledAt.addingTimeInterval(-GPUTelemetrySnapshot.futureTolerance),
                                 sampledAt.addingTimeInterval(GPUTelemetrySnapshot.freshWindow + 0.001)] {
                    let delay = boundary.timeIntervalSinceNow
                    guard delay > 0 else { continue }
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled else { return }
                    onSignals() } } } }

enum CitySceneChoice: String, CaseIterable {
    case live = "Live", demoCycle = "Demo Cycle", carcosa = "Carcosa & Yellow King", cthulhu = "Cthulhu Abyss"
    case zombies = "Zombies / Outbreak", godzilla = "Godzilla Thermal", golem = "Moss Golem Rebirth", meteor = "Meteor Handoff & Outbreak"
    case decay = "Vacant Decay", shroud = "Disconnected Shroud", queue = "Targeted 4g Queue & Skybridge"

    var showcase: CityFantasyShowcase? { switch self {
        case .carcosa: .yellowKing; case .cthulhu: .cthulhu
        case .godzilla: .kaijuBeam; case .zombies: .zombies
        default: nil } }
    var dayFraction: Double? { switch self {
        case .live, .demoCycle: nil
        case .carcosa, .shroud: 0.84
        case .cthulhu, .godzilla: 0.76
        default: 0.53 } } }

@MainActor struct Timeline {
    private let start: Date, seed: ClusterSnapshot, stormQueue: [PendingJob]
    private var cycle = 0, last = -1
    private(set) var snapshot: ClusterSnapshot
    var pollingInterval: TimeInterval { last < 0 ? WorldClock.dt : last == 0 ? 3 - WorldClock.dt : 3 }

    init(date: Date) { let colby = CityScenario.fixture(.colby, date: date)
        var healthy = CityScenario.healthySnapshot(colby)
        healthy.leases = nil; healthy.staleLeases = []; healthy.stamp(at: date)
        healthy.cpuPending = healthy.cpuPending.map { var job = $0; job.reqNodes = ["n3"]; return job }
        (start, seed, snapshot, stormQueue) = (date, healthy, healthy, Array(colby.gpuPending.prefix(6))) }

    mutating func observation(at date: Date, world: WorldSnapshot?) -> WorldObservation {
        let elapsed = max(0, date.timeIntervalSince(start)), lap = Int(elapsed) / 360, phase = elapsed - Double(lap * 360)
        let t = phase < WorldClock.dt ? -1 : Int(phase)
        if lap != cycle { (cycle, last, snapshot) = (lap, -1, seed) }
        var crashes: [Crash] = []
        for event in [0, 18, 24, 42, 48, 54, 63, 96, 102, 108, 132, 168, 174, 180, 228, 267, 294, 321] where last < event && event <= t {
            let stamp = start.addingTimeInterval(Double(lap * 360 + event))
            switch event {
            case 0: snapshot.reservations = [.init(name: "Inspection", nodes: ["n8"], start: stamp + WorldClock.dt, end: stamp + 54)]
            case 18: snapshot.pending.append(Self.ticket("n7"))
            case 24: finish("n7", at: stamp)
            case 42: finish("n1", at: stamp); finish("n3", at: stamp, cpu: true)
            case 48: promote("n7")
            case 54: snapshot.reservations = nil
            case 63: finish("n10", at: stamp)
            case 96: snapshot.pending.append(Self.ticket("n10"))
            case 102:
                if let f = world?.field {
                    let road = WorldField.road | WorldField.walkable, junction = f.depot.cityCenter.cityShift(.init(dx: 1, dy: 0), 48)
                    if let cell = f.flags.indices.lazy.filter({ f.flags[$0] & (road | WorldField.depotApron) == road && !f.blocksDriving($0) })
                        .min(by: { f.center($0).cityDistance(junction) < f.center($1).cityDistance(junction) }) {
                        crashes = [.init(cell: cell, id: "demo-panic-wreck", ignites: true)] } }
            case 108: promote("n10")
            case 132: finish("n25", at: stamp, cpu: true)
            case 168: snapshot.cpuPending.append(Self.ticket("n25", cpu: true))
            case 174: promote("n25", cpu: true)
            case 180: snapshot.pending = stormQueue
            case 228: snapshot.pending = []
            case 267: snapshot = try! CityScenario.drainedSnapshot(snapshot, node: "n8")
            case 294:
                let i = snapshot.nodes.firstIndex { $0.name == "n8" }!
                snapshot.nodes[i] = seed.nodes[i]
            case 321: snapshot = seed
            default: break } }
        last = t
        snapshot.stamp(at: date)
        return snapshot.fixtureObservation(crashes: crashes, kaijuStrike: (66..<72).contains(t), islandDrill: (6..<12).contains(t)) }

    private static func ticket(_ host: String, cpu: Bool = false) -> PendingJob {
        .init(id: "cycle-\(host)", user: "visitor", name: "forecast", reason: "Resources", limitSeconds: 3600,
              gpuRequests: cpu ? nil : [.init(type: nil, count: 1)], partition: cpu ? "normal" : nil, cpus: cpu ? 4 : nil, reqNodes: [host]) }
    private mutating func finish(_ host: String, at date: Date, cpu: Bool = false) {
        let nodes = cpu ? \ClusterSnapshot.cpuNodes : \ClusterSnapshot.nodes
        let i = snapshot[keyPath: nodes].firstIndex { $0.name == host }!
        var n = snapshot[keyPath: nodes][i]
        let job = n.jobs.removeLast(), idle = n.jobs.isEmpty
        snapshot.staleLeases?.append(.init(id: "end-\(job.id)", profile: n.profile, state: "closed", jobID: job.id,
                                           jobState: "COMPLETED", node: host, expiresAt: date))
        if cpu {
            n.cpu = .init(total: n.cpu?.total, allocated: n.jobs.reduce(0) { $0 + ($1.cpus ?? 0) })
            n.memoryMB = .init(total: n.memoryMB?.total, allocated: n.jobs.reduce(0) { $0 + ($1.memoryMB ?? 0) }) }
        else { n.gres = n.gres.map { .init(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count, used: n.jobs.count) } }
        snapshot[keyPath: nodes][i] = .init(name: host, gres: n.gres, state: idle ? "IDLE" : "MIXED", status: idle ? .idle : .partial,
            stateLabel: idle ? "Idle" : "Mixed", jobs: n.jobs, cpu: n.cpu, memoryMB: n.memoryMB, kind: n.kind, partitions: n.partitions) }
    private mutating func promote(_ host: String, cpu: Bool = false) {
        let nodes = cpu ? \ClusterSnapshot.cpuNodes : \ClusterSnapshot.nodes, queue = cpu ? \ClusterSnapshot.cpuPending : \ClusterSnapshot.pending
        let i = seed[keyPath: nodes].firstIndex { $0.name == host }!
        let j = snapshot[keyPath: queue].remove(at: snapshot[keyPath: queue].firstIndex { $0.id == "cycle-\(host)" }!)
        var node = seed[keyPath: nodes][i]
        node.jobs = [.init(starting: j, on: host, cpus: j.cpus)]
        snapshot[keyPath: nodes][i] = node } }

@MainActor final class CityScenePreview {
    let choice: CitySceneChoice
    let director: CitySceneDriver
    private var startedAt: Date?
    private let prior: ClusterSnapshot?
    private var snapshot: ClusterSnapshot, timeline: Timeline?
    private(set) var latest: WorldObservation?
    private var promoted = false
    var pollingInterval: TimeInterval { timeline?.pollingInterval ?? (choice == .meteor && !promoted ? 1 : 15) }
    init(_ choice: CitySceneChoice, date: Date = .now) {
        self.choice = choice
        let world = CityWorldSimulation()
        var prior: ClusterSnapshot?
        switch choice {
        case .live: preconditionFailure("Live is not a preview")
        case .demoCycle:
            let cycle = Timeline(date: date)
            (timeline, snapshot) = (cycle, cycle.snapshot)
        case .decay: snapshot = CityScenario.vacantSnapshot(date: date)
        case .zombies: snapshot = CityScenario.healthySnapshot(CityScenario.fixture(.colby, date: date))
        case .carcosa, .cthulhu, .godzilla, .golem, .meteor, .shroud, .queue:
            let recipe = switch choice {
            case .carcosa: "stage"
            case .cthulhu, .godzilla: "backlog"
            case .golem: "rebirth"; case .meteor: "meteor"
            case .shroud: "shroud"
            default: "avenue" }
            snapshot = try! CityScenario.replay(recipe, at: date, prior: &prior, ledger: world.siteLedger) }
        director = CitySceneDriver(world)
        self.prior = prior }
    func observation(at date: Date, world: WorldSnapshot? = nil) -> WorldObservation {
        if choice == .meteor, !promoted, let prior, let startedAt, date.timeIntervalSince(startedAt) >= CityWorldDirector.handoffDelay {
            promoted = CityScenario.promoteHandoff(&snapshot, prior: prior) }
        let observation = timeline?.observation(at: date, world: world)
            ?? snapshot.stamped(at: choice == .shroud ? date.addingTimeInterval(-190) : date).fixtureObservation()
        latest = observation
        return observation }
    func seed(scape: CityScape, at date: Date, identity: ClusterIdentity) { guard startedAt == nil else { return }
        startedAt = date
        guard let previous = prior?.stamped(at: date.addingTimeInterval(-12)) else { return }
        director.reconcile(scape: scape.updatingActivity(from: previous), date: previous.generatedAt, reduceMotion: true, identity: identity,
                           observation: previous.fixtureObservation()) } }
@MainActor final class CitySceneSelection: ObservableObject {
    let liveDirector: CitySceneDriver
    @Published private(set) var preview: CityScenePreview?
    var choice: CitySceneChoice { preview?.choice ?? .live }
    var director: CitySceneDriver { preview?.director ?? liveDirector }
    init(liveDirector: CitySceneDriver, initialScene: CitySceneChoice = .live) {
        self.liveDirector = liveDirector
        select(initialScene) }
    func select(_ choice: CitySceneChoice) { if self.choice != choice { preview = choice == .live ? nil : CityScenePreview(choice) } } }

struct CitySceneView: View {
    @Environment(\.cityWindowVisible) private var isWindowVisible
    @StateObject private var selection: CitySceneSelection
    @State private var previewPlotID: String?
    private let liveWorld: (CitySceneDriver) -> CitySceneWorld

    init(store: ClusterStore, palette: AppPalette, isObscured: Bool = false,
        selectedPlotID: Binding<String?> = .constant(nil), focusPlotID: Binding<String?> = .constant(nil),
        identity: ClusterIdentity = ClusterIdentity(), route: CityRoute? = nil, canRoute: Bool = false,
        routerStore: RouterStore? = nil, routerSocketPath: String? = nil, initialScene: CitySceneChoice = .live
    ) {
        _selection = StateObject(wrappedValue: CitySceneSelection(
            liveDirector: CitySceneDriver(CityWorldSimulation(defaults: WindowVisibilityState.captureOverride == nil ? .standard : nil)),
            initialScene: initialScene))
        liveWorld = { director in
            CitySceneWorld(store: store, palette: palette, isObscured: isObscured, director: director,
                           selectedPlotID: selectedPlotID, focusPlotID: focusPlotID, identity: identity,
                           route: route, canRoute: canRoute, routerStore: routerStore, routerSocketPath: routerSocketPath) } }
    var body: some View { var live = liveWorld(selection.liveDirector)
        let obscured = live.isObscured
        live.isObscured = obscured || selection.preview != nil
        return ZStack(alignment: .bottomTrailing) {
            live.opacity(selection.preview == nil ? 1 : 0)
                .allowsHitTesting(selection.preview == nil).accessibilityHidden(selection.preview != nil)
            if let preview = selection.preview {
                CitySceneWorld(store: live.store, palette: live.palette, isObscured: obscured, director: selection.director,
                               selectedPlotID: $previewPlotID, focusPlotID: .constant(nil),
                               identity: ClusterIdentity(clusterUsername: "qzhou29", localUsername: ""), preview: preview)
                    .background(live.palette.background).id(preview.choice) }
            if !obscured, isWindowVisible {
                Picker("City scene", selection: Binding(get: { selection.choice }, set: selectScene)) {
                    ForEach(CitySceneChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .labelsHidden().pickerStyle(.menu).controlSize(.small)
                .frame(width: selection.choice == .live ? 68 : 198)
                .padding(3).background(live.palette.surface, in: RoundedRectangle(cornerRadius: 7))
                .help("City scene · previews use sample data")
                .background(CitySceneScrollOccluder()).padding(.trailing, 10).padding(.bottom, 34) } } }
    private func selectScene(_ choice: CitySceneChoice) { guard choice != selection.choice else { return }
        previewPlotID = nil
        selection.select(choice) }
    nonisolated static func fitCamera(to bounds: CGRect, in viewport: CGSize) -> CityCamera {
        CityCamera.fitting(worldScreenBounds: bounds, in: viewport, margin: 24, labelInset: 30)
    }
    static func framedWorldBounds(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CGRect {
        if staticPaths.matchesFramedScape(scape) { return staticPaths.framedWorldBounds }
        return scape.plots.lazy.map(CitySceneStaticPaths.renderBounds)
            .reduce(staticPaths.projectedGroundBounds) { $0.union($1) } } }

private struct CityKey: View {
    private typealias Style = CityStateStyle
    @State private var page = Style.Page.status
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Reading the city").font(.headline)
            Picker("Section", selection: $page) {
                ForEach(Style.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            Text("Zoom out for site signs. Zoom in for crews and equipment. Hover for exact values.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if page == .status {
                        ForEach(Style.Marks.order, id: \.self) { code in
                            let sign = code.sign
                            HStack(alignment: .top, spacing: 10) {
                                Canvas { context, _ in
                                    sign.forEachPixel { x, y in
                                        context.fill(Path(CGRect(x: 5+x*3, y: 5+y*3, width: 3, height: 3)),
                                            with: .color(Color(hex: sign.pigment.inks.paper)))
                                    }
                                }.frame(width: 25, height: 25).background(CalmCityStyle.paper.color, in: RoundedRectangle(cornerRadius: 4))
                                row(sign.label, sign.reading)
                            }
                        }
                    } else {
                        ForEach(Style.readings) { item in
                            if item.page == page { row(item.title, item.meaning) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
            }.id(page)
        }.padding(14).frame(width: 375, height: 380)
    }
    private func row(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold))
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
private struct CitySceneWorld: View { let store: ClusterStore, palette: AppPalette
    var isObscured: Bool
    let director: CitySceneDriver
    @Binding var selectedPlotID: String?
    @Binding var focusPlotID: String?
    let identity: ClusterIdentity
    var route: CityRoute?, canRoute = false, routerStore: RouterStore?, routerSocketPath: String?, preview: CityScenePreview?
    private var hubInputs: CitySceneHubInputs { .init(store: store, routerStore: routerStore, socketPath: routerSocketPath) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.cityWindowVisible) private var isWindowVisible
    @Environment(\.openCityRouter) private var openRouter

    // The display mailbox, not SwiftUI, carries animation-only snapshots.
    // Layout changes still update a State so the HUD and demand keys reflow.
    @State private var layoutStamp: Date?
    private var publication: CityScenePublication? { layoutStamp == nil ? nil : navigation.latest }
    @State private var publicationSource: SceneInput?
    @State private var isSleeping = false
    @State private var camera = CityCamera(scale: 1, translation: .zero)
    // The compositor follows every event; advance the raster camera only
    // when the retained resolution runs out or the gesture finishes.
    @State private var navigation = Navigation()
    private var listener: CityCamera { navigation.target ?? camera }
    @State private var cameraFlight: CityCameraFlight?
    @State private var band: ZoomBand = .province
    @State private var fittedCamera: CityCamera?
    @State private var viewportSize = CGSize.zero
    @State private var hover = HoverState()
    @State private var tooltipHUD: [CGRect] = []
    @State private var hitSink = CitySceneHitSink()
    @FocusState private var isSceneFocused: Bool
    @State private var bubble: CityWhyBubble?
    @State private var layout: RetainedWorld?
    @State private var worldBuildGate = CityWorldBuildGate()
    @State private var worldBuildTask: Task<Void, Never>?
    @State private var pendingWorld: PendingWorld?
    @State private var baseCoordinator = CityBaseRenderCoordinator()
    @State private var soundOwner = UUID()
    @State private var soundEngine: CitySoundscape.Engine?
    @State private var lastSoundPublish: ContinuousClock.Instant?
    @State private var lastSoundSimulation: ContinuousClock.Instant?
    @State private var lastSoundCamera: CityCamera?
    @State private var soundHovered = false
    @State private var readingGuide = false

    private var worldBounds: CGRect { layout?.paths.framedWorldBounds ?? .null }
    private var hasViewport: Bool { viewportSize.width > 0 && viewportSize.height > 0 }
    private enum SceneInput: Equatable { case live(ClusterSource), preview }
    private var source: SceneInput { preview == nil ? .live(store.activeSource ?? store.preferences.source) : .preview }
    private var requestedSource: SceneInput { preview == nil ? .live(store.preferences.source) : .preview }
    private struct RetainedWorld { var scape: CityScape
        let paths: CitySceneStaticPaths
        var content: ContentKey }
    private struct PendingWorld { let snapshot: ClusterSnapshot, content: ContentKey, source: SceneInput }
    private struct ContentKey: Equatable { let geometry: String, nodes, cpuNodes: [ClusterNode]
        init(_ snapshot: ClusterSnapshot) {
            (geometry, nodes, cpuNodes) = (CityScape.geometrySignature(of: snapshot), snapshot.nodes, snapshot.cpuNodes) } }
    private var isSceneLive: Bool { guard !isSleeping, isWindowVisible, !isObscured else { return false }
        if preview != nil { return true }
        guard store.hasLoaded, source == requestedSource else { return false }
        let snapshot = store.snapshot
        return !snapshot.nodes.isEmpty || !snapshot.cpuNodes.isEmpty }
    private var cadence: TimeInterval { reduceMotion ? 1 : 1 / 12 }
    private struct SoundKey: Equatable {
        let live: Bool
        let prefs: CitySoundscape.Preferences
    }
    private var soundKey: SoundKey {
        SoundKey(live: isSceneLive && publication != nil && publicationSource == requestedSource && source == requestedSource,
                 prefs: .init(enabled: store.preferences.citySoundEnabled, volume: store.preferences.citySoundVolume))
    }
    var body: some View { let live = isSceneLive, source = requestedSource, sound = soundKey
        GeometryReader { proxy in
            Group {
                if let publication, let layout, publicationSource == source, self.source == source {
                    sceneLayers(publication, layout: layout, viewport: proxy.size, live: live)
                } else if live, preview != nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Color.clear } }
            .onChange(of: proxy.size, initial: true) { _, size in
                viewportSize = size
                if live { fitCameraIfNeeded() }
                consumeFocusCommand() } }
        .background(ScrollWheelZoomCapture { location, dy in
            guard isSceneLive, layout != nil, hasViewport else { return false }
            holdZoom()
            zoom(by: exp(-dy * 0.01), anchor: location, viewport: viewportSize)
            return true
        })
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            isSleeping = true
            director.enqueue { $0.interruptObservations() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            isSleeping = false }
        .onChange(of: preview == nil ? store.lastErrorAt : nil) { _, failure in
            if failure != nil { director.enqueue { $0.interruptObservations() } } }
        .onChange(of: live ? source : nil, initial: true) { last, next in
            resetInteraction(focused: next != nil)
            if last != nil { suspendScene() }
            if next != nil { director.enqueue { $0.beginPresentation() } } }
        .task(id: live ? source : nil) {
            guard live else { return }
            // Let AppKit present the retained scene and header before the
            // first new simulation frame requests another raster.
            if publication != nil { await Task.yield() }
            guard !Task.isCancelled else { return }
            ingestCurrentSnapshot(at: .now)
            fitCameraIfNeeded() }
        .background {
            if preview == nil {
                CitySceneDataIngress(store: store, isLive: live, hub: { hubInputs }) {
                    ingestSnapshot($0, at: .now)
                } onSignals: { reconcileSimulation(at: .now) } } }
        .task(id: live ? preview?.choice : nil) { guard live, let preview, preview.choice != .shroud else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(preview.pollingInterval)) } catch { break }
                ingestCurrentSnapshot(at: .now) } }
        .task(id: sound) {
            guard !Task.isCancelled else { return }
            if sound.live, sound.prefs.enabled, sound.prefs.volume > 0, soundEngine == nil {
                soundEngine = CitySoundscape.Engine.shared
            }
            soundEngine?.update(owner: soundOwner, live: sound.live, prefs: sound.prefs)
            if sound.live, sound.prefs.enabled { publishSound(cameraOnly: false, force: true) }
        }
        .onChange(of: camera) { publishSound(cameraOnly: true) }
        .task(id: live && preview == nil && layout != nil) {
            guard live, preview == nil, let directory = CityRenderBenchmark.liveDirectory else { return }
            var index = 0
            while !Task.isCancelled { let start = Date.now
                if let layout, let publication {
                    var stops = CityRenderBenchmark.stops(publication.frame, layout.scape, layout.paths)
                    // Quiet polls still have live allocations worth inspecting. Incidents always take priority.
                    if stops.isEmpty {
                        for plot in layout.scape.plots where plot.facts.jobs.contains(where: \.holdsAllocation) || plot.mode == .lit || plot.mode == .half {
                            let p = plot.footprint.cityCenter, z = publication.frame.sitePoses[plot.id]?.deckZ ?? CityScale.plotSlabHeight
                            stops.append(.init(kind: "allocation", id: plot.id, focus: IsoProjection.project(p.x, p.y, z))) } }
                    if !stops.isEmpty { let stop = stops[index % stops.count]
                        moveCamera(to: .centered(on: stop.focus, scale: CityRenderBenchmark.scales[index % 3], in: viewportSize), animated: true)
                        guard await waitUntil(start + CityCameraFlight.duration + 1.5) else { break }
                        if let current = self.publication, let active = self.layout, active.content.geometry == layout.content.geometry {
                            do { try CityRenderBenchmark.capture(stop, current, active.scape, active.paths, camera, viewportSize, displayScale, store.snapshot, directory) }
                            catch { NSLog("city-tour: %@", error.localizedDescription) }
                            index += 1 } } }
                if !(await waitUntil(start + 8)) { break } } }
        .task(id: live ? publication?.nextWorldBoundary : nil) { guard live, let boundary = publication?.nextWorldBoundary else { return }
            if await waitUntil(boundary) { reconcileSimulation(at: .now) } }
        .onChange(of: identity) { if live { reconcileSimulation(at: .now) } }
        .onChange(of: live ? focusPlotID : nil) { consumeFocusCommand() }
        .onDisappear {
            soundEngine?.update(owner: soundOwner, live: false, prefs: sound.prefs)
            resetInteraction(focused: false)
            suspendScene() }
        .allowsHitTesting(live).accessibilityHidden(!live).clipped() }
    private func displayTick(_ publish: Bool) {
        if let flight = cameraFlight {
            let now = Date.now
            track(flight.camera(at: now))
            if now.timeIntervalSince(flight.start) >= CityCameraFlight.duration {
                cameraFlight = nil
                settleCamera()
            }
        }
        if let quiet = navigation.wheelQuiet {
            if quiet < 2 { navigation.wheelQuiet = quiet + 1 }
            else { navigation.wheelQuiet = nil; settleCamera() }
        }
        if publish { publishSimulation(at: .now) }
    }
    private func waitUntil(_ date: Date) async -> Bool {
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
        return !Task.isCancelled }
    // All retained layers use the same world transform. Insets only move
    // the origin of their backing store, never the camera or gesture anchor.
    private struct Crop {
        let camera: CityCamera, size: CGSize, window: CGRect
        init(_ view: CityCamera, _ viewport: CGSize, _ inset: CGFloat, scale: CGFloat, bias: CGFloat = 0) {
            let limit = CGFloat(CityBaseLayerPolicy.maxTextureSide) / max(1, scale)
            func margin(_ extent: CGFloat, _ amount: CGFloat) -> CGFloat {
                min(ceil(extent * amount), max(0, floor((limit - extent) / 2)))
            }
            let x = margin(viewport.width, inset + bias), y = margin(viewport.height, inset - bias)
            window = CGRect(x: x, y: y, width: viewport.width, height: viewport.height)
            size = CGSize(width: viewport.width + 2*x, height: viewport.height + 2*y)
            camera = .init(scale: view.scale, translation: CGSize(width: view.translation.width + x, height: view.translation.height + y))
        }
        var visible: CGRect { CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size) }
    }
    private func groundWindow(_ pose: CityCamera, viewport: CGSize, band: ZoomBand, world: CityScenePublication,
                              layout: RetainedWorld) -> (key: CityBaseRenderKey, visible: CGRect, demand: CGRect) {
        let zooming = navigation.target != nil && !navigation.isTranslating
        let crop = Crop(pose, viewport, zooming ? 0.04 : 0.20, scale: displayScale)
        let key = CityBaseRenderKey.make(geometrySignature: layout.content.geometry, viewport: crop.size,
            displayScale: displayScale, paletteBucket: world.palette.key, camera: crop.camera, band: band,
            grade: world.frame.atmosphere.grade, snowEpoch: world.frame.directives.world.field.snowEpoch,
            content: CityBaseLayerPolicy.contentBounds(staticPaths: layout.paths), roadConditionID: world.frame.roadCondition?.id,
            sunPeak: world.frame.atmosphere.sunPeak)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: pose, viewport: viewport)
        if zooming || key.terrain.overview { return (key, visible, crop.visible) }
        // Request the next row before the outer edge of the sprite margin
        // reaches it. tileRect already adds a quarter span around the crop.
        let demand = Crop(pose, viewport, 0.35, scale: displayScale).visible
        return (key.aligned(at: pose.scale), visible, demand)
    }
    private func sceneLayers(_ world: CityScenePublication, layout: RetainedWorld, viewport: CGSize, live: Bool
    ) -> some View {
        let scape = layout.scape, staticPaths = layout.paths, date = world.date
        let refreshState: SnapshotRefreshState = preview.map { $0.choice == .shroud ? .stale : .fresh } ?? store.refreshState(at: date)
        let (key, visible, wanted) = groundWindow(camera, viewport: viewport, band: band, world: world, layout: layout)
        let plate = baseCoordinator.displayFrame(for: key, visible: visible)
        let demand = live ? CityBaseDemand(desired: key, visible: wanted, scale: camera.scale,
                                           displayed: plate, interacting: false, fit: fittedCamera?.scale) : nil
        // A street opening paints the incident tile first; the atlas does not depend on another pan.
        let resolution = max(1, floor(CGFloat(CityBaseLayerPolicy.maxTextureSide) / (max(viewport.width, viewport.height, 1) * displayScale)))
        let cached = baseCoordinator.overview?.key
        let currentAtlas = cached?.hasSameLayout(as: key) == true && cached?.sameLight(as: key) == true && cached?.roadConditionID == key.roadConditionID
        let atlas = live && baseCoordinator.frame?.key.hasSameLayout(as: key) == true && !currentAtlas
            ? CityBaseDemand(overview: key, fit: fittedCamera.map { $0.scale * resolution }) : nil
        return ZStack(alignment: .bottomTrailing) {
            let fit = fittedCamera ?? camera
            let zooming = navigation.target != nil && !navigation.isTranslating
            let view = CityRenderer.impactCamera(camera, size: viewport, display: displayScale, fantasy: world.frame.fantasy,
                                                 reduceMotion: reduceMotion, interacting: zooming)
            let inset: CGFloat = view.scale == fit.scale ? 0.32 : zooming ? 0.31 : 0.5
            let raster = Crop(view, viewport, inset, scale: displayScale,
                bias: navigation.isTranslating && view.scale != fit.scale ? navigation.panBias : 0)
            let map = CityCamera(scale: fit.scale * resolution, translation: .init(width: fit.translation.width * resolution, height: fit.translation.height * resolution))
            // Fit has to carry the first mixed drag + pinch, including its
            // leading edge. Use spare texture space outside the map on all sides.
            let survey = Crop(map, CGSize(width: viewport.width * resolution, height: viewport.height * resolution),
                              0.1, scale: displayScale)
            let atlasKey = AtlasKey(layout: staticPaths.agentLayoutID, observation: scape.observationID,
                palette: world.palette.key, grade: world.frame.atmosphere.grade, peak: key.peak,
                flash: CityVoxelFrame.flashLevel(world.frame.lightningFlash(reduceMotion: reduceMotion)), snowEpoch: key.snowEpoch,
                still: reduceMotion, scale: displayScale, fit: survey.camera)
            let input = OverlayInput(publication: world.date, date: date, layout: staticPaths.agentLayoutID,
                camera: raster.camera, band: band, interacting: zooming, still: reduceMotion, theme: store.preferences.appTheme,
                refresh: refreshState, hover: hover.point.map { CGPoint(x: $0.x + raster.window.minX, y: $0.y + raster.window.minY) },
                selected: selectedPlotID, bubble: bubble?.shownAt, route: route,
                hud: tooltipHUD.map { $0.offsetBy(dx: raster.window.minX, dy: raster.window.minY) })
            let job = RenderRequest(input: input, crop: raster, viewport: viewport, scale: displayScale,
                world: world, scape: scape, paths: staticPaths, palette: palette, bubble: bubble, atlas: atlasKey,
                atlasSize: survey.size, fit: fit)
            NativeCity(request: job, plate: plate, atlas: baseCoordinator.overview, rig: navigation,
                       current: view, sink: hitSink, live: live, cadence: cadence, pulse: displayTick)
                .allowsHitTesting(false)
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
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 5)).cityChrome(at: .topLeading) }
            zoomControls.avoidsCityTooltip().padding(10).background(CitySceneScrollOccluder())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if live, canRoute, selectedPlotID == nil { routeChip.cityChrome(at: .topTrailing) } }
        .coordinateSpace(.named(TooltipObstacles.space))
        .onPreferenceChange(TooltipObstacles.self) { [hud = $tooltipHUD] in hud.wrappedValue = $0 }
        .onAppear { isSceneFocused = live }
        .onChange(of: demand, initial: true) { _, demand in
            guard navigation.preparation == nil else { return }
            defer { navigation.prefetched = nil }
            guard let demand else { baseCoordinator.cancel(primaryOnly: true); return }
            guard demand != navigation.prefetched else { return }
            requestBase(demand, layout: layout, frame: world.frame) }
        .onChange(of: atlas, initial: true) { _, atlas in
            if let atlas { requestBase(atlas, layout: layout, frame: world.frame, background: true) } } }
    @MainActor private final class Navigation {
        weak var surface: NativeCity.Surface?
        var latest: CityScenePublication?
        var crowdLOD = CrowdLOD()
        var drag: CGSize?, magnification: CGFloat?, target: CityCamera?
        // Quiet *presentations*, not elapsed milliseconds. A busy compositor
        // cannot accidentally finish a wheel gesture between two queued events.
        var wheelQuiet: UInt8?
        var deferredIngress = false, zoomed = false
        var prefetched: CityBaseDemand?
        // Redistribute the same overscan budget along the axis of motion.
        // Keep both ends buffered: the next tick can reverse the drag.
        var panBias: CGFloat = 0
        var preparation: Task<Void, Never>?
        // Translation does not change the pitch or the world-space crop of
        // the retained planes, so their normal depth-sorted timeline can run.
        var isTranslating: Bool {
            drag != nil && magnification == nil && wheelQuiet == nil &&
            target?.scale == surface?.detail.origin?.scale
        }
        func hitPoint(_ location: CGPoint, in view: CityCamera) -> CGPoint {
            guard let origin = surface?.detail.origin else { return location }
            return origin.apply((surface?.presentedView ?? view).invert(location))
        }
        func show(_ settled: CityCamera) { surface?.follow(target ?? settled) }
    }
    private struct AtlasKey: Equatable {
        let layout, observation: UUID, palette: Int, grade: Grade, peak, flash: UInt8, snowEpoch: UInt32
        let still: Bool, scale: CGFloat, fit: CityCamera
    }
    private struct RenderRequest: Sendable {
        var input: OverlayInput
        let crop: Crop, viewport: CGSize, scale: CGFloat
        var world: CityScenePublication
        let scape: CityScape, paths: CitySceneStaticPaths
        let palette: AppPalette, bubble: CityWhyBubble?, atlas: AtlasKey, atlasSize: CGSize
        let fit: CityCamera

        func render(survey: Bool, sprites spritePool: CityLayerImage.Pool, sky skyPool: CityLayerImage.Pool,
                    motion: CityMotionPacker, lod: CityDetail.History) -> Pixels? {
            let camera = survey ? atlas.fit : input.camera, size = survey ? atlasSize : crop.size
            var painter = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: input.still,
                densityStages: world.densityStages, isInteracting: survey || input.interacting)
            painter.separatePrecipitation = !input.still
            painter.outputScale = survey ? fit.scale : lod.settle(camera.scale, tracking: input.interacting)
            let sink = survey ? nil : CitySceneHitSink()
            let frame = world.frame
            guard let sprites = CityInk.layer(size: size, scale: scale, pool: spritePool, { ink in
                motion.capture(&ink, viewport: crop.window, enabled: !survey && !input.still) { ink in
                    painter.drawLiveOverlay(context: &ink, size: size, date: input.date, sample: world.palette.sample,
                        palette: palette, camera: camera, band: survey ? ZoomBand(scale: fit.scale) : input.band,
                        frame: frame, refreshState: input.refresh, hoverPoint: survey ? nil : input.hover,
                        selectedPlotID: survey ? nil : input.selected, bubble: survey ? nil : bubble,
                        route: survey ? nil : input.route, hitSink: sink, tooltipHUD: survey ? [] : input.hud,
                        window: survey ? nil : crop.window)
                }
            }) else { return nil }
            let sky = survey ? nil : CityInk.layer(size: viewport, scale: scale, pool: skyPool) { ink in
                painter.drawBackdrop(context: &ink, size: viewport, sample: world.skySample, beat: frame.beat,
                    date: input.date, atmosphere: frame.atmosphere, wind: frame.mood.wind, cloudTravel: frame.cloudTravel,
                    shootingStars: frame.fantasy.stars, omens: frame.directives.skyOmens)
            }
            return Pixels(origin: camera, size: size, sprites: sprites, sky: sky, picks: sink?.picks, sheet: motion.result)
        }
        func recipes() -> [CityVoxelCache.Bake] {
            let painter = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: input.still, densityStages: world.densityStages)
            // Warm the actual province and middle sampling pitches, not
            // merely the two zoom factors adjacent to the current lens.
            let mid = max(fit.scale, 1.1 / scale), ratio = mid / fit.scale
            return [painter.warmup(world, camera: fit, viewport: viewport, scale: scale),
                    painter.warmup(world, camera: .init(scale: mid, translation: .init(width: fit.translation.width * ratio,
                        height: fit.translation.height * ratio)), viewport: CGSize(width: viewport.width * ratio,
                        height: viewport.height * ratio), scale: scale)].flatMap { $0 }
        }
    }
    private struct Pixels: Sendable {
        let origin: CityCamera, size: CGSize, sprites: CityLayerImage, sky: CityLayerImage?, picks: CitySceneHitSink.Picks?
        let sheet: CityMotionSheet?
    }
    // The condition guards just the mailbox. No drawing, layout, release of
    // stale scenes or main-actor callback takes place with the lock held.
    private final class RasterWorker: @unchecked Sendable {
        private let condition = NSCondition()
        private var pending: RenderRequest?, stopped = false
        private let present: @MainActor @Sendable (AtlasKey, Pixels) -> Void
        private let survey: Bool
        init(survey: Bool, _ present: @escaping @MainActor @Sendable (AtlasKey, Pixels) -> Void) {
            self.survey = survey
            self.present = present
            let thread = Thread { [self] in run() }
            thread.name = survey ? "City survey" : "City raster"
            thread.qualityOfService = survey ? .utility : .userInitiated
            thread.start()
        }
        func submit(_ request: RenderRequest?) {
            var old = request
            condition.lock()
            swap(&pending, &old)
            if request == nil { stopped = true }
            condition.signal()
            condition.unlock()
        }
        private func run() {
            let cache = CityVoxelCache.shared
            cache.relightsAsync = true
            let skyPool = CityLayerImage.Pool(), spritePool = CityLayerImage.Pool()
            let motion = CityMotionPacker(), lod = CityDetail.History()
            var last: AtlasKey?, recipes = [CityVoxelCache.Bake]()
            while true {
                condition.lock()
                while !stopped && pending == nil && recipes.isEmpty { condition.wait() }
                let done = stopped
                let request = pending
                pending = nil
                condition.unlock()
                if done { return }
                autoreleasepool {
                    if let item = request {
                        let key = item.atlas
                        if let pixels = item.render(survey: survey, sprites: spritePool, sky: skyPool, motion: motion, lod: lod) {
                            Task { @MainActor [present] in present(key, pixels) }
                        }
                        if !survey, last?.layout != key.layout || last?.observation != key.observation || last?.scale != key.scale {
                            recipes = item.recipes().reversed()
                            last = key
                        }
                    }
                    if survey { return }
                    // Budget speculative work independently of frame demand.
                    // A single model is the smallest indivisible raster job.
                    let end = ContinuousClock.now + .milliseconds(3)
                    while ContinuousClock.now < end, let job = recipes.popLast() { cache.bake(job) }
                }
            }
        }
    }
    @MainActor private final class Plane {
        let layer = CALayer(), ground = CALayer(), sprites = CALayer()
        private(set) var origin: CityCamera?, plate: CityBaseFrame?
        private struct Track {
            let from, to: CGPoint
            func point(_ t: CGFloat) -> CGPoint {
                CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            }
        }
        private var anchors: [String: Track] = [:], next: [String: Track] = [:]
        private var slots: [CALayer] = []
        private var surface: CityLayerImage?, started: CFTimeInterval = 0, duration: CFTimeInterval = 0
        private func progress(_ now: CFTimeInterval) -> CGFloat {
            duration > 0 ? max(0, min(1, (now - started) / duration)) : 1
        }
        // An interrupted trajectory starts at the currently displayed world
        // point, reprojected through the replacement crop. Never interpolate
        // screen coordinates from different camera origins.
        private func install(_ sheet: CityMotionSheet?, origin: CityCamera, now: CFTimeInterval) {
            let f = progress(now)
            // Absorb small publication jitter without coasting past the
            // destination. Rebase each leg from the actually presented point.
            let interval = min(0.25, max(1 / 60, now - started))
            duration = started == 0 ? 0 : max(interval, 0.8 * duration) * 1.08
            started = now
            next.removeAll(keepingCapacity: true)
            // CA interpolates in the compositor even if the host is busy at a
            // subsequent refresh. It copies the transition on add; reuse the
            // descriptor across this bounded sheet, never per display tick.
            let move = CABasicAnimation(keyPath: "position")
            move.beginTime = now
            move.duration = duration
            move.timingFunction = CAMediaTimingFunction(name: .linear)
            move.fillMode = .backwards
            let slices = sheet?.slices ?? []
            for (index, slice) in slices.enumerated() {
                if index == slots.count {
                    let tile = CALayer()
                    tile.anchorPoint = .zero
                    tile.magnificationFilter = .nearest
                    tile.minificationFilter = .nearest
                    sprites.addSublayer(tile)
                    slots.append(tile)
                }
                let tile = slots[index]
                tile.contents = sheet?.image.contents
                tile.contentsRect = slice.uv
                tile.bounds = CGRect(origin: .zero, size: slice.rect.size)
                let end = slice.rect.origin, point = anchors[slice.id]?.point(f) ?? slice.previous
                let start = CGPoint(x: end.x + (point.x - slice.anchor.x) * origin.scale,
                                    y: end.y + (point.y - slice.anchor.y) * origin.scale)
                tile.position = end
                tile.isHidden = false
                if duration > 0 && start != end {
                    move.fromValue = start
                    move.toValue = end
                    tile.add(move, forKey: "travel")
                } else { tile.removeAnimation(forKey: "travel") }
                next[slice.id] = .init(from: point, to: slice.anchor)
            }
            for i in slices.count..<slots.count where !slots[i].isHidden {
                slots[i].removeAnimation(forKey: "travel")
                slots[i].contents = nil; slots[i].isHidden = true
            }
            swap(&anchors, &next)
            surface = sheet?.image
        }
        private var buffer: CityLayerImage?
        private var plateOrigin: CityCamera?
        init(_ root: CALayer) {
            layer.anchorPoint = .zero
            layer.masksToBounds = true
            for child in [ground, sprites] {
                child.magnificationFilter = .nearest
                child.minificationFilter = .nearest
                child.actions = ["contents": NSNull()]
                layer.addSublayer(child)
            }
            root.addSublayer(layer)
        }
        func place(_ pixels: Pixels, plate: CityBaseFrame?, scale: CGFloat, now: CFTimeInterval) {
            install(pixels.sheet, origin: pixels.origin, now: now)
            origin = pixels.origin
            layer.bounds = CGRect(origin: .zero, size: pixels.size)
            sprites.frame = layer.bounds
            sprites.contentsScale = scale
            sprites.contents = pixels.sprites.contents
            buffer = pixels.sprites
            rebase(plate, scale: scale)
        }
        func rebase(_ base: CityBaseFrame?, scale: CGFloat) {
            guard let base, let origin else { return }
            // Gestures transform the parent. The plate’s local geometry only
            // changes when replacing the source tile or its backing camera.
            let replace = plate?.image !== base.image || ground.contents == nil
            guard replace || plateOrigin != origin else { return }
            plateOrigin = origin
            let exact = CityBaseLayerPolicy.samplesOneToOne(pixelScale: base.pixelScale, cameraScale: origin.scale, displayScale: scale)
            ground.minificationFilter = exact ? .nearest : .linear
            ground.frame = CityBaseLayerPolicy.destinationRect(tile: base.projectedRect, camera: origin)
            if replace {
                ground.contents = base.display?.contents as AnyObject? ?? base.image
                plate = base
            }
        }
        func spans(_ view: CityCamera, bounds: CGRect) -> Bool {
            guard let origin, sprites.contents != nil,
                  view.scale <= origin.scale * CityDetail.maxMagnification else { return false }
            return layer.bounds.contains(origin.placing(CityBaseLayerPolicy.visibleProjectedRect(camera: view, viewport: bounds.size)))
        }
        func show(_ view: CityCamera) -> CGRect {
            guard let origin else { return .null }
            let k = view.scale / origin.scale
            let offset = CGPoint(x: view.translation.width - k * origin.translation.width,
                                 y: view.translation.height - k * origin.translation.height)
            layer.position = offset
            layer.setAffineTransform(.init(scaleX: k, y: k))
            return CGRect(origin: offset, size: CGSize(width: layer.bounds.width * k, height: layer.bounds.height * k))
        }
    }
    private struct NativeCity: NSViewRepresentable {
        let request: RenderRequest, plate: CityBaseFrame?, atlas: CityBaseFrame?, rig: Navigation, current: CityCamera, sink: CitySceneHitSink
        let live: Bool, cadence: TimeInterval, pulse: (Bool) -> Void
        final class Surface: NSView {
            private var link: CADisplayLink?, pulse: ((Bool) -> Void)?, request: RenderRequest?
            private var period: TimeInterval = 0, due: CFTimeInterval = 0, tick: CFTimeInterval = 0
            private var readyMap: (AtlasKey, Pixels)?, readyDetail: (AtlasKey, Pixels)?
            private var tracking: CityCamera?, settlingLens: CityCamera?
            private(set) var presentedView: CityCamera?
            private func drive(_ city: NativeCity) {
                period = city.cadence
                pulse = city.live ? city.pulse : nil
                if !city.live {
                    link?.invalidate(); link = nil; due = 0
                } else if link == nil {
                    let display = displayLink(target: self, selector: #selector(refresh(_:)))
                    display.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
                    display.add(to: .main, forMode: .common)
                    link = display
                }
            }
            func advance(_ next: CityScenePublication, selection: UUID, camera: CityCamera,
                         refresh: SnapshotRefreshState?) -> Bool {
                guard var job = request, job.atlas.observation == selection,
                      refresh == nil || refresh == job.input.refresh, camera == settled,
                      job.world.nextWorldBoundary == next.nextWorldBoundary,
                      job.world.frame.roadCondition?.id == next.frame.roadCondition?.id,
                      job.atlas.palette == next.palette.key, job.atlas.grade == next.frame.atmosphere.grade,
                      job.atlas.snowEpoch == next.frame.directives.world.field.snowEpoch,
                      job.atlas.peak == CityPixelLighting.Sky.peak(next.frame.atmosphere.sunPeak),
                      job.atlas.flash == CityVoxelFrame.flashLevel(next.frame.lightningFlash(reduceMotion: job.input.still)),
                      job.input.hover == nil, job.input.bubble == nil,
                      CityRenderer.impactCamera(camera, size: job.viewport, display: job.scale, fantasy: next.frame.fantasy,
                          reduceMotion: job.input.still, interacting: job.input.interacting) == camera else { return false }
                job.input.publication = next.date
                job.input.date = next.date
                job.world = next
                request = job
                last = job.input
                worker?.submit(job)
                return true
            }
            func follow(_ camera: CityCamera) { tracking = camera }
            @objc private func refresh(_ link: CADisplayLink) {
                tick = link.targetTimestamp
                let publish = tick + 0.0005 >= due
                if publish {
                    due += period
                    if due <= tick { due = tick + period }
                }
                pulse?(publish)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                // Limit atlas transfers: a single detail and a single survey
                // can be installed per refresh. Producers replace stale jobs.
                if let (key, frame) = readyDetail { readyDetail = nil; present(key, frame) }
                if let (key, frame) = readyMap { readyMap = nil; present(key, frame) }
                if let tracking { self.tracking = nil; show(rig?.target ?? settled ?? tracking) }
                if let target = settlingLens { show(target) }
                advanceWeather()
                CATransaction.commit()
            }
            // A keyframe cannot advect hundreds of independently occluded
            // particles. Evaluate the same analytic volume on a dedicated
            // lane, only for the displayed viewport, at most one job ahead.
            private final class WeatherLane: @unchecked Sendable {
                let queue = DispatchQueue(label: "City precipitation", qos: .userInitiated)
                private let pool = CityLayerImage.Pool() // queue-confined
                func render(_ job: RenderRequest, view: CityCamera, beat: Double) -> CityLayerImage? {
                    let sample = job.world.palette.sample, field = job.world.frame
                    let sky = CityVoxelCache.shared.sky(time: CityPixelLighting.Sky.epoch(sample),
                        grade: job.atlas.grade, peak: job.atlas.peak)
                    let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: view, viewport: job.viewport)
                    return CityInk.layer(size: job.viewport, scale: job.scale, pool: pool) { ink in
                        ink.translateBy(x: view.translation.width, y: view.translation.height)
                        ink.scaleBy(x: view.scale, y: view.scale)
                        CityRenderer.drawWeather(in: &ink, frame: field, time: beat, visible: visible,
                            scale: view.scale, terrain: job.paths.terrain, sky: sky, still: false)
                    }
                }
            }
            private let rainLane = WeatherLane(), weather = CALayer()
            private var weatherBusy = false, rainBuffer: CityLayerImage?, weatherOrigin: CityCamera?
            private var weatherReady: (UUID, CityCamera, CityLayerImage)?
            private var weatherBeat: Double?, weatherStamp: CFTimeInterval = 0
            private func advanceWeather() {
                guard let job = request, !job.input.still, let view = presentedView ?? rig?.target ?? settled,
                      CityWeatherFX.showsParticles(job.world.frame.atmosphere, .init(scale: view.scale, display: job.scale)) else {
                    if rainBuffer != nil { weather.contents = nil; rainBuffer = nil; weatherOrigin = nil }
                    weatherReady = nil; weatherBeat = nil
                    return
                }
                if let (layout, camera, image) = weatherReady, layout == job.atlas.layout {
                    weather.contents = image.contents
                    weather.bounds = bounds
                    rainBuffer = image; weatherOrigin = camera
                }
                weatherReady = nil
                if let source = weatherOrigin {
                    let k = view.scale / source.scale
                    weather.isHidden = k > CityDetail.maxMagnification
                    weather.position = .init(x: view.translation.width - k * source.translation.width,
                                             y: view.translation.height - k * source.translation.height)
                    weather.setAffineTransform(.init(scaleX: k, y: k))
                }
                guard !weatherBusy else { return }
                let now = job.world.frame.beat
                if weatherBeat != now { weatherBeat = now; weatherStamp = tick }
                let beat = now + min(max(0, tick - weatherStamp), period)
                weatherBusy = true
                rainLane.queue.async { [rainLane, weak self] in
                    let pixels = autoreleasepool { rainLane.render(job, view: view, beat: beat) }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.weatherBusy = false
                        if let pixels, self.link != nil { self.weatherReady = (job.atlas.layout, view, pixels) }
                    }
                }
            }
            let sky = CALayer(), detail: Plane, survey: Plane
            private var worker: RasterWorker?, mapWorker: RasterWorker?, last: OverlayInput?, key: AtlasKey?, crop: CGSize?
            private weak var rig: Navigation?
            private var skyBuffer: CityLayerImage?
            private var requestedMap: AtlasKey?
            private var base: CityBaseFrame?, overview: CityBaseFrame?, sink: CitySceneHitSink?, settled: CityCamera?
            override var isFlipped: Bool { true }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
            init() {
                let root = CALayer()
                root.masksToBounds = true
                root.addSublayer(sky)
                survey = Plane(root); detail = Plane(root)
                weather.anchorPoint = .zero
                weather.magnificationFilter = .nearest
                root.addSublayer(weather)
                super.init(frame: .zero)
                layer = root
                wantsLayer = true
                // The full survey can take several hundred milliseconds. It must
                // never occupy the lane advancing the street crop under a drag.
                let display: @MainActor @Sendable (AtlasKey, Pixels) -> Void = { [weak self] key, pixels in
                    guard let self else { return }
                    if pixels.picks == nil { self.readyMap = (key, pixels) }
                    else { self.readyDetail = (key, pixels) }
                }
                worker = RasterWorker(survey: false, display)
                mapWorker = RasterWorker(survey: true, display)
            }
            required init?(coder: NSCoder) { nil }
            func stop() {
                link?.invalidate(); link = nil; pulse = nil; request = nil
                readyMap = nil; readyDetail = nil
                weather.contents = nil; rainBuffer = nil; weatherReady = nil
                worker?.submit(nil); worker = nil
                mapWorker?.submit(nil); mapWorker = nil
            }
            override func layout() { super.layout(); sky.frame = bounds }
            func update(_ city: NativeCity) {
                drive(city)
                let request = city.request
                self.request = request
                rig = city.rig; city.rig.surface = self
                settled = city.current; sink = city.sink
                base = city.plate; overview = city.atlas
                CATransaction.begin(); CATransaction.setDisableActions(true)
                if key?.layout != request.atlas.layout {
                    presentedView = nil; settlingLens = nil
                    detail.sprites.contents = nil; survey.sprites.contents = nil
                    detail.ground.contents = nil; survey.ground.contents = nil
                }
                let next = request.atlas
                // Full-map relighting is speculative while a gesture owns the
                // camera. Coalesce weather changes without delaying a new world.
                if requestedMap != next, city.rig.target == nil || requestedMap?.layout != next.layout ||
                    requestedMap?.observation != next.observation || requestedMap?.fit != next.fit {
                    mapWorker?.submit(request)
                    requestedMap = next
                }
                if key != next || last != request.input || crop != request.crop.size {
                    let tracking = request.input.interacting && city.rig.target != nil
                    // In the first part of a pinch the full-map image already
                    // samples the same world more densely than a new crop. Leave
                    // the raster lane free for the first pitch above the map.
                    let redundant = tracking && key == next && last?.publication == request.input.publication &&
                        city.current.scale <= (survey.origin?.scale ?? 0) && survey.spans(city.current, bounds: bounds)
                    key = next; last = request.input; crop = request.crop.size
                    if !redundant { worker?.submit(request) }
                }
                show(city.rig.target ?? city.current)
                CATransaction.commit()
            }
            private func present(_ produced: AtlasKey, _ pixels: Pixels) {
                guard let key, produced.layout == key.layout, produced.observation == key.observation,
                      let settled, worker != nil else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                if let picks = pixels.picks {
                    sky.frame = bounds; sky.contents = pixels.sky?.contents; skyBuffer = pixels.sky
                    detail.place(pixels, plate: base, scale: produced.scale, now: tick)
                    sink?.present(picks)
                } else if produced == key || (survey.sprites.contents == nil && produced.fit == key.fit) {
                    survey.place(pixels, plate: overview, scale: produced.scale, now: tick)
                }
                show(rig?.target ?? settled)
                CATransaction.commit()
            }
            // An instantaneous focus jump may cross several unprepared
            // pitches. Move the focus immediately, but never blow an old
            // low-resolution plane up to the requested zoom. The worker
            // always receives the *final* pitch, not these in-between steps.
            private func drawableLens(_ target: CityCamera) -> CityCamera {
                guard let key, let source = detail.origin, let base else { return target }
                let backing = min(source.scale, base.pixelScale / key.scale)
                let atlas = min(survey.origin?.scale ?? 0, (overview?.pixelScale ?? 0) / key.scale)
                var limit = CityDetail.maxMagnification * max(backing, atlas)
                if settlingLens != nil, let old = presentedView, old.scale < target.scale {
                    let intermediate = min(limit, old.scale * 1.23)
                    let focus = target.invert(bounds.cityCenter)
                    let step = CityCamera.centered(on: focus, scale: intermediate, in: bounds.size)
                    // A new close-up does not necessarily contain the wider
                    // intermediate view. Never expose an enlarged survey rim.
                    if detail.spans(step, bounds: bounds) || intermediate <= atlas * CityDetail.maxMagnification {
                        limit = intermediate
                    }
                }
                if target.scale > limit && limit > 0 {
                    settlingLens = target
                    return .centered(on: target.invert(bounds.cityCenter), scale: limit, in: bounds.size)
                }
                // On a quick zoom-out the previous close-up can run out of
                // border before its replacement arrives. Limit only that
                // part of the zoom, never a translation. Leave the worker's
                // requested view untouched so the new crop releases it.
                if target.scale < source.scale, target.scale > atlas * CityDetail.maxMagnification,
                   let prior = presentedView, target.scale < prior.scale || settlingLens != nil {
                    let focus = target.invert(bounds.cityCenter), pivot = source.apply(focus)
                    let size = detail.layer.bounds.size
                    let dx = min(pivot.x, size.width - pivot.x), dy = min(pivot.y, size.height - pivot.y)
                    if dx > 0, dy > 0 {
                        let floor = source.scale * max(bounds.midX / dx, bounds.midY / dy)
                        if floor > target.scale, floor <= min(prior.scale, limit) {
                            settlingLens = target
                            return .centered(on: focus, scale: floor, in: bounds.size)
                        }
                    }
                }
                settlingLens = nil
                return target
            }
            func show(_ requested: CityCamera) {
                let view = drawableLens(requested)
                presentedView = view
                CATransaction.begin(); CATransaction.setDisableActions(true)
                // The survey is denser than Fit. During the first pinch it can
                // be the best sprite source even when Fit covers every point.
                let mapIsSharper = last?.interacting == true && (survey.origin?.scale ?? 0) >= view.scale &&
                    (detail.origin?.scale ?? 0) < view.scale
                let useAtlas = (mapIsSharper || !detail.spans(view, bounds: bounds)) && survey.spans(view, bounds: bounds)
                let covered = !useAtlas && detail.show(view).contains(bounds)
                if !covered { _ = survey.show(view) }
                detail.layer.isHidden = useAtlas
                survey.layer.isHidden = covered
                if let key {
                    if !useAtlas { detail.rebase(base, scale: key.scale) }
                    if !survey.layer.isHidden {
                        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: view, viewport: bounds.size)
                        let plate = base.flatMap { frame in
                            frame.projectedRect.contains(visible.intersection(frame.key.content)) &&
                            frame.pixelScale > (overview?.pixelScale ?? 0) ? frame : nil
                        }
                        survey.rebase(plate ?? overview, scale: key.scale)
                    }
                }
                CATransaction.commit()
            }
        }
        func makeNSView(context: Context) -> Surface { Surface() }
        func updateNSView(_ view: Surface, context: Context) { view.update(self) }
        static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }
    }
    private func interactionSurface(_ scape: CityScape, viewport: CGSize, date: Date) -> some View {
        Color.clear.contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(point) = phase, navigation.target == nil { hover.point = point }
                else { hover.point = nil } }
            .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                let prev = navigation.drag ?? .zero
                hover.point = nil
                navigation.drag = value.translation
                pan(by: CGSize(width: value.translation.width - prev.width, height: value.translation.height - prev.height))
            }.onEnded { _ in navigation.drag = nil; settleCamera() })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                let anchor = CGPoint(x: value.startAnchor.x * viewport.width, y: value.startAnchor.y * viewport.height)
                let factor = value.magnification / (navigation.magnification ?? 1)
                navigation.magnification = value.magnification
                zoom(by: factor, anchor: anchor, viewport: viewport)
            }.onEnded { _ in navigation.magnification = nil; settleCamera() })
            .simultaneousGesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { tap in
                switch tap {
                case let .first(value):
                    switch hitSink.target(at: navigation.hitPoint(value.location, in: listener)) {
                    case let .plot(id), let .civicIsland(id):
                        select(id, in: scape)
                    case nil: resetFromControl()
                    default: break }
                case let .second(value): handleTap(at: navigation.hitPoint(value.location, in: listener), date: date) }
            })
            .focusable().focused($isSceneFocused)
            .onKeyPress(keys: [.escape, "+", "=", "-", "0"]) { press in
                switch press.key {
                case .escape where selectedPlotID != nil: selectedPlotID = nil
                case .escape, "0": resetFromControl()
                case "-": zoomFromControl(by: 1 / 1.4)
                default: zoomFromControl(by: 1.4) }
                return .handled } }
    private struct OverlayInput: Equatable {
        var publication, date: Date
        let layout: UUID, camera: CityCamera, band: ZoomBand, interacting, still: Bool
        let theme: AppTheme, refresh: SnapshotRefreshState, hover: CGPoint?, selected: String?, bubble: Date?, route: CityRoute?, hud: [CGRect]
    }
    private func publishSimulation(at date: Date) {
        guard isSceneLive, let layout, pendingWorld == nil, publicationSource == requestedSource,
              director.previousObservation != nil else { return }
        let opening = publication?.frame.directives.world.step ?? 0
        navigation.crowdLOD.update(camera, viewportSize, display: displayScale, dt: date.timeIntervalSince(publication?.date ?? date))
        director.submit { [band, reduceMotion, choice = preview?.choice, lod = navigation.crowdLOD] world in
            CityScenePublication(director: world, scape: layout.scape, paths: layout.paths, date: date,
                                 band: band, reduceMotion: reduceMotion, preview: choice, lod: lod)
        } deliver: { result in
            guard isSceneLive, pendingWorld == nil, self.layout?.paths.agentLayoutID == layout.paths.agentLayoutID else { return }
            let direct = opening >= 8 && selectedPlotID == nil && bubble == nil &&
                navigation.surface?.advance(result, selection: layout.scape.observationID, camera: camera,
                    refresh: preview == nil ? store.refreshState(at: result.date) : nil) == true
            navigation.latest = result
            if !direct { layoutStamp = result.date }
            if opening < 8, camera == fittedCamera, result.frame.directives.world.step != opening { focusPreview(in: layout.scape) }
            publishSound(cameraOnly: false)
        }
    }
    private func publishSound(cameraOnly: Bool, force: Bool = false) {
        guard let soundEngine, soundKey.live, soundKey.prefs.enabled, soundKey.prefs.volume > 0,
              let publication, let layout, hasViewport else { return }
        let now = ContinuousClock.now
        if !force {
            if let lastSoundPublish, lastSoundPublish.duration(to: now) < .seconds(1.0 / 30) { return }
            if cameraOnly {
                guard lastSoundCamera != listener else { return }
            } else if let lastSoundSimulation,
                      lastSoundSimulation.duration(to: now) < .seconds(cadence * 0.97) { return }
        }
        soundEngine.publish(owner: soundOwner, frame: publication.frame, scape: layout.scape, camera: listener,
                            viewport: viewportSize, night: publication.palette.sample.night)
        lastSoundPublish = now
        lastSoundCamera = listener
        if !cameraOnly { lastSoundSimulation = now }
    }
    private func resetInteraction(focused: Bool) {
        if let target = navigation.target { camera = target; updateBand() }
        navigation.preparation?.cancel()
        navigation.preparation = nil
        (navigation.wheelQuiet, navigation.target) = (nil, nil)
        navigation.prefetched = nil
        navigation.zoomed = false
        (navigation.drag, navigation.magnification, navigation.deferredIngress) = (nil, nil, false)
        (isSceneFocused, hover.point, bubble, cameraFlight) = (focused, nil, nil, nil) }
    private func suspendScene() {
        director.endPresentation()
        director.enqueue { $0.interruptObservations() }
        cancelWorldBuild()
        baseCoordinator.cancel() }
    private func ingestCurrentSnapshot(at date: Date) {
        ingestSnapshot(preview?.observation(at: date, world: publication?.frame.directives.world).snapshot ?? store.snapshot, at: date) }
    private func ingestSnapshot(_ snapshot: ClusterSnapshot, at date: Date) {
        if navigation.target != nil { navigation.deferredIngress = true; return }
        guard isSceneLive, rebuildScapeIfNeeded(snapshot: snapshot) else { return }
        reconcileSimulation(at: date, snapshot: snapshot)
        consumeFocusCommand() }
    private func fitCameraIfNeeded() {
        guard let layout, !layout.scape.plots.isEmpty, hasViewport else { return }
        let fit = CitySceneView.fitCamera(to: worldBounds, in: viewportSize)
        if fittedCamera == nil || fittedCamera == camera { camera = fit; updateBand() }
        fittedCamera = fit }
    private func reconcileSimulation(at date: Date, snapshot: ClusterSnapshot? = nil) {
        if navigation.target != nil { navigation.deferredIngress = true; return }
        guard isSceneLive, let layout, pendingWorld == nil else { return }
        if let preview { guard let observation = preview.latest else { return }
            preview.seed(scape: layout.scape, at: date, identity: identity)
            director.reconcile(scape: layout.scape, date: date, reduceMotion: reduceMotion, identity: identity, observation: observation)
        } else if case let .live(cluster) = source {
            guard snapshot != nil || publicationSource == source && director.previousObservation?.snapshot == store.snapshot else { return }
            let hub = hubInputs, observation = WorldObservation(snapshot: snapshot ?? store.snapshot, telemetry: store.gpuTelemetry,
                                               harness: hub.harness, board: hub.board, hubEvents: hub.events, router: hub.router)
            director.reconcile(scape: layout.scape, date: date, reduceMotion: reduceMotion, identity: identity,
                               observation: observation, clusterID: cluster.identity)
            if store.isCachedSnapshot || store.errorMessage != nil { director.enqueue { $0.interruptObservations() } } }
        publicationSource = source
        publishSimulation(at: date) }
    private func consumeFocusCommand() {
        guard let layout, isSceneLive, pendingWorld == nil, hasViewport, let id = focusPlotID else { return }
        focusPlotID = nil
        select(id, in: layout.scape) }
    private func requestBase(_ demand: CityBaseDemand, layout: RetainedWorld, frame: CityFrameState, background: Bool = false) {
        let key = demand.key, request = CityGroundPlateRequest(scape: layout.scape, staticPaths: layout.paths,
                                             sample: CityPalette.sample(for: key.paletteBucket), key: key, cameraScale: demand.scale,
                                             roadCondition: frame.roadCondition, snow: CitySnowSnapshot(frame.directives.world.field))
        let prior = background ? nil : baseCoordinator.frame
        baseCoordinator.request(key: key, delay: demand.delay, background: background) {
            CityGroundPlate.render(request, reusing: prior, live: true)
        }
    }
    private func updateBand() { let next = ZoomBand.next(from: band, scale: camera.scale)
        if next != band { band = next } }
    func hud(for plot: CityPlot, isStale: Bool = false, now: Date = Date.now, viewportHeight: CGFloat = 600, frame: CityFrameState) -> CityHUDView {
        let blocker = frame.directives.telemetry.ledger.fullNodeBlocker(for: plot)
        let gpuTelemetry = preview == nil ? store.gpuTelemetry : frame.telemetry
        return CityHUDView(plot: plot, isStale: isStale, lastSuccessfulAt: preview == nil ? store.lastSuccessfulAt : now,
            sshHost: preview == nil ? (store.activeSource?.sshHost ?? "") : "", palette: palette, identity: identity,
            availableHeight: viewportHeight, gpuTelemetry: gpuTelemetry,
            showsSSHCommand: preview == nil && store.activeSource?.usesSSH == true && !store.isStatusPageFallback,
            showsTelemetry: !gpuTelemetry.isEmpty, now: now, activity: frame.activityText(for: plot.id, includesQueue: blocker == nil),
            blocker: blocker, scheduler: preview == nil ? store.snapshot : preview?.latest?.snapshot, onDismiss: { selectedPlotID = nil }) }
    private func zoomFromControl(by factor: CGFloat) { guard hasViewport else { return }
        // Successive clicks compound against the destination, not an arbitrary
        // intermediate frame of the in-flight animation.
        var target = cameraFlight?.to ?? listener
        target.zoom(by: factor, anchor: CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2), fittedScale: fittedCamera?.scale)
        target.clampTranslation(worldScreenBounds: worldBounds, viewport: viewportSize)
        moveCamera(to: target, animated: !reduceMotion) }
    private func resetFromControl() {
        selectedPlotID = nil
        let target = CitySceneView.fitCamera(to: worldBounds, in: viewportSize)
        fittedCamera = target
        moveCamera(to: target, animated: !reduceMotion) }
    @ViewBuilder
    private func sceneStateChip(refreshState: SnapshotRefreshState, empty: Bool) -> some View {
        let warning = palette.status(.partial)
        switch refreshState {
        case .unavailable where store.lastErrorAt != nil || store.lastSuccessfulAt != nil:
            chip("No data", "Check connection, then retry from the menu bar", "exclamationmark.triangle", warning)
        case .refreshing where empty:
            chip("Surveying", "Loading district data", "antenna.radiowave.left.and.right", palette.accent)
        default:
            // Build the chip with the scene, not on the first stale frame.
            let hidden = refreshState != .stale
            VStack(alignment: .leading, spacing: 2) {
                chip("Last known", "Data may be outdated", "clock.arrow.circlepath", warning)
                if let date = store.lastSuccessfulAt {
                    (Text(AppShellTimestampLabel.successPrefix) + Text(date, style: .relative))
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.sceneForeground.opacity(0.8)).padding(.leading, 2) }
            }.opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden).accessibilityHidden(hidden) } }
    private func chip(_ title: String, _ detail: String, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(palette.text(11, weight: .semibold))
            palette.caption(detail, tint: palette.sceneForeground.opacity(0.72)).lineLimit(1) }
        .foregroundStyle(palette.sceneForeground).padding(.horizontal, 8).padding(.vertical, 5)
        .cityTab(palette, radius: 5).accessibilityElement(children: .combine) }
    private func tabRule(width: CGFloat, height: CGFloat) -> some View {
        Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: width, height: height) }
    private var zoomControls: some View {
        let enabled = store.preferences.citySoundEnabled
        return VStack(spacing: 0) {
            tabButton("plus", help: "Zoom in") { zoomFromControl(by: 1.4) }
            tabRule(width: 14, height: 0.5)
            tabButton("minus", help: "Zoom out") { zoomFromControl(by: 1 / 1.4) }
            tabRule(width: 14, height: 0.5)
            tabButton("viewfinder", help: "Fit city", action: resetFromControl)
            tabRule(width: 14, height: 0.5)
            tabButton("book", help: "Reading the city") { readingGuide.toggle() }
                .popover(isPresented: $readingGuide, arrowEdge: .leading) { CityKey() }
            if isSceneLive {
                tabRule(width: 14, height: 0.5)
                tabButton(enabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                          help: enabled ? "Mute city sound" : "Play city sound", label: "City sound",
                          tint: palette.sceneForeground.opacity(soundHovered ? 1 : enabled ? 0.86 : 0.5)) {
                    store.preferences.citySoundEnabled.toggle()
                }
                .onHover { soundHovered = $0 }
                .accessibilityValue(enabled ? "On" : "Off")
            }
        }
        .cityTab(palette) }
    private func tabButton(_ icon: String, help: String, label: String? = nil,
                           size: CGFloat = 10, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium))
                .foregroundStyle(tint ?? palette.sceneForeground.opacity(0.86))
                .frame(width: 24, height: 24).contentShape(Rectangle()) }
        .buttonStyle(.plain).help(help).accessibilityLabel(label ?? help) }
    private var routeChip: some View {
        let shown = store.preferences.dioramaShowsRoute, ink = palette.sceneForeground
        return HStack(spacing: 0) {
            tabButton("scope", help: shown ? "Hide the Smart Router's route" : "Show the Smart Router's route",
                      label: "Route overlay", size: 11, tint: shown ? CalmCityStyle.marigold.color : ink.opacity(0.6)) {
                store.preferences.dioramaShowsRoute.toggle() }
            .accessibilityValue(shown ? "On" : "Off")
            if shown, let route, let openRouter {
                tabRule(width: 0.5, height: 14)
                Button(action: { openRouter() }) {
                    HStack(spacing: 5) {
                        Text(route.question).foregroundStyle(ink.opacity(0.72))
                        Image(systemName: "arrow.right").font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(ink.opacity(0.5))
                        Text(route.pick).font(palette.text(11, weight: .semibold))
                        Text(route.finish).foregroundStyle(ink.opacity(0.72)) }
                    .font(palette.text(11)).foregroundStyle(ink).lineLimit(1)
                    .padding(.leading, 7).padding(.trailing, 9).frame(height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Open the Router: where this job would finish first")
                .accessibilityLabel("Route \(route.question) to \(route.pick), done in \(route.finish)") } }
        .fixedSize().cityTab(palette) }
    private func rebuildScapeIfNeeded(snapshot: ClusterSnapshot) -> Bool { let content = ContentKey(snapshot)
        guard var retained = layout, retained.content.geometry == content.geometry else {
            pendingWorld = PendingWorld(snapshot: snapshot, content: content, source: source)
            buildNextWorld()
            return false }
        cancelWorldBuild()
        if retained.content != content {
            (retained.scape, retained.content) = (retained.scape.updatingActivity(from: snapshot), content)
            layout = retained }
        return true }
    private func cancelWorldBuild() { guard pendingWorld != nil else { return }
        _ = worldBuildGate.begin()
        pendingWorld = nil }
    private func buildNextWorld() { guard worldBuildTask == nil, let request = pendingWorld else { return }
        let generation = worldBuildGate.begin()
        worldBuildTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                CityWorldBuild.build(snapshot: request.snapshot, generation: generation, geometrySignature: request.content.geometry)
            }.value
            worldBuildTask = nil
            if worldBuildGate.accepts(generation), let pendingWorld, isSceneLive,
               pendingWorld.source == request.source, pendingWorld.content.geometry == request.content.geometry {
                applyWorldBuild(result, request: pendingWorld, original: request.content) }
            if isSceneLive { buildNextWorld() } } }
    private func applyWorldBuild(_ result: CityWorldBuildResult, request: PendingWorld, original: ContentKey) {
        let scape = original == request.content ? result.scape : result.scape.updatingActivity(from: request.snapshot)
        layout = RetainedWorld(scape: scape, paths: result.staticPaths, content: request.content)
        hitSink.beginFrame(camera: camera)
        director.enqueue { $0.installAgentSystem(result.agentSystem, for: result.staticPaths, scape: result.scape) }
        pendingWorld = nil
        if let selectedPlotID, !scape.plots.contains(where: { $0.id == selectedPlotID }) { self.selectedPlotID = nil }
        fitCameraIfNeeded()
        reconcileSimulation(at: .now, snapshot: request.snapshot)
        focusPreview(in: scape)
        consumeFocusCommand() }
    private func focusPreview(in scape: CityScape) {
        guard let frame = publication?.frame, let fit = fittedCamera, !frame.directives.shroud else { return }
        let choice = preview?.choice ?? .live, world = frame.directives.world, fantasy = frame.fantasy
        let point: CGPoint? = switch choice {
        case .carcosa: fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + 6) }
        case .cthulhu: fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 10) }
        case .godzilla: frame.kaiju.target.map { IsoProjection.project(($0.x + frame.kaiju.x) / 2, ($0.y + frame.kaiju.y) / 2 + 2, 5) } ?? frame.kaiju.strikeFocus
        case .live, .demoCycle, .zombies:
            world.field.plotIDs.cityFirst { id -> CGPoint? in
                guard let ord = world.field.ordinal[id], world.motion.alive(ord) > 0, let r = world.field.bounds[id],
                      let stop = world.crews.first(where: { $0.role == .military && $0.plot == id })?.route.last?.end else { return nil }
                return r.cityCenter.cityMid(stop).cityProjection
            } ?? (frame.kaiju.strike == nil ? nil : frame.kaiju.strikeFocus)
        case .golem: fantasy.golem.recoverySite.map { IsoProjection.project($0.x - 8, $0.y, 5) }
        case .meteor: fantasy.meteors.first.map { first in
            let last = fantasy.meteors.last ?? first
            return IsoProjection.project((first.site.x + last.site.x) / 2, (first.site.y + last.site.y) / 2, 4) }
        case .queue: frame.directives.telemetry.links.first.flatMap { link in
            guard let a = scape.plots.first(where: { $0.id == link.sourcePlotID }),
                  let b = scape.plots.first(where: { $0.id == link.destinationPlotID }) else { return nil }
            return IsoProjection.project((a.footprint.midX + b.footprint.midX) / 2, (a.footprint.midY + b.footprint.midY) / 2, 5) }
        default: nil }
        guard let point else { return }
        let action = choice == .zombies || choice == .godzilla || choice == .live || choice == .demoCycle
        let width: CGFloat = choice == .meteor ? 650 : action ? (frame.kaiju.strike == nil ? 175 : 255) : 360
        let zoom = min(viewportSize.width / width, viewportSize.height / (frame.kaiju.strike == nil ? 112 : 211))
        let scale = max(fit.scale, min(action ? 6 : 1.5, action ? zoom : viewportSize.width / width))
        camera = .centered(on: point, scale: scale, in: viewportSize)
        camera.clampTranslation(worldScreenBounds: worldBounds, viewport: viewportSize)
        updateBand() }
    private func pan(by delta: CGSize) {
        editCamera(in: viewportSize) {
            $0.translation.width += delta.width
            $0.translation.height += delta.height } }
    private func zoom(by factor: CGFloat, anchor: CGPoint, viewport: CGSize) {
        editCamera(in: viewport) { $0.zoom(by: factor, anchor: anchor, fittedScale: fittedCamera?.scale) } }
    private func editCamera(in viewport: CGSize, edit: (inout CityCamera) -> Void) {
        var next = cameraFlight?.camera(at: .now) ?? listener
        if cameraFlight != nil { cameraFlight = nil }
        edit(&next)
        next.clampTranslation(worldScreenBounds: worldBounds, viewport: viewport)
        track(next) }
    private func track(_ next: CityCamera) {
        if next.scale != listener.scale {
            navigation.zoomed = true
            if next.scale == CityCamera.scaleRange.upperBound || next.scale == fittedCamera?.scale {
                // Once the camera reaches a hard stop there is no next tier
                // to predict. Give its visible crop priority immediately.
                navigation.preparation?.cancel()
                navigation.preparation = nil
                prepareGround(next)
            }
        }
        let previous = listener
        navigation.target = next
        navigation.show(camera)
        publishSound(cameraOnly: true)
        refineCamera(from: previous)
    }
    private func holdZoom() { navigation.wheelQuiet = 0 }
    private func refineCamera(from previous: CityCamera) {
        guard let target = navigation.target, navigation.preparation == nil else { return }
        var pose = target
        let ratio = target.scale / camera.scale
        let factor = target.scale / previous.scale
        if factor == 1 {
            // Magnify and pan can arrive as separate events for the same
            // display tick. Compare viewports at the *backing* pitch. A
            // translation must not cancel a predicted zoom on every tick.
            let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
            let mapped = camera.apply(target.invert(center))
            let translating = target.scale == camera.scale && navigation.isTranslating
            let dx = target.translation.width - previous.translation.width
            let dy = target.translation.height - previous.translation.height
            if translating {
                let x = abs(dx) / viewportSize.width, y = abs(dy) / viewportSize.height
                navigation.panBias = 0.18 * (x - y) / max(x, y, 0.001)
            }
            func outside(_ offset: CGFloat, _ delta: CGFloat, _ span: CGFloat) -> Bool {
                // A leading crop is expected to be off-centre. Don’t resubmit
                // it until the camera approaches the front, or reverses.
                // Request the next crop at the centre crossing, before
                // the previous detail's leading edge is exhausted.
                let margin: CGFloat = translating ? (offset * delta > 0 ? 0.34 : 0.015) : 0.18
                return abs(offset) > span * (margin + (1 - 1 / ratio) / 2)
            }
            guard outside(mapped.x - center.x, dx, viewportSize.width) ||
                  outside(mapped.y - center.y, dy, viewportSize.height) else { return }
            func lead(_ velocity: CGFloat, _ span: CGFloat) -> CGFloat {
                let cap = (translating ? 0.28 : 0.16) * span
                return (velocity * 8).clamped(to: -cap ... cap)
            }
            pose.translation.width += lead(dx, viewportSize.width)
            pose.translation.height += lead(dy, viewportSize.height)
        } else {
            // Keep hysteresis for a slow trackpad gesture. A fast pinch can
            // request the next pitch before reaching the previous prediction.
            let threshold = max(0.92, 1.06 / pow(factor, 8))
            guard factor > 1 ? ratio >= threshold : ratio <= 0.90 else { return }
            let anchor = CGPoint(x: (factor * previous.translation.width - target.translation.width) / (factor - 1),
                                 y: (factor * previous.translation.height - target.translation.height) / (factor - 1))
            // Reserve pan slack when both recognizers are active. Otherwise
            // a predicted pitch can exhaust the crop before the next drag
            // event, alternating coarse and fine requests every display tick.
            let eccentricity = max(abs(anchor.x / viewportSize.width - 0.5), abs(anchor.y / viewportSize.height - 0.5))
            let reserve: CGFloat = navigation.drag == nil ? 0.19 : 0.10
            let limit = 1 + reserve / (0.5 + eccentricity)
            pose.zoom(by: pow(factor, 15).clamped(to: 0.85...limit), anchor: anchor, fittedScale: fittedCamera?.scale)
        }
        pose.clampTranslation(worldScreenBounds: worldBounds, viewport: viewportSize)
        // Input only commits the camera transform. Publish a single new
        // backing window outside AppKit's event and layout transaction.
        navigation.preparation = Task { @MainActor [pose] in
            guard !Task.isCancelled else { return }
            navigation.preparation = nil
            prepareGround(pose)
            camera = pose
            updateBand()
        }
    }
    private func prepareGround(_ target: CityCamera) {
        if let layout, let world = publication {
            let next = ZoomBand.next(from: band, scale: target.scale)
            let (key, visible, wanted) = groundWindow(target, viewport: viewportSize, band: next, world: world, layout: layout)
            if let request = CityBaseDemand(desired: key, visible: wanted, scale: target.scale,
                displayed: baseCoordinator.displayFrame(for: key, visible: visible), interacting: false, fit: fittedCamera?.scale),
               request != navigation.prefetched {
                navigation.prefetched = request
                requestBase(request, layout: layout, frame: world.frame)
            }
        }
    }
    private func settleCamera() {
        guard navigation.drag == nil, navigation.magnification == nil, navigation.wheelQuiet == nil,
              cameraFlight == nil, let target = navigation.target else { return }
        navigation.preparation?.cancel()
        navigation.preparation = Task {
            guard !Task.isCancelled else { return }
            // Do not serialize gesture release behind a pavilion bake. New
            // voxel rasters already publish asynchronously into the live view.
            navigation.preparation = nil
            guard navigation.target == target, navigation.drag == nil, navigation.magnification == nil,
                  navigation.wheelQuiet == nil, cameraFlight == nil else { return }
            navigation.target = nil
            prepareGround(target)
            camera = target
            updateBand()
            if navigation.zoomed {
                // A retained zoom is not a one-tick sprint. Start the next
                // simulation sample in the same tier as its prepared surface.
                navigation.crowdLOD = CrowdLOD()
                navigation.zoomed = false
            }
            navigation.show(target)
            if navigation.deferredIngress { navigation.deferredIngress = false; ingestCurrentSnapshot(at: .now) }
            else if reduceMotion { publishSimulation(at: .now) }
        }
    }
    private func select(_ id: String, in scape: CityScape) {
        guard let plot = scape.plots.first(where: { $0.id == id }) else { return }
        selectedPlotID = id
        let viewport = viewportSize
        let targetScale = plot.isCivic ? CGFloat(1.8) : max(3.5, listener.scale).clamped(to: CityCamera.scaleRange)
        let clearWidth = max(viewport.width - CityHUDView.cardWidth - 12, viewport.width * 0.35)
        let deck = publication?.frame.sitePoses[plot.id]?.deckZ ?? 0
        let projectedCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, deck)
        var target = CityCamera.centered(on: projectedCenter, scale: targetScale, in: CGSize(width: clearWidth, height: viewport.height))
        target.clampTranslation(worldScreenBounds: worldBounds, viewport: viewport)
        moveCamera(to: target, animated: !reduceMotion) }
    private func handleTap(at point: CGPoint, date: Date) { guard let layout else { return }
        guard let entity = hitSink.entity(at: point), let target = entity.hitTarget else {
            bubble = nil
            selectedPlotID = nil
            return }
        switch target {
        case .plot, .civicIsland, .tree:
            bubble = nil
        default:
            bubble = CityWhyBubble(target: target, entityID: entity.id, shownAt: date) }
        switch target {
        case let .agent(id):
            director.enqueue { [scape = layout.scape, paths = layout.paths] world in
                let agents = world.agentSystem(scape: scape, staticPaths: paths)
                guard let agent = agents.frames.first(where: { $0.id == id }) else { return }
                agents.react(near: CGPoint(x: agent.x, y: agent.y), radius: 0.3, kind: agent.archetype == .corgi ? .corgiLeap : .cheer, at: date)
            }
        case .kaiju: director.enqueue { $0.triggerKaijuRoar(at: date) }; case .titan: director.enqueue { $0.triggerTitanWink(at: date) }
        case .ufo: director.enqueue { $0.triggerUFOInvestigate(at: date) }
        case .balloon: director.enqueue { $0.triggerBalloonBurner(at: date) }
        case .ferry: director.enqueue { $0.triggerFerryHorn(at: date) }
        case let .campground(index): if let frame = publication?.frame, frame.campground.count(index) > 0 { director.enqueue { $0.triggerCampfireStoke(index: index, at: date) } }
        case let .picnic(id): director.enqueue { $0.triggerCorgiJoy(plotID: id, at: date) }
        case let .plot(id), let .civicIsland(id): selectedPlotID = id
        case .commuteCar, .queuedCar, .tree, .duck, .worksGate, .activity, .fantasy, .meteor, .telemetryProp, .telemetryLink,
             .ferryPier, .ferryTicketBooth, .abyssMonolith:
            break // Their click bubbles follow the painted entity.
        } }
    private func moveCamera(to target: CityCamera, animated: Bool) {
        let date = Date.now, current = cameraFlight?.camera(at: date) ?? listener
        cameraFlight = animated && target != current ? CityCameraFlight(from: current, to: target, start: date) : nil
        track(cameraFlight == nil ? target : current)
        if cameraFlight == nil { settleCamera() } } }
struct CitySceneScrollOccluder: NSViewRepresentable {
    func makeNSView(context: Context) -> CitySceneScrollOccluderView { CitySceneScrollOccluderView() }
    func updateNSView(_ nsView: CitySceneScrollOccluderView, context: Context) {} }
final class CitySceneScrollOccluderView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil } }
@MainActor
enum CitySceneScrollZoom {
    static func occluderContains(_ locationInWindow: NSPoint, in root: NSView) -> Bool {
        if let occluder = root as? CitySceneScrollOccluderView {
            let local = occluder.convert(locationInWindow, from: nil)
            if !occluder.isHiddenOrHasHiddenAncestor, occluder.bounds.contains(local) { return true } }
        return root.subviews.contains { occluderContains(locationInWindow, in: $0) } }
    static func shouldZoom(eventWindow: NSWindow?, sceneWindow: NSWindow?, locationInScene: CGPoint, sceneBounds: CGRect,
        locationInWindow: NSPoint, contentView: NSView?
    ) -> Bool {
        eventWindow === sceneWindow && sceneWindow != nil && sceneBounds.contains(locationInScene)
            && !(contentView.map { occluderContains(locationInWindow, in: $0) } ?? false) } }
private struct ScrollWheelZoomCapture: NSViewRepresentable { let onScroll: (CGPoint, CGFloat) -> Bool
    func makeNSView(context: Context) -> ScrollView { let view = ScrollView()
        view.onScroll = onScroll
        return view }
    func updateNSView(_ nsView: ScrollView, context: Context) {
        nsView.onScroll = onScroll }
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
                return self.handleScroll(event) ? nil : event } }
        deinit {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) } }
        override func scrollWheel(with event: NSEvent) {
            if scrollMonitor != nil || !handleScroll(event) { super.scrollWheel(with: event) } }
        private func handleScroll(_ event: NSEvent) -> Bool {
            let location = convert(event.locationInWindow, from: nil)
            guard CitySceneScrollZoom.shouldZoom(
                eventWindow: event.window, sceneWindow: window,
                locationInScene: location, sceneBounds: bounds,
                locationInWindow: event.locationInWindow,
                contentView: window?.contentView
            ) else { return false }
            return onScroll?(location, event.scrollingDeltaY) ?? false }
        private func removeScrollMonitor() {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
            monitoredWindow = nil } } }
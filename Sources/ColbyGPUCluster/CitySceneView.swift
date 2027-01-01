import AppKit
import GodPanel
import GodWorld
import Metal
import os
import QuartzCore
import simd
import SwiftUI
import VoxelEngine
import WorldSim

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
            let width = min(300, region.width), size = measurements[width] ?? measure(width)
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
    func cityTab(_ palette: AppPalette) -> some View {
        background(palette.surface).overlay(Rectangle().strokeBorder(palette.divider)) } }
enum CityDensity {
    static let stageCount = 10
    static func stage(progress: Double?) -> Int { guard let progress, progress.isFinite, progress > 0 else { return 0 }
        return Int(min(1, progress) * Double(stageCount)) }
    static func stage(for node: ClusterNode) -> Int {
        let progressStage = stage(progress: node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.progress).max())
        return progressStage.clamped(to: SiteState.Era(node: node).stages) }
    static func isRevealed(_ revealStage: Int, at stage: Int) -> Bool { revealStage <= stage }
    static func revealStage(index: Int, baseline: Int, total: Int) -> Int { guard index >= baseline, total > baseline else { return 0 }
        let extras = total - baseline
        return 1 + ((index - baseline) * stageCount) / extras } }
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
         date: Date, band: ZoomBand, reduceMotion: Bool, preview: CitySceneChoice?, hour: Double? = nil, wind: SIMD2<Float> = .zero, lightning: [LightningStrike]? = nil) {
        if preview == .godBox { director.decree?.wind = wind }
        self.date = date
        let day = hour.map { $0 / 24 } ?? preview?.dayFraction, showcase = preview?.showcase, demo = preview == .demoCycle
        palette = CityPalette.frame(date: date, demo: demo, beat: director.beat(at: date), dayFraction: day)
        skySample = day == nil ? CityPalette.skySample(date: date, demo: demo, beat: director.beat(at: date)) : palette.sample
        densityStages = director.stages
        frame = director.frame(scape: scape, staticPaths: paths, date: date, band: band,
                               reduceMotion: reduceMotion, gameFlash: lightning, sample: palette.sample, fantasyShowcase: showcase, demo: demo || preview?.dayFraction != nil || preview == .godBox)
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
    case live = "Live", godBox = "God Box", demoCycle = "Demo Cycle", carcosa = "Carcosa & Yellow King", cthulhu = "Cthulhu Abyss"
    case zombies = "Zombies / Outbreak", godzilla = "Godzilla Thermal", golem = "Moss Golem Rebirth", meteor = "Meteor Handoff & Outbreak"
    case decay = "Vacant Decay", shroud = "Disconnected Shroud", queue = "Targeted 4g Queue & Skybridge"

    var showcase: CityFantasyShowcase? { switch self {
        case .carcosa: .yellowKing; case .cthulhu: .cthulhu
        case .godzilla: .kaijuBeam; case .zombies: .zombies
        default: nil } }
    var dayFraction: Double? { switch self {
        case .live, .godBox, .demoCycle: nil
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

// MARK: - The God Box
/// One world and its ground, desk and people. It belongs to no window, so it can go from the popover into one of its own and come back as it was.
@MainActor @Observable final class GodBox {
    let plan: WorldPlan, kept: UUID?
    /// The city it stands in, copied once. Nil: a land without one.
    @ObservationIgnored fileprivate(set) var city: ClusterSnapshot?
    let isWild: Bool
    private let firstVillage: Bool, opened: Desk?
    private var sourceWorld: KeptWorld?
    private var openFailure: String?
    /// Asked for in the maker, so worth keeping before anything happens in it.
    private let isMade: Bool
    @ObservationIgnored private(set) lazy var feeder = EngineFeeder(figures: true)
    /// Give the box a manual driver before settling, so no wall-clock beats slip between views.
    func prepareCapture(on paths: CitySceneStaticPaths, clock: @escaping @Sendable () -> Double,
                        events: @escaping @Sendable ([SimEvent]) -> Void) {
        feeder = EngineFeeder(clock: clock, figures: true, capture: events)
        settle(on: groundwork(paths), shelf: Shelf(folder: URL.temporaryDirectory.appending(path: UUID().uuidString)), store: nil)
    }
    @ObservationIgnored fileprivate var layout: RetainedCity?
    /// Where the camera was when it was last on screen.
    @ObservationIgnored fileprivate var place: (middle: CGPoint, scale: CGFloat)?
    private(set) var ground: GodGround?
    private(set) var session: GodSession?
    @ObservationIgnored private var date = Date.now
    @ObservationIgnored private var seen = CACurrentMediaTime()
    @ObservationIgnored private var age: Age?
    init(greets: Bool = true) {
        var p = Desk.firstValley
        if !greets { p = WorldPlan(); (p.name, p.shape) = ("My city", .city) }
        (plan, kept, isWild, firstVillage, opened, isMade) = (p, nil, greets, greets, nil, greets)
    }
    static func resume(from shelf: Shelf = .usual) -> GodBox {
        do { if let last = try shelf.lastWorld() { return try GodBox(last) } }
        catch {
            let box = GodBox()
            box.sourceWorld = shelf.lastPlayed
            box.openFailure = error.localizedDescription
            return box
        }
        return GodBox()
    }
    init(_ start: GodStart) throws { firstVillage = false; isMade = true
        switch start {
        case let .city(p): (plan, kept, isWild, opened) = (p, nil, false, nil)
        case let .world(p): (plan, kept, isWild, opened) = (p, nil, true, nil)
        case let .kept(w, data, world):
            sourceWorld = w
            let desk = try Desk(opening: world, named: w.name)
            opened = desk; city = try data.map { try JSONDecoder().decode(ClusterSnapshot.self, from: $0) }
            (plan, kept, isWild) = (desk.initialPlan, w.autosaveOf ?? w.id, data == nil)
            if let camera = w.camera { place = (camera.middle, camera.scale) }
        }
    }
    static func report(_ error: Error, opening start: GodStart, to session: GodSession?) {
        if case let .kept(w, _, _) = start { session?.couldNotOpen(w, reason: error.localizedDescription) }
        else { session?.say("Could not create a world: \(error.localizedDescription)") }
    }
    /// Made away from the main thread, as the city itself is.
    fileprivate var groundwork: @Sendable (CitySceneStaticPaths) -> GodGround { let land = opened?.land, side = isWild ? plan.side : nil
        return { paths in if let side { return land.map(GodGround.init(under:)) ?? GodGround(side: side) }
            let g = GodGround(around: paths)
            // A later version of the app may lay the same city out differently. Then its land stands alone.
            if let land, !g.fits(land) { return GodGround(under: land) }; return g } }
    fileprivate func settle(on g: GodGround, shelf: Shelf = .usual, store: UserDefaults? = .standard) { guard session == nil else { return }
        lendFigures(CityWardrobe.realm.models, CityWardrobe.realm.costumes)
        lendPowerModels(CityWardrobe.powerModel)
        lendPowerPlaces(CityPlaceArt())
        var host = GodHost(); if !g.isWild { host.cityPowers = CityPower.kind.map { $0.power("Kindness to the city") } + CityPower.cruel.map { $0.power("Trouble for the city") } }
        let s = GodSession(desk: opened ?? Desk(map: g.land, plan: plan, firstVillage: firstVillage), host: host, shelf: shelf, store: store, kept: kept)
        s.opening(sourceWorld)
        if firstVillage {
            let middle = g.land.origin + SIMD2(Float(g.land.width), Float(g.land.depth)) * 0.5
            place = (IsoProjection.project(CGFloat(middle.x), CGFloat(middle.y)), 2.8)
        }
        s.desk.placeArt = CityPlaceArt()
        if opened != nil, !isWild, g.isWild { s.say("This version of the app lays your city out differently, so the land stands without it.") }
        (ground, session) = (g, s); feeder.join(s.desk); feeder.life.join(s.usher)
        if let openFailure { s.couldNotOpen(sourceWorld, reason: openFailure, atStartup: true) }
        else if opened == nil, isMade { s.createdWorld() }
    }
    /// The city's own time. It stops with the world and never runs faster than the clock on the wall.
    var now: Date { let t = CACurrentMediaTime(); date += min(t - seen, 1.5) * min(1, session?.desk.haste ?? 1); seen = t; return date }
    /// What the sky shows, 0..<24.
    var hour: Double? { session?.desk.view.skyHour }
    /// The ages of the god's world that are weather too.
    func updateWeather(_ apply: (CityDecree.Weather?) -> Void) {
        guard let now = session?.desk.view.age, now != age else { return }
        let isFirst = age == nil; age = now
        let w: CityDecree.Weather? = switch now { case .greatRain: .rain; case .deepFreeze: .snow; case .longNoon: .sun; default: nil }
        if w != nil || !isFirst { apply(w) }
    }
}
/// What a God Box can ask of whichever window shows it.
struct GodDoor {
    enum Place: String, CaseIterable { case small = "In the menu bar", window = "In a window", full = "Full screen" }
    var start: @MainActor (GodStart) -> Void, leave: @MainActor () -> Void, enlarge: (@MainActor (Place) -> Void)?
    static let sizes = [CGSize(width: 760, height: 560), CGSize(width: 960, height: 640), CGSize(width: 1200, height: 800),
                        CGSize(width: 1600, height: 900), CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440)]
    /// AppKit's visible frame excludes the Dock and menu bar. The proposed frame includes the title bar.
    static func fit(_ frame: CGRect, in screen: CGRect) -> CGRect {
        let w = min(frame.width, screen.width), h = min(frame.height, screen.height)
        return CGRect(x: max(screen.minX, min(frame.minX, screen.maxX - w)), y: max(screen.minY, min(frame.minY, screen.maxY - h)), width: w, height: h)
    }
}
extension CityPower {
    func power(_ group: String) -> Power { Power("city.\(self)", .world, group, rawValue, hint.isEmpty ? godHint : hint, isAimed ? .click : .instant, icon: icon) }
    static func named(_ id: String) -> CityPower? { allCases.first { id == "city.\($0)" } }
    private var godHint: String { switch self {
        case .dragon: "It circles the city and looks for the fires."
        case .rain: "It rains until you want something else."
        case .snow: "It snows until you want something else."
        case .sun: "The clouds go home."
        case .storm: "Thunder, lightning and wet socks."
        case .peace: "Everything you started comes to an end."
        case .cthulhu: "He gets up from the deep. He was having such a nice nap."
        default: "It happens to the whole city." } }
    private var icon: [String] { switch self {
        case .hand: []
        case .heal: ["...rr...", "...rr...", "...rr...", "rrrrrrrr", "rrrrrrrr", "...rr...", "...rr...", "...rr..."]
        case .soldiers: ["..EEEE..", ".EeeeeE.", "EEEEEEEE", "..ssss..", "..sksk..", "..ssss..", ".EeeeeE.", ".EeEEeE."]
        case .rebuild: ["......yy", ".....yy.", "gggg.n..", "gGGgn...", "gGGn....", "ggngg...", ".n.gGg..", "n..ggg.."]
        case .golem: ["..eele..", ".eggggE.", ".gygyge.", ".gggggg.", "egGGGGge", "gg.gg.gg", "...gg...", "..gg.gg."]
        case .dragon: ["r......r", "rr.rr.rr", "rrrrrrrr", ".rRrrRr.", "..rrrr..", "...rr...", "...ooo..", "....yy.."]
        case .rain: ["..gggg..", ".gggggg.", "gggggggg", "GGGGGGGG", ".b..b..b", "b..b..b.", "..b..b..", ".b..b..."]
        case .snow: ["...cc...", ".c.cc.c.", "..cwwc..", "ccwwwwcc", "ccwwwwcc", "..cwwc..", ".c.cc.c.", "...cc..."]
        case .sun: ["y..yy..y", ".y....y.", "..oyyo..", "y.yyyy.y", "y.yyyy.y", "..oyyo..", ".y....y.", "y..yy..y"]
        case .peace: ["......ww", "..w..www", ".wwwwww.", "owwwwww.", "..wwwww.", "...www..", "e.eww...", ".ee....."]
        case .zombies: ["..eeee..", ".elllle.", ".lrllkl.", ".llllll.", "..lkkl..", "ee.ll.ee", "nnnNNnnn", "NNNNNNNN"]
        case .godzilla: ["...EEE..", "..EeyEE.", "..EEEEEE", "E..EEww.", "EE.EEE..", ".EEEEEE.", "..EEEEE.", "..EE.EE."]
        case .meteor: ["......yo", "....yoo.", "...yoor.", "..oorr..", ".gGoo...", "gGGGo...", "gGgG....", ".gg....."]
        case .fire: ["...r....", "..rr..r.", "..ror.r.", ".rrorrr.", ".rooorr.", "rooyyoor", "royywyor", ".ryywyr."]
        case .crash: ["........", ".y..rrr.", "..yrccrr", "y.orrrrr", "..yrrrrr", ".y.kr.rk", "...kk.kk", "GGGGGGGG"]
        case .saucer: ["........", "...cc...", "..cwwc..", "gggggggg", "GyGyGyGG", "...ll...", "..llll..", ".llllll."]
        case .cthulhu: ["..eeee..", ".eeeeee.", ".eykkye.", ".eeeeee.", "..EeEe..", ".E.eE.e.", "E.e..E.e", "bbBbbBbb"]
        case .king: ["y.y.y.y.", "yyyyyyy.", "yoyoyoy.", ".wwwww..", ".wkwkw..", ".wwwww..", "yyyyyyy.", "yyyyyyy."]
        case .storm: [".GGGGG..", "GGGGGGG.", "GGGGGGGG", "...yy...", "..yy....", ".yyyyy..", "...yy...", "..y....."] } }
}
/// The window of its own. A world is on screen once at a time: while this is open the popover shows the live city.
@MainActor final class GodBoxHome: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = GodBoxHome()
    private let defaults: UserDefaults
    @Published var place: GodDoor.Place { didSet { defaults.set(place.rawValue, forKey: "godBox.place") } }
    @Published private(set) var preview: CityScenePreview?
    func keep(_ world: CityScenePreview) { preview = world }
    @Published var onTop: Bool { didSet { defaults.set(onTop, forKey: "godBox.onTop"); updateLevel() } }
    @Published var pauseHidden: Bool { didSet { defaults.set(pauseHidden, forKey: "godBox.pauseHidden") } }
    @Published var pixels: Int { didSet { defaults.set(pixels, forKey: "godBox.pixels") } }
    @Published var text: Int { didSet { defaults.set(text, forKey: "godBox.text") } }
    private(set) var window: NSWindow?
    private var transitioning = false
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        place = defaults.string(forKey: "godBox.place").flatMap(GodDoor.Place.init(rawValue:)) ?? .window
        onTop = defaults.bool(forKey: "godBox.onTop")
        pauseHidden = defaults.object(forKey: "godBox.pauseHidden") as? Bool ?? true
        pixels = defaults.object(forKey: "godBox.pixels") as? Int ?? 100
        text = defaults.object(forKey: "godBox.text") as? Int ?? 100
        super.init()
    }
    private static func number(_ screen: NSScreen) -> Int? { (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue }
    private func saveFrame() {
        guard let w = window, !transitioning, !w.styleMask.contains(.fullScreen), !w.isMiniaturized, let s = w.screen else { return }
        defaults.set(Self.number(s), forKey: "godBox.display")
        defaults.set(NSStringFromRect(w.frame.offsetBy(dx: -s.frame.minX, dy: -s.frame.minY)), forKey: "godBox.frame")
    }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    private func updateLevel() { window?.level = onTop && place != .full && !transitioning ? .floating : .normal }
    func windowWillEnterFullScreen(_ notification: Notification) { transitioning = true; updateLevel() }
    func windowDidEnterFullScreen(_ notification: Notification) { transitioning = false; place = .full }
    func windowWillExitFullScreen(_ notification: Notification) { transitioning = true }
    func windowDidExitFullScreen(_ notification: Notification) { transitioning = false; place = .window; updateLevel() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitioning = false; place = .window; updateLevel() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { transitioning = false; place = .full }
    func size(_ content: CGSize) {
        guard let w = window, let screen = w.screen, !transitioning, !w.styleMask.contains(.fullScreen) else { return }
        var frame = w.frameRect(forContentRect: CGRect(origin: .zero, size: content))
        frame.origin = CGPoint(x: w.frame.minX, y: w.frame.maxY - frame.height)
        w.setFrame(GodDoor.fit(frame, in: screen.visibleFrame), display: true); saveFrame()
    }
    func open(_ p: CityScenePreview, store: ClusterStore) {
        keep(p)
        let w = GameWindow(contentViewController: NSHostingController(rootView: GodBoxWindow(home: self, store: store)))
        w.home = self; w.title = "God Box"; w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.isReleasedWhenClosed = false; w.isRestorable = false; w.collectionBehavior.insert(.fullScreenPrimary)
        let display = defaults.integer(forKey: "godBox.display")
        if let s = NSScreen.screens.first(where: { Self.number($0) == display }) ?? NSScreen.main {
            let bounds = s.visibleFrame
            w.contentMinSize = GodDoor.fit(CGRect(origin: .zero, size: GodDoor.sizes[0]), in: w.contentRect(forFrameRect: bounds)).size
            var frame = w.frameRect(forContentRect: CGRect(origin: .zero, size: GodDoor.sizes[2]))
            frame.origin = CGPoint(x: floor(bounds.midX - frame.width / 2), y: floor(bounds.midY - frame.height / 2))
            if let saved = defaults.string(forKey: "godBox.frame") { frame = NSRectFromString(saved).offsetBy(dx: s.frame.minX, dy: s.frame.minY) }
            w.setFrame(GodDoor.fit(frame, in: bounds), display: false)
        }
        window = w; w.delegate = self; updateLevel(); front(place)
    }
    func front(_ choice: GodDoor.Place) {
        guard let w = window else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        if !transitioning, w.styleMask.contains(.fullScreen) != (choice == .full) { saveFrame(); w.toggleFullScreen(nil) }
    }
    /// A handoff is not a departure: the same world goes on in the other view.
    func take() -> CityScenePreview? {
        guard let p = preview else { return nil }
        window?.close(); preview = nil; return p
    }
    fileprivate func start(_ s: GodStart, copying: ClusterSnapshot) { do { preview = CityScenePreview(.godBox, copying: copying, box: try GodBox(s)) } catch { GodBox.report(error, opening: s, to: preview?.box?.session) } }
    fileprivate func leave() { preview = nil; window?.close() }
    /// The world is kept before it goes out of sight.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let s = preview?.box?.session else { return true }
        if s.isStuck { s.isHidden = false; s.visit(.shelf); return false }
        s.depart { [weak sender] in sender?.close() }
        return false
    }
    func windowWillClose(_ n: Notification) {
        saveFrame(); window?.delegate = nil; window?.contentViewController = nil; window = nil; transitioning = false
    }
    func escape() -> Bool {
        if let s = preview?.box?.session {
            if s.isHidden { return s.back() }
            if s.key(Key(.escape)) { return true }
        }
        guard place == .full else { return false }
        if !transitioning { window?.toggleFullScreen(nil) }; return true
    }
    private final class GameWindow: NSWindow {
        weak var home: GodBoxHome?
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
            switch (mods, event.charactersIgnoringModifiers) {
            case (.command, "w"): if !event.isARepeat { performClose(nil) }
            case (.command, "m"): if !event.isARepeat { performMiniaturize(nil) }
            case ([.control, .command], "f"): if !event.isARepeat { toggleFullScreen(nil) }
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, event.keyCode == 53, !(firstResponder is NSTextView), attachedSheet == nil {
                if !event.isARepeat { _ = home?.escape() }; return
            }
            super.sendEvent(event)
        }
    }
}
private struct GodBoxWindow: View { @ObservedObject var home: GodBoxHome; let store: ClusterStore
    @State private var visible = false
    @State private var plot: String?
    var body: some View { let p = store.preferences.appTheme.palette
        ZStack { if let preview = home.preview {
            CitySceneWorld(store: store, palette: p, isObscured: false, director: preview.director, selectedPlotID: $plot, focusPlotID: .constant(nil), identity: .pretend, preview: preview,
                           door: GodDoor(start: { home.start($0, copying: store.snapshot) }, leave: { home.leave() }, enlarge: nil))
                .modifier(GodDisplay()).id(ObjectIdentifier(preview)) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(p.background).foregroundStyle(p.primary)
            .environment(\.cityWindowVisible, visible).background(WindowVisibilityReader(isVisible: $visible)) } }
private extension EnvironmentValues {
    @Entry var godRunsHidden = false
}
private struct GodDisplay: ViewModifier {
    @ObservedObject private var home = GodBoxHome.shared
    @Environment(\.displayScale) private var scale
    func body(content: Content) -> some View {
        content.environment(\.displayScale, scale * CGFloat(home.pixels) / 100).environment(\.godRunsHidden, !home.pauseHidden)
    }
}
struct GameDesk: View {
    let session: GodSession, theme: GodTheme
    var enlarge: (@MainActor (GodDoor.Place) -> Void)?
    init(session: GodSession, theme: GodTheme, enlarge: (@MainActor (GodDoor.Place) -> Void)? = nil) {
        self.session = session; self.theme = theme; self.enlarge = enlarge
    }
    @ObservedObject private var home = GodBoxHome.shared
    var body: some View {
        GeometryReader { g in
            let scale = min(CGFloat(home.text) / 100, max(1, min(g.size.width / 520, g.size.height / 460)))
            GodPanel(session, theme: theme)
                .environment(\.godViewMenu, AnyView(GameMenu(session: session, enlarge: enlarge)))
                .frame(width: g.size.width / scale, height: g.size.height / scale)
                .scaleEffect(scale, anchor: .topLeading)
        }
    }
}
private struct GameMenu: View {
    @Bindable var session: GodSession
    let enlarge: (@MainActor (GodDoor.Place) -> Void)?
    init(session: GodSession, enlarge: (@MainActor (GodDoor.Place) -> Void)?) {
        self.session = session; self.enlarge = enlarge
    }
    @ObservedObject private var home = GodBoxHome.shared
    @AppStorage("godBox.muted") private var muted = false
    var body: some View {
        Menu {
            if let enlarge {
                Button("Open in a window") { enlarge(.window) }
                Button("Full screen") { enlarge(.full) }
            } else {
                Button(home.place == .full ? "Exit full screen" : "Full screen") { home.window?.toggleFullScreen(nil) }
                    .keyboardShortcut("f", modifiers: [.control, .command])
                Menu("Window size") {
                    ForEach(GodDoor.sizes.indices, id: \.self) { i in
                        let size = GodDoor.sizes[i]
                        Button("\(Int(size.width)) × \(Int(size.height))") { home.size(size) }
                    }
                    Button("Fit screen") { if let s = home.window?.screen { home.size(s.visibleFrame.size) } }
                }.disabled(home.place == .full)
                Toggle("Keep on top", isOn: $home.onTop).disabled(home.place == .full)
            }
            Divider()
            Button("Hide panel (H)") { session.isHidden = true }
            Menu("Picture and text") {
                Picker("Picture resolution", selection: $home.pixels) {
                    ForEach([50, 75, 100], id: \.self) { Text("\($0)%").tag($0) }
                }.pickerStyle(.menu)
                Divider()
                Picker("Panel text", selection: $home.text) {
                    ForEach([90, 100, 110, 120], id: \.self) { Text("\($0)%").tag($0) }
                }.pickerStyle(.menu)
            }
            Menu("Game settings") {
                Toggle("Mute game sounds", isOn: $muted)
                Toggle("Pause when hidden or minimized", isOn: $home.pauseHidden)
                Picker("Speed", selection: Binding(get: { session.speed }, set: { session.setSpeed($0) })) {
                    Text("Paused").tag(0.0)
                    ForEach(GodSession.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
                }.pickerStyle(.menu)
                Picker("Autosave", selection: $session.autosaveMinutes) {
                    Text("On close only").tag(0)
                    ForEach([1, 5, 10, 15], id: \.self) { Text("Every \($0) min").tag($0) }
                }.pickerStyle(.menu)
            }
        } label: { Text("View").font(.system(size: 12, weight: .medium)).padding(.horizontal, 6).frame(height: 28) }
        .menuStyle(.button).buttonStyle(.plain).fixedSize().help("Window, picture, panel, sound and time")
    }
}
extension ClusterIdentity { fileprivate static var pretend: Self { .init(clusterUsername: "qzhou29", localUsername: "") } }
extension AppPalette { var god: GodTheme { adapts ? GodTheme { dark, light in .adaptive(light: light, dark: dark) } : .walnut } }
/// A city as it was built, with what is in it now.
private struct RetainedCity { var scape: CityScape
    let paths: CitySceneStaticPaths
    var content: ContentKey
    struct ContentKey: Equatable { let geometry: String, nodes, cpuNodes: [ClusterNode]
        init(_ snapshot: ClusterSnapshot) { (geometry, nodes, cpuNodes) = (CityScape.geometrySignature(of: snapshot), snapshot.nodes, snapshot.cpuNodes) } } }

@MainActor final class CityScenePreview {
    let choice: CitySceneChoice, box: GodBox?
    let director: CitySceneDriver
    private var startedAt: Date?
    private let prior: ClusterSnapshot?
    private var snapshot: ClusterSnapshot, timeline: Timeline?
    private(set) var latest: WorldObservation?
    private var promoted = false
    var pollingInterval: TimeInterval { timeline?.pollingInterval ?? (choice == .meteor && !promoted ? 1 : 15) }
    /// `copying`: the city a God Box starts from. It is copied once and never looked at again.
    init(_ choice: CitySceneChoice, date: Date = .now, copying: ClusterSnapshot? = nil, box given: GodBox? = nil) {
        self.choice = choice
        let box = choice == .godBox ? given ?? GodBox(greets: false) : nil; self.box = box
        let world = CityWorldSimulation()
        var prior: ClusterSnapshot?
        switch choice {
        case .live: preconditionFailure("Live is not a preview")
        case .godBox: world.decree = CityDecree()
            if let own = box?.city ?? copying, box?.isWild != true, !own.nodes.isEmpty { snapshot = own } else { snapshot = CityScenario.healthySnapshot(CityScenario.fixture(.colby, date: date)) }
            // A land without a city still runs on one, as small as they come and never shown.
            if box?.isWild == true { snapshot.nodes = Array(snapshot.nodes.prefix(1)); (snapshot.cpuNodes, snapshot.pending, snapshot.cpuPending) = ([], [], []) } else { box?.city = snapshot }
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
    /// Choosing the God Box again starts it over.
    func select(_ choice: CitySceneChoice, copying snapshot: ClusterSnapshot? = nil) {
        if self.choice != choice || choice == .godBox { preview = choice == .live ? nil : CityScenePreview(choice, copying: snapshot) } }
    /// Straight into a copy of the city, past the first page.
    func play(copying snapshot: ClusterSnapshot) { preview = CityScenePreview(.godBox, copying: snapshot, box: GodBox(greets: false)) }
    func show(_ p: CityScenePreview?) { preview = p } }

struct CitySceneView: View {
    @StateObject private var selection: CitySceneSelection
    @State private var previewPlotID: String?
    @State private var movingOut = false
    @State private var tooltipHUD: [CGRect] = []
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
        let obscured = live.isObscured, previewing = selection.preview != nil
        live.isObscured = obscured || previewing
        live.tooltipHUD = tooltipHUD
        live.scene = Binding(get: { selection.choice }, set: { [store = live.store] in selectScene($0, store: store) })
        live.play = { [store = live.store] in play(store, place: $0, greets: $1) }
        let door = GodDoor(start: { [store = live.store] in start($0, copying: store.snapshot) }, leave: { selection.show(nil) }, enlarge: { place in
            GodBoxHome.shared.place = place; movingOut = true; selection.show(nil)
        })
        return ZStack(alignment: .bottomTrailing) {
            live.opacity(selection.preview == nil ? 1 : 0)
                .allowsHitTesting(selection.preview == nil).accessibilityHidden(selection.preview != nil)
                .transformPreference(TooltipObstacles.self) { if previewing { $0.removeAll() } }
            if let preview = selection.preview {
                let world = CitySceneWorld(store: live.store, palette: live.palette, isObscured: obscured, director: selection.director,
                                           selectedPlotID: $previewPlotID, focusPlotID: .constant(nil),
                                           identity: .pretend, preview: preview, tooltipHUD: tooltipHUD, scene: live.scene, door: door)
                    .background(live.palette.background).id(ObjectIdentifier(preview))
                if preview.box != nil {
                    world.modifier(GodDisplay()).onDisappear { [store = live.store] in
                        guard movingOut else { return }; movingOut = false
                        Task { @MainActor in GodBoxHome.shared.open(preview, store: store) }
                    }
                } else { world } }
            }
        .coordinateSpace(.named(TooltipObstacles.space))
        .preference(key: PlayingGod.self, value: selection.choice == .godBox)
        .onPreferenceChange(TooltipObstacles.self) { [hud = $tooltipHUD] in hud.wrappedValue = $0 } }
    private func selectScene(_ choice: CitySceneChoice, store: ClusterStore) {
        guard choice != selection.choice || choice == .godBox else { return }
        previewPlotID = nil
        if choice == .godBox { play(store, place: nil, greets: true) }
        else { selection.select(choice, copying: store.snapshot) }
    }
    private func play(_ store: ClusterStore, place: GodDoor.Place?, greets: Bool) {
        let home = GodBoxHome.shared
        if let place { home.place = place }
        previewPlotID = nil
        if home.place != .small, home.window != nil { home.front(home.place); return }
        let p = home.take() ?? CityScenePreview(.godBox, copying: store.snapshot, box: greets ? GodBox.resume() : GodBox(greets: false))
        if home.place == .small { selection.show(p) }
        else { selection.show(nil); home.open(p, store: store) }
    }
    private func start(_ s: GodStart, copying snapshot: ClusterSnapshot) { do { selection.show(CityScenePreview(.godBox, copying: snapshot, box: try GodBox(s))) } catch { GodBox.report(error, opening: s, to: selection.preview?.box?.session) } }
    nonisolated static func fitCamera(to bounds: CGRect, in viewport: CGSize) -> CityCamera {
        CityCamera.fitting(worldScreenBounds: bounds, in: viewport, margin: 24, labelInset: 30)
    }
    static func framedWorldBounds(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CGRect {
        if staticPaths.matchesFramedScape(scape) { return staticPaths.framedWorldBounds }
        return scape.plots.lazy.map(CitySceneStaticPaths.renderBounds)
            .reduce(staticPaths.framedWorldBounds) { $0.union($1) } } }

private struct CityKey: View {
    private typealias Style = SiteState
    let palette: AppPalette
    @State private var page = Style.Page.status
    private static let basics = [
        ("Standing and lit", "In use. Gold flags and gold windows mark your own jobs."),
        ("Ruins", "Free. Nobody is using this GPU, so you can."),
        ("Rotting ruins", "The further a ruin has decayed, the longer it has gone unused."),
        ("Giants", "Pressure: heat, a long queue or trouble somewhere in the cluster.")]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How to read the city").font(palette.text(15, .semibold)).accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Self.basics, id: \.0) { row($0.0, $0.1) }
                    palette.rule
                    ShellTabs(values: Style.Page.allCases, palette: palette, label: "Section", selection: $page, title: \.rawValue).padding(.leading, -8)
                    if page == .status { ForEach(Style.Code.allCases, id: \.self) { row($0.scene.label, $0.scene.reading) } }
                    else { ForEach(Style.readings) { if $0.page == page { row($0.title, $0.meaning) } } }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }
            palette.caption("Hover over anything in the city for its exact values.")
        }.padding(panelInset).frame(width: 375, height: 420).background(palette.surface).foregroundStyle(palette.primary)
    }
    private func row(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            palette.body(title, .semibold)
            palette.body(text, .regular, palette.secondary).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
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
    var tooltipHUD: [CGRect] = []
    var scene = Binding.constant(CitySceneChoice.live)
    var door: GodDoor?, play: ((GodDoor.Place?, Bool) -> Void)?
    @Environment(\.godRunsHidden) private var runsHidden
    @AppStorage("godBox.muted") private var muted = false
    @FocusState private var isSceneFocused: Bool
    @State private var bubble: CityWhyBubble?
    @State private var layout: RetainedCity?
    @State private var worldBuildGate = CityWorldBuildGate()
    @State private var worldBuildTask: Task<Void, Never>?
    @State private var pendingWorld: PendingWorld?
    @State private var baseCoordinator = CityBaseRenderCoordinator()
    @State private var soundOwner = UUID()
    @State private var soundEngine: CitySoundscape.Engine?
    @State private var lastSoundPublish: ContinuousClock.Instant?
    @State private var lastSoundSimulation: ContinuousClock.Instant?
    @State private var lastSoundCamera: CityCamera?
    @State private var cityHovered = false
    @FocusState private var controlFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var readingGuide = false
    private var box: GodBox? { preview?.box }
    private var feeder: EngineFeeder { box?.feeder ?? navigation.feeder }
    /// A God Box has a time of its own, which can stand still.
    private var now: Date { box?.now ?? .now }

    private var worldBounds: CGRect { box?.ground?.projected ?? layout?.paths.projectedGroundBounds ?? .null }
    private var fitBounds: CGRect { layout?.paths.framedWorldBounds ?? .null }
    private var hasViewport: Bool { viewportSize.width > 0 && viewportSize.height > 0 }
    private enum SceneInput: Equatable { case live(ClusterSource), preview }
    private var source: SceneInput { preview == nil ? .live(store.activeSource ?? store.preferences.source) : .preview }
    private var requestedSource: SceneInput { preview == nil ? .live(store.preferences.source) : .preview }
    private typealias ContentKey = RetainedCity.ContentKey
    private struct PendingWorld { let snapshot: ClusterSnapshot, content: ContentKey, source: SceneInput }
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
                 prefs: .init(enabled: store.preferences.citySoundEnabled && (box == nil || !muted), volume: store.preferences.citySoundVolume))
    }
    var body: some View { let live = isSceneLive, source = requestedSource, sound = soundKey
        GeometryReader { proxy in
            Group {
                if let publication, let layout, publicationSource == source, self.source == source {
                    sceneLayers(publication, layout: layout, viewport: proxy.size, live: live)
                } else if live, let box {
                    GrowingLand(plan: box.plan, theme: palette.god)
                } else if live, preview != nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Color.clear } }
            .onChange(of: proxy.size, initial: true) { _, size in
                viewportSize = size
                if live { fitCameraIfNeeded() }
                consumeFocusCommand() } }
        .background(ScrollWheelZoomCapture { location, dy in
            // Over a God Box its own surface and its lists take the wheel.
            guard isSceneLive, box == nil, layout != nil, hasViewport else { return false }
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
            if next != nil { equip() }
            if last != nil { suspendScene() }
            if next != nil { director.enqueue { $0.beginPresentation() } } }
        .task(id: live ? source : nil) {
            guard live else { return }
            // Let AppKit present the retained scene and header before the
            // first new simulation frame requests another raster.
            if publication != nil { await Task.yield() }
            guard !Task.isCancelled else { return }
            ingestCurrentSnapshot(at: now)
            fitCameraIfNeeded() }
        .background {
            if preview == nil {
                CitySceneDataIngress(store: store, isLive: live, hub: { hubInputs }) {
                    ingestSnapshot($0, at: .now)
                } onSignals: { reconcileSimulation(at: .now) } } }
        .task(id: live && preview == nil ? routerSocketPath : nil) { await PulseWatch.shared.follow(routerSocketPath, live: live && preview == nil) }
        .task(id: live ? preview?.choice : nil) { guard live, let preview, preview.choice != .shroud else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(preview.pollingInterval)) } catch { break }
                ingestCurrentSnapshot(at: now) } }
        .task(id: sound) {
            guard !Task.isCancelled else { return }
            if sound.live, sound.prefs.enabled, sound.prefs.volume > 0, soundEngine == nil {
                soundEngine = CitySoundscape.Engine.shared
            }
            soundEngine?.update(owner: soundOwner, live: sound.live, prefs: sound.prefs)
            if sound.live, sound.prefs.enabled { publishSound(cameraOnly: false, force: true) }
        }
        .onChange(of: camera) { publishSound(cameraOnly: true) }
        .task(id: live && box == nil ? publication?.nextWorldBoundary : nil) { guard live, box == nil, let boundary = publication?.nextWorldBoundary else { return }
            if await waitUntil(boundary) { reconcileSimulation(at: .now) } }
        .onChange(of: identity) { if live { reconcileSimulation(at: now) } }
        .onChange(of: live ? focusPlotID : nil) { consumeFocusCommand() }
        .onDisappear {
            soundEngine?.update(owner: soundOwner, live: false, prefs: sound.prefs)
            box?.session?.detach()
            resetInteraction(focused: false)
            suspendScene() }
        .allowsHitTesting(live).accessibilityHidden(!live).clipped() }
    private func displayTick(_ publish: Bool, _ frame: FrameTime) {
        if let flight = cameraFlight {
            let now = frame.date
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
        guard let box else { if publish { publishSimulation(at: frame.date) }; return }
        // The pad tells of no end to a pan, so a few still pictures are one.
        if let quiet = navigation.panQuiet { if quiet < 6 { navigation.panQuiet = quiet + 1 } else { (navigation.panQuiet, navigation.drag) = (nil, nil); settleCamera() } }
        if cameraFlight == nil, navigation.drag == nil, let p = box.session?.followed { follow(p) }
        if publish { box.updateWeather { w in director.enqueue { $0.decree?.weather = w } }; publishSimulation(at: box.now) }
    }
    /// The camera drifts after somebody without ever catching up at once.
    private func follow(_ p: SIMD3<Float>) {
        let there = CityCamera.centered(on: IsoProjection.project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)), scale: listener.scale, in: viewportSize).translation, here = listener.translation
        let way = CGSize(width: there.width - here.width, height: there.height - here.height)
        guard hypot(way.width, way.height) > 1.5 else { return }
        holdZoom(); editCamera(in: viewportSize) { $0.translation.width += way.width * 0.12; $0.translation.height += way.height * 0.12 } }
    private func waitUntil(_ date: Date) async -> Bool {
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
        return !Task.isCancelled }
    // All retained layers use the same world transform. Insets only move
    // the origin of their backing store, never the camera or gesture anchor.
    private struct Crop {
        let camera: CityCamera, size: CGSize
        init(_ view: CityCamera, _ viewport: CGSize, _ inset: CGFloat, scale: CGFloat) {
            let limit = CGFloat(CityBaseLayerPolicy.maxTextureSide) / max(1, scale)
            func margin(_ extent: CGFloat, _ amount: CGFloat) -> CGFloat {
                min(ceil(extent * amount), max(0, floor((limit - extent) / 2)))
            }
            let x = margin(viewport.width, inset), y = margin(viewport.height, inset)
            size = CGSize(width: viewport.width + 2*x, height: viewport.height + 2*y)
            camera = .init(scale: view.scale, translation: CGSize(width: view.translation.width + x, height: view.translation.height + y))
        }
        var visible: CGRect { CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size) }
    }
    private func groundWindow(_ pose: CityCamera, viewport: CGSize, band: ZoomBand, world: CityScenePublication,
                              layout: RetainedCity) -> (key: CityBaseRenderKey, visible: CGRect, demand: CGRect) {
        let zooming = navigation.target != nil && !navigation.isTranslating
        let crop = Crop(pose, viewport, zooming ? 0.04 : 0.20, scale: displayScale)
        let key = CityBaseRenderKey.make(geometrySignature: layout.content.geometry, viewport: crop.size,
            displayScale: displayScale, camera: crop.camera, band: band,
            // The ground is unlit paint, so the hour never repaints it. Snow is paint too.
            grade: world.frame.atmosphere.grade, snowEpoch: world.frame.directives.world.field.snowEpoch,
            content: CityBaseLayerPolicy.contentBounds(staticPaths: layout.paths), roadConditionID: world.frame.roadCondition?.id)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: pose, viewport: viewport)
        if zooming || key.terrain.overview { return (key, visible, crop.visible) }
        // Request the next row before the outer edge of the sprite margin
        // reaches it. tileRect already adds a quarter span around the crop.
        let demand = Crop(pose, viewport, 0.35, scale: displayScale).visible
        return (key.aligned(at: pose.scale), visible, demand)
    }
    private func sceneLayers(_ world: CityScenePublication, layout: RetainedCity, viewport: CGSize, live: Bool
    ) -> some View {
        let isWild = box?.ground?.isWild == true, scape = layout.scape, staticPaths = layout.paths, date = world.date
        let refreshState: SnapshotRefreshState = preview.map { $0.choice == .shroud ? .stale : .fresh } ?? store.refreshState(at: date)
        let (key, visible, wanted) = groundWindow(camera, viewport: viewport, band: band, world: world, layout: layout)
        let plate = isWild ? nil : baseCoordinator.displayFrame(for: key, visible: visible)
        let demand = live && !isWild ? CityBaseDemand(desired: key, visible: wanted, scale: camera.scale,
                                           displayed: plate, interacting: false, fit: fittedCamera?.scale) : nil
        // A street opening paints the incident tile first; the atlas does not depend on another pan.
        let resolution = max(1, floor(CGFloat(CityBaseLayerPolicy.maxTextureSide) / (max(viewport.width, viewport.height, 1) * displayScale)))
        let cached = baseCoordinator.overview?.key
        let currentAtlas = cached?.hasSameLayout(as: key) == true && cached?.sameWeather(as: key) == true && cached?.roadConditionID == key.roadConditionID
        let atlas = live && !isWild && baseCoordinator.frame?.key.hasSameLayout(as: key) == true && !currentAtlas
            ? CityBaseDemand(overview: key, fit: fittedCamera.map { $0.scale * resolution }) : nil
        return ZStack(alignment: .bottomTrailing) {
            let zooming = navigation.target != nil && !navigation.isTranslating
            let view = CityRenderer.impactCamera(camera, size: viewport, display: displayScale, fantasy: world.frame.fantasy,
                                                 reduceMotion: reduceMotion, interacting: zooming)
            EngineCity(scene: .init(world, scape: scape, paths: staticPaths, ground: plate, camera: view, band: band, viewport: viewport, scale: displayScale,
                                    still: reduceMotion, interacting: zooming, refresh: refreshState, selected: selectedPlotID, route: route, tip: engineTip(world, scape), isWild: isWild),
                       feeder: feeder, boundary: world.nextWorldBoundary, live: live, gliding: cameraFlight != nil, cadence: cadence, rig: navigation, pulse: displayTick,
                       runsHidden: runsHidden || box?.session?.isSaving == true)
                .allowsHitTesting(false)
            if box == nil { interactionSurface(scape, viewport: viewport, date: date) }
            else if live, let session = box?.session { let theme = palette.god
                GodPad(session) { factor, anchor in holdZoom(); zoom(by: factor, anchor: anchor, viewport: viewportSize) }
                    .acceptGodDrop(session)
                if !session.isHidden {
                    GodOverlay(session, theme: theme).onChange(of: session.layer == session.view.layer ? session.view.veil : nil, initial: true) { _, veil in feeder.veil = veil }
                        .onDisappear { feeder.veil = nil }
                }
                GodDirections(session, theme: theme)
                GameDesk(session: session, theme: theme, enlarge: door?.enlarge)
                    .onDisappear { session.wentAway() }
                    .onAppear { session.cameBack() }
                    .allowsHitTesting(!session.hasWheel).accessibilityHidden(session.hasWheel)
                if session.hasWheel { GodWheel(session, theme: theme) }
            }
            else if let session = box?.session, runsHidden || session.isSaving {
                Color.clear.allowsHitTesting(false).task {
                    while !Task.isCancelled { session.tick(0.2); try? await Task.sleep(for: .milliseconds(200)) }
                }
            }
            if live, let id = selectedPlotID, let plot = scape.plots.first(where: { $0.id == id }) {
                hud(for: plot, isStale: refreshState == .stale || refreshState == .unavailable,
                    now: date, viewportHeight: viewport.height - 24, frame: world.frame).cityChrome(at: .topTrailing)
            } else if live, preview == nil {
                // Built with the scene, not on the first stale frame.
                let warning = ClusterNotice(store: store, at: date)
                notice(warning).opacity(warning == nil ? 0 : 1).allowsHitTesting(warning != nil).accessibilityHidden(warning == nil).cityChrome(at: .topLeading)
            } else if live, preview?.choice == .queue, selectedPlotID == nil,
                      let plot = scape.plots.first(where: { $0.node.name == "n15" }),
                      let blocker = world.frame.directives.telemetry.ledger.fullNodeBlocker(for: plot) {
                QueueBlockerReadout(blocker: blocker, palette: palette).padding(6)
                    .cityTab(palette).cityChrome(at: .topLeading) }
            if live, let preview, preview.box == nil, selectedPlotID == nil { previewNotice(preview.choice).cityChrome(at: .bottomLeading) }
            if box == nil {
                controls.opacity(cityHovered || controlFocused || readingGuide || voiceOver ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: cityHovered)
                    .cityChrome(at: .bottomTrailing) } }
        .onHover { cityHovered = $0 }
        .onAppear { isSceneFocused = live }
        .onChange(of: demand, initial: true) { _, demand in
            guard navigation.preparation == nil else { return }
            defer { navigation.prefetched = nil }
            guard let demand else { baseCoordinator.cancel(primaryOnly: true); return }
            guard demand != navigation.prefetched else { return }
            requestBase(demand, layout: layout, frame: world.frame) }
        .onChange(of: atlas, initial: true) { _, atlas in
            if let atlas { requestBase(atlas, layout: layout, frame: world.frame, background: true) } } }
    private final class Navigation: CitySurfaceRig {
        var latest: CityScenePublication?
        lazy var feeder = EngineFeeder()
        var drag: CGSize?, magnification: CGFloat?
        var panQuiet: UInt8?
        override var isBusy: Bool { target != nil || drag != nil || magnification != nil || wheelQuiet != nil }
        // Quiet *presentations*, not elapsed milliseconds. A busy compositor
        // cannot accidentally finish a wheel gesture between two queued events.
        var wheelQuiet: UInt8?
        var deferredIngress = false
        var prefetched: CityBaseDemand?
        var preparation: Task<Void, Never>?
        // Translation does not change the pitch or the world-space crop of
        // the retained planes, so their normal depth-sorted timeline can run.
        var isTranslating: Bool {
            drag != nil && magnification == nil && wheelQuiet == nil && target != nil
        }
        func show(_ settled: CityCamera) { surface?.follow(target ?? settled) }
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
                    switch navigation.surface?.pick(value.location, in: listener)?.target {
                    case let .plot(id), let .civicIsland(id):
                        select(id, in: scape)
                    case nil: resetFromControl()
                    default: break }
                case let .second(value): handleTap(at: value.location, date: date) }
            })
            .focusable().focused($isSceneFocused)
            .onKeyPress(keys: [.escape, "+", "=", "-", "0"]) { press in
                switch press.key {
                case .escape where selectedPlotID != nil: selectedPlotID = nil
                case .escape, "0": resetFromControl()
                case "-": zoomFromControl(by: 1 / 1.4)
                default: zoomFromControl(by: 1.4) }
                return .handled } }
    /// The words under the pointer. A clicked thing keeps its own until they fade.
    private func engineTip(_ world: CityScenePublication, _ scape: CityScape) -> EngineScene.Tip? {
        func words(_ target: CityHitTarget) -> String? { CityWhyText.text(for: target, frame: world.frame, scape: scape, band: band) }
        // In a God Box people have words of their own, and with something in the hand the god looks at the ground.
        if let box { guard cityHovered, let s = box.session, !s.isHidden, s.power == nil, s.room == nil, !s.hasWheel, s.view.hoverFact == nil, box.ground?.isWild == false, let point = hover.point,
                           let hit = navigation.surface?.pick(point, in: listener), !hit.id.hasPrefix("resident."), let text = words(hit.target) else { return nil }
            return .init(text: text, at: point, opacity: 1, pointer: false, avoiding: tooltipHUD) }
        let opacity = bubble.map { CityBubbleTiming.opacity(shownAt: $0.shownAt, now: world.date) } ?? 0
        if let point = hover.point, !tooltipHUD.contains(where: { $0.contains(point) }), let hit = navigation.surface?.pick(point, in: listener),
           opacity == 0 || bubble?.target != hit.target || bubble?.entityID != hit.id, let text = words(hit.target) {
            return .init(text: text, at: point, opacity: 1, pointer: false, avoiding: tooltipHUD) }
        guard let bubble, opacity > 0, let p = feeder.followed, let text = words(bubble.target) else { return nil }
        let anchor = listener.apply(IsoProjection.project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)))
        guard CGRect(origin: .zero, size: viewportSize).contains(anchor) else { return nil }
        return .init(text: text, at: anchor, opacity: opacity, pointer: true, avoiding: tooltipHUD)
    }
    private func publishSimulation(at date: Date) {
        guard isSceneLive, let layout, pendingWorld == nil, publicationSource == requestedSource,
              director.previousObservation != nil else { return }
        let opening = publication?.frame.directives.world.step ?? 0
        director.submit { [reduceMotion, cadence, choice = preview?.choice, feeder, god = box?.ground, hour = box?.hour, wind = box?.session?.desk.view.wind, lightning = box?.session?.desk.lightning,
                           pulse = preview == nil ? PulseWatch.shared.reading(at: date, identity: identity) : nil,
                           lens = listener, viewport = viewportSize, density = displayScale] world in
            world.watch(feeder.life.road)
            // The engine decides detail by itself, so its world is always the full one.
            let next = CityScenePublication(director: world, scape: layout.scape, paths: layout.paths, date: date, band: .street,
                                            reduceMotion: reduceMotion, preview: choice, hour: hour, wind: wind ?? .zero, lightning: lightning)
            feeder.step(.init(scape: layout.scape, paths: layout.paths, frame: next.frame, sample: next.palette.sample, stages: next.densityStages,
                                  date: date, reduceMotion: reduceMotion, interval: Float(cadence), density: lens.scale * density,
                                  window: CityBaseLayerPolicy.visibleProjectedRect(camera: lens, viewport: viewport), pulse: pulse, god: god))
            return next
        } deliver: { result in
            guard isSceneLive, pendingWorld == nil, self.layout?.paths.agentLayoutID == layout.paths.agentLayoutID else { return }
            let direct = opening >= 8 && selectedPlotID == nil && bubble == nil &&
                navigation.surface?.advance(result, selection: layout.scape.observationID,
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
                            viewport: viewportSize, night: publication.palette.sample.night, giants: box?.feeder.giants?.sounds() ?? [], wild: box?.ground?.isWild == true)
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
        if !focused { box?.session?.loseFocus() }
        if let box, fittedCamera != nil, hasViewport { box.place = (camera.invert(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)), camera.scale) }
        (navigation.drag, navigation.magnification, navigation.panQuiet, navigation.deferredIngress) = (nil, nil, nil, false)
        (isSceneFocused, hover.point, bubble, cameraFlight) = (focused, nil, nil, nil)
        if !focused { readingGuide = false } }
    private func suspendScene() {
        director.endPresentation()
        director.enqueue { $0.interruptObservations() }
        cancelWorldBuild()
        baseCoordinator.cancel() }
    private func ingestCurrentSnapshot(at date: Date) {
        ingestSnapshot(preview?.observation(at: date, world: publication?.frame.directives.world).snapshot ?? store.snapshot, at: date) }
    private func ingestSnapshot(_ snapshot: ClusterSnapshot, at date: Date) {
        // Its city never changes shape, so a God Box need not wait for a camera that may follow somebody for hours.
        if navigation.target != nil, box == nil { navigation.deferredIngress = true; return }
        guard isSceneLive, rebuildScapeIfNeeded(snapshot: snapshot) else { return }
        reconcileSimulation(at: date, snapshot: snapshot)
        consumeFocusCommand() }
    private func fitCameraIfNeeded() {
        guard let layout, !layout.scape.plots.isEmpty, hasViewport else { return }
        if let ground = box?.ground { fitCamera(on: ground); return }
        let fit = CitySceneView.fitCamera(to: fitBounds, in: viewportSize)
        if fittedCamera == nil || fittedCamera == camera { camera = fit; updateBand() }
        fittedCamera = fit }
    /// Restoring the camera does not change Fit: it still shows the whole country.
    private func fitCamera(on ground: GodGround) {
        func fit(_ r: CGRect) -> CityCamera { CityCamera.fitting(worldScreenBounds: r, in: viewportSize, margin: 16, labelInset: 60) }
        let isFirst = fittedCamera == nil, land = fit(ground.bounds.cityBox(0, 1).projectedBounds); fittedCamera = land
        guard isFirst else { return }
        if let p = box?.place { camera = .centered(on: p.middle, scale: max(land.scale, p.scale), in: viewportSize); camera.clampTranslation(worldScreenBounds: worldBounds, viewport: viewportSize) }
        else { camera = ground.isWild ? land : fit(fitBounds) }
        updateBand() }
    private func reconcileSimulation(at date: Date, snapshot: ClusterSnapshot? = nil) {
        if navigation.target != nil, box == nil { navigation.deferredIngress = true; return }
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
    private func requestBase(_ demand: CityBaseDemand, layout: RetainedCity, frame: CityFrameState, background: Bool = false) {
        let key = demand.key, request = CityGroundPlateRequest(scape: layout.scape, staticPaths: layout.paths,
                                             key: key, cameraScale: demand.scale,
                                             roadCondition: frame.roadCondition, snow: CitySnowSnapshot(frame.directives.world.field))
        let prior = background ? nil : baseCoordinator.frame
        baseCoordinator.request(key: key, delay: demand.delay, background: background) {
            CityGroundPlate.render(request, reusing: prior)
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
        let target = CitySceneView.fitCamera(to: fitBounds, in: viewportSize)
        fittedCamera = target
        moveCamera(to: target, animated: !reduceMotion) }
    private func notice(_ warning: ClusterNotice?) -> some View {
        palette.caption(warning?.text ?? "", palette.tint(.wait)).padding(.horizontal, 8).frame(height: 24)
            .cityTab(palette).help(warning?.help ?? "") }
    private func previewNotice(_ choice: CitySceneChoice) -> some View {
        HStack(spacing: 4) {
            palette.caption("\(choice.rawValue): sample data, not the cluster.", palette.tint(.wait)).padding(.leading, 8)
            Button { scene.wrappedValue = .live } label: { palette.caption("Show live", palette.primary).padding(.horizontal, 8).frame(height: 24) }
                .shellButton(palette) }
        .fixedSize().cityTab(palette) }
    /// The ground under a place on screen.
    private func ground(at p: CGPoint) -> CGPoint { navigation.surface?.ground(at: p, in: listener) ?? { let q = IsoProjection.unproject(listener.invert(p)); return CGPoint(x: q.x, y: q.y) }() }
    /// Lends the God Box this view: its camera, its picture and its window.
    private func equip() { guard let box, let session = box.session, let land = box.ground else { return }
        var h = GodHost(); h.cityPowers = session.host.cityPowers
        // The camera of the last picture, not the destination of a pan or a zoom still in flight.
        let surface = { navigation.surface as? EngineCity.Surface }
        h.spot = { [desk = session.desk] p in surface()?.painted(at: p, land: desk.aim.land) }
        h.project = { p in surface()?.picture.project(p) }
        h.photograph = { receive in
            guard let view = surface() else { receive(nil); return }
            view.photograph(receive)
        }
        h.crowd = { visit in surface()?.visitPicture(visit) }
        h.rigs = { [art = box.feeder.giants] contains in art?.inside(contains) ?? [] }
        h.pan = { by in cameraFlight = nil; if navigation.drag == nil { navigation.drag = .zero }; navigation.panQuiet = 0; pan(by: by) }
        h.zoom = { zoomFromControl(by: $0) }
        h.fit = { if let fittedCamera { moveCamera(to: fittedCamera, animated: !reduceMotion) } }
        h.fly = { visit(CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)), height: 0) }
        h.middle = { let q = IsoProjection.unproject(listener.invert(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))); return .init(Float(q.x), Float(q.y)) }
        h.framing = {
            let middle = listener.invert(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
            return KeptWorld.Camera(middle: middle, scale: listener.scale)
        }
        h.cityDeed = { id, p in if let power = CityPower.named(id) { cast(power, at: p) } }
        h.city = { [weak box] in box?.city.flatMap { try? JSONEncoder().encode($0) } }
        if let door { h.start = door.start; h.leave = door.leave; if let enlarge = door.enlarge { h.enlarge = { enlarge(.window) } } }
        session.host = h }
    /// Does it to the copy in the box. `point`: where on screen; nil for what happens to the whole city.
    private func cast(_ power: CityPower, at point: CGPoint?) { guard let box, let layout else { return }
        let target = point.map(ground(at:)) ?? .zero
        director.enqueue { [life = feeder.life, scape = layout.scape, paths = layout.paths, date = box.now] world in
            let deed = world.wield(power, at: target, scape: scape, paths: paths, date: date)
            if let place = deed.place, let cue = power.cue(at: place) { life.play(cue) }
            Task { @MainActor in if !deed.words.isEmpty { box.session?.say(deed.words) }
                switch power {
                case .cthulhu: if let p = deed.place, p != .zero { visit(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), height: 10) }
                case .golem: if let golem = publication?.frame.fantasy.golem { visit(golem.location ?? golem.center, height: 5) }
                default: break } } } }
    /// Some live too far out to be seen from the streets. The view flies to them.
    private func visit(_ p: CGPoint, height: CGFloat) { guard let fit = fittedCamera else { return }
        var next = CityCamera.centered(on: IsoProjection.project(p.x, p.y, height), scale: max(fit.scale, listener.scale, min(1.5, viewportSize.width / 360)), in: viewportSize)
        next.clampTranslation(worldScreenBounds: worldBounds, viewport: viewportSize)
        moveCamera(to: next, animated: !reduceMotion) }
    private var controls: some View {
        HStack(spacing: 0) {
            control("+", "Zoom in") { zoomFromControl(by: 1.4) }
            control("−", "Zoom out") { zoomFromControl(by: 1 / 1.4) }
            control("Fit", "Fit the whole city", action: resetFromControl)
            if preview == nil, let play {
                Menu {
                    ForEach(GodDoor.Place.allCases, id: \.self) { choice in
                        Button { play(choice, true) } label: {
                            if choice == GodBoxHome.shared.place { Label(choice.rawValue, systemImage: "checkmark") }
                            else { Text(choice.rawValue) }
                        }
                    }
                } label: { palette.body("God Box").padding(.horizontal, 4).frame(height: 26) }
                  primaryAction: { play(nil, true) }
                .menuStyle(.button).shellButton(palette).fixedSize().help("Open your world. Choose where to play with the arrow.")
            }
            Rectangle().fill(palette.divider).frame(width: 1, height: 14)
            more }
        .focused($controlFocused).cityTab(palette) }
    private func control(_ title: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { palette.body(title).frame(minWidth: 28).padding(.horizontal, title.count > 1 ? 4 : 0).frame(height: 26) }
            .shellButton(palette).help(help).accessibilityLabel(help) }
    private var more: some View {
        @Bindable var preferences = store.preferences
        return Menu {
            if preview == nil, let play { Button("Play with this city") { play(nil, false) }; Divider() }
            Button("How to read the city") { readingGuide = true }
            Toggle("Sound", isOn: $preferences.citySoundEnabled)
            if canRoute {
                Toggle("Show suggested GPU", isOn: $preferences.dioramaShowsRoute)
                if preferences.dioramaShowsRoute, let route, let openRouter { Button(route.summary) { openRouter() } }
            }
            Picker("Scene", selection: scene) {
                Text(CitySceneChoice.live.rawValue).tag(CitySceneChoice.live)
                Section("Previews with sample data") {
                    ForEach(CitySceneChoice.allCases.filter { $0 != .live }, id: \.self) { Text($0.rawValue).tag($0) } } }
            .pickerStyle(.menu)
        } label: { palette.body("More").padding(.horizontal, 8).frame(height: 26) }
        .menuStyle(.button).shellButton(palette).menuIndicator(.hidden).fixedSize()
        .help("Play, guide, sound, suggested GPU and scenes").accessibilityLabel("More: play, guide, sound, suggested GPU and scenes")
        .popover(isPresented: $readingGuide, arrowEdge: .top) { CityKey(palette: palette) } }
    private func rebuildScapeIfNeeded(snapshot: ClusterSnapshot) -> Bool { let content = ContentKey(snapshot)
        // The same city in another window: built again it would be a new one, and its people with it.
        if layout == nil, let kept = box?.layout { layout = kept; fitCameraIfNeeded() }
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
        worldBuildTask = Task { let groundwork = box?.ground == nil ? box?.groundwork : nil
            let (result, ground) = await Task.detached(priority: .userInitiated) {
                let city = CityWorldBuild.build(snapshot: request.snapshot, generation: generation, geometrySignature: request.content.geometry)
                return (city, groundwork?(city.staticPaths))
            }.value
            worldBuildTask = nil
            if worldBuildGate.accepts(generation), let pendingWorld, isSceneLive,
               pendingWorld.source == request.source, pendingWorld.content.geometry == request.content.geometry {
                if let ground { box?.settle(on: ground) }
                applyWorldBuild(result, request: pendingWorld, original: request.content) }
            if isSceneLive { buildNextWorld() } } }
    private func applyWorldBuild(_ result: CityWorldBuildResult, request: PendingWorld, original: ContentKey) {
        let scape = original == request.content ? result.scape : result.scape.updatingActivity(from: request.snapshot)
        layout = RetainedCity(scape: scape, paths: result.staticPaths, content: request.content)
        if let box { box.layout = layout; equip() }
        director.enqueue { $0.installAgentSystem(result.agentSystem, for: result.staticPaths, scape: result.scape) }
        pendingWorld = nil
        if let selectedPlotID, !scape.plots.contains(where: { $0.id == selectedPlotID }) { self.selectedPlotID = nil }
        fitCameraIfNeeded()
        reconcileSimulation(at: now, snapshot: request.snapshot)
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
        if box?.ground?.isWild != true, let layout, let world = publication {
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
            navigation.show(target)
            if navigation.deferredIngress { navigation.deferredIngress = false; ingestCurrentSnapshot(at: now) }
            else if reduceMotion { publishSimulation(at: now) }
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
        guard let (target, id) = navigation.surface?.pick(point, in: listener) else {
            bubble = nil
            selectedPlotID = nil
            return }
        switch target {
        case .plot, .civicIsland, .tree:
            bubble = nil
        default:
            feeder.follow()
            bubble = CityWhyBubble(target: target, entityID: id, shownAt: date) }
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
             .ferryPier, .ferryTicketBooth, .abyssMonolith, .resident, .fighter:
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
// MARK: - Engine host
/// The device, queue and shaders. Made once per process, off the main thread, because a first launch compiles for up to two seconds.
final class CityEngine: @unchecked Sendable { // immutable
    private static let shared = Task.detached(priority: .utility) { CityEngine() }
    let queue: MTLCommandQueue, ink, world: MTLLibrary
    struct Parts { let sky, tags: InkRenderer, world: EngineRenderer }
    /// Made with the shaders, away from the main thread, for whichever view comes first.
    private let ready = OSAllocatedUnfairLock<Parts?>(uncheckedState: nil)
    private func build() throws -> Parts { .init(sky: try InkRenderer(queue: queue, library: ink), tags: try InkRenderer(queue: queue, library: ink),
                                                 world: try EngineRenderer(device: queue.device, library: world, cache: Self.cache)) }
    func parts() throws -> Parts { if let made = ready.withLockUnchecked({ p in defer { p = nil }; return p }) { return made }; return try build() }
    /// Models the engine had to build itself, so the next launch need not.
    static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("ColbyGPUCluster/bricks")
    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7), let queue = device.makeCommandQueue() else { return nil }
        do { (self.queue, ink, world) = (queue, try EngineShaders.library("Ink", on: device), try EngineRenderer.library(on: device)) }
        catch { NSLog("city engine: %@", "\(error)"); return nil }
        if let folder = Self.cache?.deletingLastPathComponent() { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let first = Unshared(try? build()); ready.withLockUnchecked { $0 = first.value }
    }
    /// Called once at launch. Whoever awaits `ready` before it is done lends it their priority.
    static func prepare() { _ = shared }
    static var ready: CityEngine? { get async { await shared.value } }
}
/// Turns each published step into changes for the engine. Fed on the simulation's lane, emptied on the drawing thread:
/// a publication the view never shows still leaves its changes here, so the engine misses nothing.
/// Hands a value to another thread that uses only its thread-safe part.
struct Unshared<T>: @unchecked Sendable { let value: T; init(_ value: T) { self.value = value } }
final class EngineFeeder: @unchecked Sendable { // `feed` belongs to the lane that calls `step`; the rest is behind the lock
    typealias Target = (target: CityHitTarget, id: String)
    private struct Box { var desk: Desk?, veil: GroundVeil?, targets: [UInt32: CityHitTarget] = [:], restart = false, touched, followed: Followed?, crowd: CrowdSteps?, world: EngineRenderer?, hosts: [String] = [], jobs: [UInt64: String] = [:], fight = FightMarks(), walls = WallChunks(), cars: [InstanceID: SIMD3<Float>] = [:] }
    /// A clicked thing and the point its bubble hangs on. The first of its parts to stir carries the point along.
    private struct Followed { let tag: UInt32; var at: SIMD3<Float>, part: (id: InstanceID, at: SIMD3<Float>)? = nil, person: (row: Int, generation: UInt8)? = nil }
    private let feed = CityEngineFeed(), box: OSAllocatedUnfairLock<Box>
    /// The people, on their own queue. Every change of the scene goes through here, so they stand on what is drawn.
    let life: SimDriver
    private var dressed = false, layout: UUID?
    /// Also the peoples, animals and monsters of a God Box.
    fileprivate let figures: Bool
    fileprivate let giants: CityGiantArt?
    /// Where the surveyed ground is kept.
    static let ground = CityEngine.cache?.deletingLastPathComponent().appendingPathComponent("ground")
    /// A clock of one's own keeps time by hand, for captures.
    init(clock: (@Sendable () -> Double)? = nil, figures: Bool = false, capture: (@Sendable ([SimEvent]) -> Void)? = nil) { let box = OSAllocatedUnfairLock(uncheckedState: Box()), now = clock ?? { CACurrentMediaTime() }; (self.box, self.figures) = (box, figures)
        let art = figures ? CityGiantArt() : nil; giants = art
        var hooks = SimDriver.Hooks(now: now) { world, time, duration in
            let events = world.events // valid until the next step
            capture?(events)
            guard let crowd = box.withLockUnchecked({ $0.crowd }) else { return }
            crowd.step(capacity: SimDriver.capacity, at: time, duration: duration) { rows in let n = world.writeCrowd(into: rows)
                if let sim = world as? CrowdWorld { let cars = box.withLockUnchecked { b in b.cars }; sim.hold(rows, n, cars) }
                box.withLockUnchecked { b in b.walls.dress(rows, n, events)
                    // No duration: a cut or a still city, and neither bleeds.
                    if duration > 0, let gore = b.world?.gore {
                        // The Box keeps the fallen drops in its land, not the city's decal ring.
                        gore.add(b.fight.bursts(events, rows, n), at: time, over: duration,
                                 stains: !figures, blood: !figures || (world as? CrowdWorld)?.showsBlood != false)
                    }
                    FightMarks.dress(rows, n, figures: figures) }
                let drawn = figures ? (box.withLockUnchecked { $0.desk }?.dressChanges(rows, n, city: CityWardrobe.realm.costumes) ?? n) : n
                art?.hideCostumes(rows, n)
                return drawn }
        }
        if !figures { hooks.cache = Self.ground }; hooks.dress = CityWindowWear.model
        life = SimDriver(hooks, automatic: clock == nil) }
    /// Whose land is whose, over the ground of a God Box.
    var veil: GroundVeil? { get { box.withLockUnchecked { $0.veil } } set { box.withLockUnchecked { $0.veil = newValue } } }
    func join(_ desk: Desk) { desk.giantArt = giants; box.withLockUnchecked { $0.desk = desk } }
    /// Where the people are drawn.
    func populate(_ world: any VoxelRenderer) {
        if figures { Figures.fitCity(CityWardrobe.shared.models, CityWardrobe.shared.costumes) }
        world.costumes = figures ? CityWardrobe.realm.costumes + Figures.costumes : CityWardrobe.shared.costumes; let part = Unshared((world.crowd, world as? EngineRenderer)); box.withLockUnchecked { b in
        if figures, b.world != nil, b.world !== part.value.1 { b.restart = true }
        (b.crowd, b.world) = part.value } }
    func step(_ input: CityEngineFeed.Input) {
        let restart = box.withLockUnchecked { b in defer { b.restart = false }; return b.restart }
        if restart { feed.reset(); if figures { dressed = false; box.withLockUnchecked { $0.desk }?.redraw() } }
        feed.road = life.road
        var input = input; if input.god != nil { input.fullMoon = box.withLockUnchecked { $0.desk }?.view.isFullMoon == true }
        let changes = feed.update(input), targets = feed.targets, cars = feed.drawnCars
        life.drive(feed.movers, over: input.reduceMotion ? 0 : input.interval); life.warn(CityEngineFeed.perils(input))
        // New models are unpacked here, before the main thread meets them.
        box.withLockUnchecked { b in b.cars = cars; b.walls.note(changes); return b.world }?.prepare(changes)
        if !dressed { dressed = true; life.post(figures ? CityWardrobe.realm.models + Figures.models : CityWardrobe.shared.models) }
        life.post(changes, whole: restart)
        life.tell(CityEngineFeed.truth(input), on: layout == input.paths.agentLayoutID ? nil : CityEngineFeed.ground(input)); layout = input.paths.agentLayoutID
        let hosts = input.god?.isWild == true ? [] : input.scape.blocks.map(\.node.name) // in the order of `truth`
        let named = (input.pulse?.held.map(\.job) ?? []) + (input.pulse?.waiting.compactMap(\.job) ?? []), jobs = Dictionary(named.map { (CityEngineFeed.job($0), $0) }, uniquingKeysWith: { a, _ in a })
        box.withLockUnchecked { b in b.targets = targets; b.hosts = hosts; b.jobs = jobs
            guard b.followed != nil else { return }
            for change in changes { switch change {
                case let .put(id, now) where now.tag == b.followed!.tag && (b.followed!.part == nil || b.followed!.part!.id == id): carry(&b.followed!, id, now.position)
                case let .move(id, to, _, _) where b.followed!.part?.id == id: carry(&b.followed!, id, to)
                default: break } } } }
    private func carry(_ f: inout Followed, _ id: InstanceID, _ to: SIMD3<Float>) { if let was = f.part?.at { f.at += to - was }; f.part = (id, to) }
    /// The last thing picked. A click follows it.
    func touch(_ tag: UInt32, at: SIMD3<Float>) { box.withLockUnchecked { $0.touched = .init(tag: tag, at: at) } }
    func follow() { box.withLockUnchecked { $0.followed = $0.touched } }
    var followed: SIMD3<Float>? { let (f, world) = box.withLockUnchecked { ($0.followed, Unshared($0.world)) }
        guard let f, let p = f.person else { return f?.at }
        return world.value?.place(ofRow: p.row, generation: p.generation) } // gone indoors: the bubble goes too
    /// Somebody of the simulated crowd was picked. Nil when they belong to no machine and to no job.
    func person(_ row: Int, _ generation: UInt8, at: SIMD3<Float>) -> CityHitTarget? {
        if let c = life.claim(row: row, generation: generation) { return box.withLockUnchecked { b in b.touched = .init(tag: 0, at: at, person: (row, generation))
            return .fighter(.init(job: b.jobs[c.job], host: c.machine.flatMap { $0 < b.hosts.count ? b.hosts[$0] : nil }, waits: c.machine == nil, gigabytes: c.gigabytes, perBody: c.perBody, mine: c.mine)) } }
        guard let k = life.home(row: row, generation: generation) else { return nil }
        return box.withLockUnchecked { b in guard k < b.hosts.count else { return nil }; b.touched = .init(tag: 0, at: at, person: (row, generation)); return .resident(b.hosts[k]) } }
    func take() -> [SceneChange] { life.drain() }
    func target(_ tag: UInt32) -> CityHitTarget? { box.withLockUnchecked { $0.targets[tag] } }
    /// The engine forgot its world. The next step sends all of it again.
    func restart() { box.withLockUnchecked { $0 = Box(desk: $0.desk, veil: $0.veil, restart: true, crowd: $0.crowd, world: $0.world) } }
}
/// What one engine frame shows. The view and the harness fill in the same thing.
struct EngineScene {
    var frame: CityFrameState, date: Date, colors: CityPaletteFrame, skySample: CityPalette.Sample, stages: [String: Int]
    let scape: CityScape, paths: CitySceneStaticPaths
    /// Road paint and turf, unlit. The last one stays until its replacement is ready.
    var ground: CityBaseFrame?
    var camera: CityCamera, band: ZoomBand, viewport: CGSize, scale: CGFloat
    var still = false, interacting = false
    var refresh: SnapshotRefreshState = .fresh, selected: String?, route: CityRoute?
    /// A tooltip already worded and placed: under the pointer, or following what was clicked.
    var tip: Tip?
    /// A land without a city: its machines have no names to write.
    var isWild = false
    struct Tip: Equatable { let text: String, at: CGPoint, opacity: Double, pointer: Bool, avoiding: [CGRect] }
    var renderer: CityRenderer { CityRenderer(scape: scape, staticPaths: paths, reduceMotion: still, densityStages: stages, isInteracting: interacting) }
    var lens: Camera { .init(scale: camera.scale, translation: camera.translation, viewport: viewport, displayScale: scale) }
    /// The ground in view from where single people can be told apart; there the simulation keeps them from standing in each other.
    var closeUp: (low: SIMD2<Float>, high: SIMD2<Float>)? { guard camera.scale * scale >= 3 else { return nil }
        let r = IsoProjection.groundWindow(CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)); return (.init(Float(r.minX), Float(r.minY)), .init(Float(r.maxX), Float(r.maxY))) }
    var pixels: (w: Int, h: Int) { (Int(ceil(viewport.width * scale)), Int(ceil(viewport.height * scale))) }

    /// Everything the sky's picture depends on. Clouds step by whole points and stars eight times a second, so most frames match the last.
    /// The air itself drifts all the time, so it counts only in steps the eye could find.
    struct SkyKey: Equatable { let viewport: CGSize, scale: CGFloat, palette: Int, grade: Grade, peak: UInt8, overcast, frozen, dread, carcosa, abyss, drift, twinkle: Int, stir: Double }
    var skyKey: SkyKey { let f = frame, night = skySample.night, omens = f.directives.skyOmens
        // Shooting stars and lightning run on the clock; lightning starts at the storm level drawBackdropSky gives it.
        let stirred = !still && (!f.fantasy.stars.isEmpty || omens.storm > 0.35)
        func step(_ x: Double) -> Int { Int((x * 128).rounded()) }
        return .init(viewport: viewport, scale: scale, palette: colors.key, grade: f.atmosphere.grade, peak: CityPixelLighting.Sky.peak(f.atmosphere.sunPeak),
                     overcast: step(f.atmosphere.overcast), frozen: step(f.atmosphere.frozen), dread: step(omens.dread), carcosa: step(omens.carcosaLevel),
                     abyss: step(omens.abyssLevel), drift: still ? 0 : Int(f.cloudTravel * viewport.width),
                     twinkle: night > 0.3 && !still ? Int(floor(f.beat * 8)) : 0, stir: stirred ? f.beat : 0) }
    func drawSky(_ ink: inout CityInk) { let f = frame
        renderer.drawBackdrop(context: &ink, size: viewport, sample: skySample, beat: f.beat, date: date, atmosphere: f.atmosphere,
                              wind: f.mood.wind, cloudTravel: f.cloudTravel, shootingStars: f.fantasy.stars, omens: f.directives.skyOmens) }
    /// Tags move with the camera and with the islands they name.
    struct TagKey: Equatable { let camera: CityCamera, viewport: CGSize, scale: CGFloat, observation: UUID, band: ZoomBand, refresh: SnapshotRefreshState
        let selected: String?, route: CityRoute?, tip: Tip?, shrouded: Bool, decks: [String: Int] }
    var tagKey: TagKey { .init(camera: camera, viewport: viewport, scale: scale, observation: scape.observationID, band: band, refresh: refresh, selected: selected,
        route: route, tip: tip, shrouded: frame.directives.shroud, decks: frame.sitePoses.mapValues { Int(($0.deckZ * camera.scale * scale * 2).rounded()) }) }
    func drawTags(_ ink: inout CityInk) { let painter = renderer
        if !isWild { painter.drawTags(context: &ink, size: viewport, sample: colors.sample, camera: camera, band: band, frame: frame,
                         refreshState: refresh, selectedPlotID: selected, route: route) }
        if let tip { painter.drawWhyBubble(context: &ink, text: tip.text, at: tip.at, size: viewport, avoiding: tip.avoiding, opacity: tip.opacity, pointer: tip.pointer) } }
}
extension EngineScene {
    init(_ world: CityScenePublication, scape: CityScape, paths: CitySceneStaticPaths, ground: CityBaseFrame?, camera: CityCamera, band: ZoomBand,
         viewport: CGSize, scale: CGFloat, still: Bool, interacting: Bool, refresh: SnapshotRefreshState, selected: String?, route: CityRoute?, tip: Tip?, isWild: Bool = false) {
        self.init(frame: world.frame, date: world.date, colors: world.palette, skySample: world.skySample, stages: world.densityStages, scape: scape, paths: paths,
                  ground: ground, camera: camera, band: band, viewport: viewport, scale: scale, still: still, interacting: interacting, refresh: refresh, selected: selected, route: route, tip: tip, isWild: isWild) }
    mutating func step(to world: CityScenePublication) {
        (frame, date, colors, skySample, stages) = (world.frame, world.date, world.palette, world.skySample, world.densityStages) }
}
/// One layer of ink and the state of the scene it shows. It has a renderer and a thread of its own, so nothing on the main thread waits for text to be set.
@MainActor final class InkPane<Key: Equatable> {
    let ink: InkRenderer
    private(set) var front = InkLayer(), key: Key?, redraws = 0
    private var back = InkLayer(), ticket = 0, isBusy = false
    private let lane = DispatchQueue(label: "city.ink", qos: .userInitiated)
    init(_ ink: InkRenderer) { self.ink = ink }
    /// Show `wanted`. With `waits` it is there on return; otherwise the old picture stays until `changed` is called.
    func show(_ wanted: Key, width: Int, height: Int, scale: CGFloat, waits: Bool, changed: @escaping () -> Void, _ draw: @escaping (inout CityInk) -> Void) {
        guard key != wanted, waits || !isBusy else { return }
        ticket += 1; isBusy = true
        let mine = ticket, job = Unshared((ink: ink, layer: back, draw: draw, wanted: wanted, changed: changed))
        let work: @Sendable () -> Bool = {
            do { try job.value.ink.redraw(job.value.layer, width: width, height: height, scale: scale) { CityInk.engine($0, display: scale, job.value.draw) }; return true }
            catch { NSLog("city ink: %@", "\(error)"); return false } }
        // A picture overtaken by a newer one is dropped.
        if waits { finish(mine, wanted, lane.sync(execute: work)) }
        else { lane.async { let done = work(); DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(mine, job.value.wanted, done); job.value.changed() } } } } }
    private func finish(_ mine: Int, _ shown: Key, _ done: Bool) { guard mine == ticket else { return }
        isBusy = false; redraws += 1
        if done { swap(&front, &back); key = shown } }
    func sleep() { ticket += 1; isBusy = false; key = nil; front.clear()
        let rest = Unshared((ink, back)); lane.async { rest.value.1.clear(); rest.value.0.sleep() } }
}
/// Draws whole frames: sky ink, then the world, then tags. Ink is painted again only when its key changes.
@MainActor final class EngineStage {
    let engine: CityEngine, world: any VoxelRenderer
    private let sky: InkPane<EngineScene.SkyKey>, tags: InkPane<EngineScene.TagKey>
    init?(_ engine: CityEngine) {
        do { let parts = try engine.parts(); (sky, tags, world) = (InkPane(parts.sky), InkPane(parts.tags), parts.world) }
        catch { NSLog("city engine: %@", "\(error)"); return nil }
        self.engine = engine
        if PassClock.shared == nil, CommandLine.arguments.contains("--city-frame-log") { PassClock.shared = PassClock(engine.queue.device) }
    }
    /// GPU milliseconds a frame, by pass, since the last call. Nil unless `--city-frame-log`.
    static var passes: String? { PassClock.shared.map { $0.take().map { String(format: "%@ %.2f", $0.name, $0.ms) }.joined(separator: ", ") } }
    /// Pictures of ink drawn so far. At rest neither moves.
    var redraws: (sky: Int, tags: Int) { (sky.redraws, tags.redraws) }
    private var worldChanged = false, paved: CityLayerImage?
    /// The harness draws on the main thread and may wait for the shaders.
    static let capture = CityEngine().flatMap { EngineStage($0) }
    /// Captures step the world themselves, one frame at a time, and find the city's day already under way.
    private let clock = OSAllocatedUnfairLock(initialState: 0.0)
    private lazy var feeder = { let f = EngineFeeder(clock: { [clock] in clock.withLock { $0 } }); f.populate(world); return f }()
    private nonisolated static let warmth = 30.0
    private func live(_ scene: EngineScene) { let now = scene.frame.beat, opening = !populated
        if opening { clock.withLock { $0 = now - Self.warmth }; feeder.life.show(); feeder.life.catchUp(); feeder.life.save() } // Whoever takes a picture leaves the ground for the next to open.
        clock.withLock { $0 = now }; feeder.life.look(at: scene.closeUp); feeder.life.catchUp() }
    func image(_ scene: EngineScene, _ input: CityEngineFeed.Input) -> CGImage? { feeder.step(input); live(scene); apply(feeder.take()); return image(scene, time: scene.frame.beat) }
    /// Hand the world its changes. An empty list means nothing moved, and no frame is due.
    func apply(_ changes: [SceneChange]) { if !changes.isEmpty { world.apply(changes); worldChanged = true; populated = true } }
    private(set) var populated = false
    /// True: it is another than before, so a frame is due.
    func lay(_ v: GroundVeil?) -> Bool { guard let w = world as? EngineRenderer, w.veil != v else { return false }; w.veil = v; worldChanged = true; return true }
    func isStale(_ scene: EngineScene) -> Bool { worldChanged || scene.ground?.display !== paved || sky.key != scene.skyKey || tags.key != scene.tagKey }
    /// Sky and labels have been drawn at least once.
    var isInked: Bool { sky.key != nil && tags.key != nil }
    /// Told on the main thread when ink drawn elsewhere is ready.
    var inkArrived: () -> Void = {}
    func draw(_ scene: EngineScene, into target: MTLTexture, time: Double, budget: Double, _ commands: MTLCommandBuffer) -> FrameReport {
        let (w, h) = scene.pixels, sky = scene.skyKey, tags = scene.tagKey
        worldChanged = false
        // Setting the ground lights it again, so only for a new picture. None yet: keep the last.
        if let plate = scene.ground, let picture = plate.display, picture !== paved, let texture = picture.texture(engine.queue.device) {
            let area = plate.changed.flatMap { $0.since === paved ? $0.area : nil }
            paved = picture
            // The engine reads one texel per display pixel, at its middle. Its pixels count from (-4096, -4096), so a painted edge must not fall on a middle.
            func snap(_ x: CGFloat) -> CGFloat { ((x + 4096) * plate.pixelScale).rounded() / plate.pixelScale - 4096 }
            let corner = plate.projectedRect.origin
            world.ground = .init(texture: texture, origin: .init(x: snap(corner.x), y: snap(corner.y)), texelsPerUnit: plate.pixelScale)
            world.ground!.changed = area }
        // A refused picture keeps no key, so the next frame tries again.
        // Labels move with the camera, so then they are drawn at once. Everything else may arrive a frame later, drawn on a thread of its own.
        let inks = Unshared((sky: scene.drawSky, tags: scene.drawTags))
        self.sky.show(sky, width: w, height: h, scale: scene.scale, waits: world.blocks, changed: inkArrived) { inks.value.sky(&$0) }
        self.tags.show(tags, width: w, height: h, scale: scene.scale, waits: world.blocks || self.tags.key.map { $0.camera != tags.camera } ?? false, changed: inkArrived) { inks.value.tags(&$0) }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        self.sky.ink.composite(self.sky.front, in: full, into: target, commands, clearing: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1))
        let report = world.render(into: target, camera: scene.lens, time: time, budget: budget, commands: commands)
        self.tags.ink.composite(self.tags.front, in: full, into: target, commands)
        return report
    }
    /// The popover closed. Keep nothing that can be made again.
    func sleep() { sky.sleep(); tags.sleep(); paved = nil; world.ground = nil; world.sleep(); populated = false }

    /// Milliseconds one publication costs once everything has loaded: telling the feed, the people's steps since the last, the main thread, and the GPU. Nil: no target.
    func bench(_ scene: EngineScene, _ input: CityEngineFeed.Input?, time: Double? = nil) -> (feed: Double, life: Double, cpu: Double, gpu: Double, finished: Bool)? {
        let (w, h) = scene.pixels
        if benched == nil { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            (d.usage, d.storageMode) = ([.renderTarget, .shaderRead, .shaderWrite], .private); benched = engine.queue.device.makeTexture(descriptor: d) }
        guard let target = benched, let commands = engine.queue.makeCommandBuffer() else { return nil }
        let start = CACurrentMediaTime(); if let input { feeder.step(input) }
        let told = CACurrentMediaTime(); if input != nil { live(scene) }
        let lived = CACurrentMediaTime(); apply(feeder.take())
        let report = draw(scene, into: target, time: time ?? scene.frame.beat, budget: 6, commands)
        commands.commit()
        let drawn = CACurrentMediaTime()
        commands.waitUntilCompleted()
        return ((told - start) * 1000, (lived - told) * 1000, (drawn - lived) * 1000, (commands.gpuEndTime - commands.gpuStartTime) * 1000, !report.refining) }
    private var benched: MTLTexture?
    /// Work as the open popover does, where nothing on the main thread waits.
    var hurries: Bool { get { !world.blocks } set { world.blocks = !newValue } }
    /// Milliseconds a capture may spend per pass: enough to finish every tile.
    private static let unhurried = 10_000.0
    /// One finished picture, for captures.
    func image(_ scene: EngineScene, time: Double) -> CGImage? {
        let (w, h) = scene.pixels, device = engine.queue.device
        guard let picture = CityLayerImage(width: w, height: h, pool: .init()), let target = picture.texture(device), let commands = engine.queue.makeCommandBuffer() else { return nil }
        var report = draw(scene, into: target, time: time, budget: Self.unhurried, commands)
        commands.commit(); commands.waitUntilCompleted()
        // Bricks load in the background, so keep asking until nothing is on its way: a capture shows the finished surface, not a coarse one.
        let start = CACurrentMediaTime(), limit = start + 60
        // `--city-frame-log`: how unfinished the picture still looked on the way, against the final one.
        var marks = CommandLine.arguments.contains("--city-frame-log") ? [0.0, 50, 100, 200, 400, 800, 1600] : [], seen: [(ms: Double, pixels: Data)] = []
        func look() { let ms = (CACurrentMediaTime() - start) * 1000
            guard let due = marks.first, ms >= due else { return }
            marks.removeAll { $0 <= ms }
            if let data = picture.snapshot()?.dataProvider?.data as Data? { seen.append((ms, data)) } }
        look()
        while report.refining || report.dressing && CACurrentMediaTime() < start + 8 {
            guard CACurrentMediaTime() < limit, let more = engine.queue.makeCommandBuffer() else {
                FileHandle.standardError.write(Data("city engine: the picture was still loading after 60 s; no capture\n".utf8))
                return nil }
            Thread.sleep(forTimeInterval: 0.004)
            report = draw(scene, into: target, time: time, budget: Self.unhurried, more)
            more.commit(); more.waitUntilCompleted(); look() }
        if !seen.isEmpty, let last = picture.snapshot()?.dataProvider?.data as Data? {
            print(String(format: "engine: capture finished after %.0f ms;", (CACurrentMediaTime() - start) * 1000), seen.map { shot in
                let far = stride(from: 0, to: last.count, by: 4).count { i in (0..<3).contains { abs(Int(shot.pixels[i + $0]) - Int(last[i + $0])) > 40 } }
                return String(format: "at %.0f ms %.1f%% of pixels still wrong", shot.ms, Double(far) * 400 / Double(last.count)) }.joined(separator: ", ")) }
        if CommandLine.arguments.contains("--city-frame-log") { print("engine people:", feeder.life.census); print("engine ground:", feeder.life.opening); print("engine crowd:", (world as? EngineRenderer)?.crowdCensus ?? "none"); print("engine clicks:", (world as? EngineRenderer)?.pickCheck(camera: scene.lens) ?? "none") }
        return picture.snapshot()
    }
}
/// What the scene asks of whichever view shows it.
@MainActor private protocol CitySurface: AnyObject {
    func follow(_ camera: CityCamera)
    func advance(_ next: CityScenePublication, selection: UUID, refresh: SnapshotRefreshState?) -> Bool
    /// What is painted at a point on screen, and the id of the thing it belongs to.
    func pick(_ location: CGPoint, in view: CityCamera) -> (target: CityHitTarget, id: String)?
    /// The spot in the world that is painted there.
    func ground(at location: CGPoint, in view: CityCamera) -> CGPoint?
}
private struct EngineCity: NSViewRepresentable {
    let scene: EngineScene, feeder: EngineFeeder, boundary: Date?, live: Bool, gliding: Bool, cadence: TimeInterval, rig: CitySurfaceRig, pulse: (Bool, FrameTime) -> Void
    let runsHidden: Bool
    /// A Metal layer that draws when something changed and otherwise stands still.
    final class Surface: NSView, CitySurface {
        private let metal = CAMetalLayer()
        private var stage: EngineStage?, link: CADisplayLink?, pulse: ((Bool, FrameTime) -> Void)?, scene: EngineScene?
        private weak var rig: CitySurfaceRig?
        private var boundary: Date?, feeder: EngineFeeder?
        private var period: TimeInterval = 1, due: CFTimeInterval = 0, tracking: CityCamera?
        private var live = false, dirty = false, gliding = false, moving: CFTimeInterval = 0, inFlight = 0
        private var runsHidden = false
        private let log = CommandLine.arguments.contains("--city-frame-log") ? EngineLog() : nil
        private var opened: CFTimeInterval = 0
        /// Until the first picture is finished it is drawn out of sight: whatever was on screen stays, and an empty view fades in.
        private var revealed = false, blank = true, backstage: MTLTexture?
        private static let patience: CFTimeInterval = 2
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var wantsUpdateLayer: Bool { true }
        override func makeBackingLayer() -> CALayer { metal }
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            metal.pixelFormat = .bgra8Unorm
            metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metal.isOpaque = true
            // One on screen, two on their way. With fewer, asking for the next one blocks the main thread.
            metal.maximumDrawableCount = 3
            metal.magnificationFilter = .nearest
            metal.opacity = 0
            Task { [weak self] in
                guard let engine = await CityEngine.ready, let self else { return }
                self.metal.device = engine.queue.device
                self.stage = EngineStage(engine); self.stage?.world.blocks = false; self.stage?.world.opening = !self.revealed
                self.stage?.inkArrived = { [weak self] in self?.touch() }
                self.log?.mark("shaders and stage", since: self.opened)
                if let stage = self.stage { self.feeder?.populate(stage.world) }
                self.touch()
            }
        }
        required init?(coder: NSCoder) { nil }
        // Scale and size come from the view, whichever display it is on. The scene is drawn for them before it is shown.
        private func resize() {
            let scale = (feeder?.figures == true ? scene?.scale : nil) ?? window?.backingScaleFactor ?? 2
            let size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
            guard size.width > 0, size.height > 0, metal.drawableSize != size || metal.contentsScale != scale else { return }
            metal.contentsScale = scale
            metal.drawableSize = size
            touch()
        }
        override func layout() { super.layout(); resize() }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resize() }
        func update(_ city: EngineCity) {
            boundary = city.boundary
            if feeder !== city.feeder { feeder?.life.hide(); feeder = city.feeder; if let stage { city.feeder.populate(stage.world) } }
            (scene, pulse, period, gliding) = (city.scene, city.live ? city.pulse : nil, city.cadence, city.gliding)
            rig = city.rig; rig?.surface = self
            if city.feeder.figures, metal.contentsScale != city.scene.scale { resize() }
            let changed = runsHidden != city.runsHidden
            runsHidden = city.runsHidden
            if live != city.live { live = city.live; live ? wake() : rest() }
            if !live, changed || runsHidden { runsHidden ? city.feeder.life.show() : city.feeder.life.hide() }
            touch()
        }
        private func wake() {
            guard link == nil else { return }
            (opened, revealed) = (CACurrentMediaTime(), false); stage?.world.opening = true
            let display = displayLink(target: self, selector: #selector(refresh(_:)))
            display.add(to: .main, forMode: .common)
            (link, due) = (display, 0)
            feeder?.life.show()
        }
        /// Closed: no link, no buffers, no work. The layer keeps the last picture, so opening again starts from it.
        private func rest() { link?.invalidate(); link = nil; tracking = nil; backstage = nil; feeder?.life.hide(); stage?.sleep(); feeder?.restart() }
        func stop() { rest(); pulse = nil; scene = nil; live = false }
        private func touch() { dirty = true }
        func follow(_ camera: CityCamera) { tracking = camera; touch() }
        func pick(_ location: CGPoint, in view: CityCamera) -> (target: CityHitTarget, id: String)? {
            guard var scene, let stage else { return nil }
            scene.camera = view
            // People first, from where they can be told apart; further out a click means the building behind them.
            if scene.closeUp != nil, let hit = (stage.world as? EngineRenderer)?.pickCrowd(location, camera: scene.lens), let who = feeder?.person(hit.row, hit.generation, at: hit.position) { return (who, "resident.\(hit.row).\(hit.generation)") }
            // The same car keeps its tag, so that names it for as long as a bubble follows it.
            return stage.world.query.pick(location, camera: scene.lens).flatMap { hit in
                feeder?.touch(hit.tag, at: hit.position)
                return feeder?.target(hit.tag).map { ($0, String(hit.tag)) } }
        }
        private(set) var picture = GodPicture()
        /// Draw just the live world, not SwiftUI, to a private target only on request.
        func photograph(_ receive: @escaping @MainActor @Sendable (CGImage?) -> Void) {
            guard live, revealed, !settingUp, let stage, var scene else { receive(nil); return }
            scene.camera = rig?.target ?? tracking ?? scene.camera
            (scene.viewport, scene.scale) = (bounds.size, metal.contentsScale)
            let (w, h) = scene.pixels
            guard let image = CityLayerImage(width: w, height: h, pool: .init()),
                  let target = image.texture(stage.engine.queue.device),
                  let commands = stage.engine.queue.makeCommandBuffer() else { receive(nil); return }
            _ = stage.draw(scene, into: target, time: CACurrentMediaTime(), budget: 6, commands)
            commands.addCompletedHandler { done in
                let photo = done.status == .completed ? image.snapshot() : nil
                Task { @MainActor in receive(photo) }
            }
            commands.commit()
        }
        func painted(at location: CGPoint, land: Land) -> Spot? {
            guard let stage else { return nil }
            return picture.spot(location, query: stage.world.query, land: land) { feeder?.giants?.pick($0) }
        }
        func visitPicture(_ visit: (Int, CrowdBody, SIMD3<Float>) -> Void) {
            (stage?.world as? EngineRenderer)?.crowd.visitPicture(at: picture.time, visit)
        }
        func ground(at location: CGPoint, in view: CityCamera) -> CGPoint? {
            guard var scene, let stage else { return nil }
            scene.camera = view
            return stage.world.query.pick(location, camera: scene.lens).map { CGPoint(x: CGFloat($0.position.x), y: CGFloat($0.position.y)) } }
        func advance(_ next: CityScenePublication, selection: UUID, refresh: SnapshotRefreshState?) -> Bool {
            guard let old = scene, old.scape.observationID == selection, refresh == nil || refresh == old.refresh, old.tip == nil,
                  boundary == next.nextWorldBoundary, old.frame.roadCondition?.id == next.frame.roadCondition?.id else { return false }
            scene!.step(to: next)
            touch()
            return true
        }
        @objc private func refresh(_ link: CADisplayLink) {
            // Fully covered by other windows, or on another desktop: nothing to show, so nothing to do.
            guard window?.occlusionState.contains(.visible) == true else { moving = 0; if !runsHidden { feeder?.life.hide() }; if link.preferredFrameRateRange.preferred != 1 { link.preferredFrameRateRange = .init(minimum: 1, maximum: 2, preferred: 1) }; return }
            feeder?.life.show()
            let tick = link.targetTimestamp, publish = tick + 0.0005 >= due
            if publish { due += period; if due <= tick { due = tick + period } }
            let begun = CACurrentMediaTime(), worked = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            pulse?(publish, FrameTime(target: tick, mediaNow: begun, wallNow: .now))
            var costs = EngineLog.Costs(); costs.pulse = (CACurrentMediaTime() - begun) * 1000
            draw(tick, &costs)
            costs.busy = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - worked) / 1e6; log?.frame(costs, late: last > 0 ? (begun - last) * 1000 : 0); last = begun
            // Between simulation steps nothing here moves by itself, so the link slows down to them.
            let quick = !revealed && stage != nil || gliding || tracking != nil || tick < moving || rig?.isBusy == true, rate = quick ? 60 : Float(max(1, 1 / period))
            if link.preferredFrameRateRange.preferred != rate { link.preferredFrameRateRange = .init(minimum: min(rate, 30), maximum: quick ? 120 : rate, preferred: rate) }
        }
        private var last: CFTimeInterval = 0, settingUp = false
        /// Same size as the layer, never shown.
        private func hidden(_ engine: CityEngine) -> MTLTexture? { let size = metal.drawableSize, w = Int(size.width), h = Int(size.height)
            if let backstage, backstage.width == w, backstage.height == h { return backstage }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: metal.pixelFormat, width: max(1, w), height: max(1, h), mipmapped: false)
            (d.usage, d.storageMode) = ([.renderTarget, .shaderRead], .private); backstage = engine.queue.device.makeTexture(descriptor: d); return backstage }
        private func reveal() { revealed = true; backstage = nil; stage?.world.opening = false
            guard blank else { return }
            blank = false; metal.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity"); (fade.fromValue, fade.toValue, fade.duration) = (0, 1, 0.15); metal.add(fade, forKey: "reveal") }
        private func draw(_ tick: CFTimeInterval, _ costs: inout EngineLog.Costs) {
            guard live, var scene, let stage, inFlight < 2, bounds.width > 0 else { return }
            scene.camera = rig?.target ?? tracking ?? scene.camera
            (scene.viewport, scene.scale) = (bounds.size, metal.contentsScale)
            feeder?.life.look(at: scene.closeUp)
            tracking = nil
            guard !settingUp else { return }
            let changes = feeder?.take() ?? []
            // The whole city at once: thousands of models, unpacked before the main thread puts them in place.
            if !stage.populated, !changes.isEmpty { settingUp = true; log?.mark("city described", since: opened)
                let world = Unshared(stage.world), session = opened
                Task.detached(priority: .userInitiated) { [weak self] in
                    world.value.prepare(changes, all: true)
                    await MainActor.run { guard let self else { return }
                        self.settingUp = false
                        // Closed meanwhile: the next opening starts afresh.
                        guard self.live, self.opened == session else { return }
                        self.log?.mark("models unpacked", since: session); self.log?.count(changes); stage.apply(changes); self.log?.mark("placed", since: session); self.touch() } }
                return }
            if !changes.isEmpty { log?.count(changes); let begun = CACurrentMediaTime()
                stage.apply(changes); dirty = true
                costs.apply = (CACurrentMediaTime() - begun) * 1000; costs.changes = changes.count }
            if feeder?.figures == true, stage.lay(feeder?.veil) { dirty = true }
            guard dirty && stage.isStale(scene) || tick < moving else { dirty = false; return }
            let asked = CACurrentMediaTime(), drawable = revealed ? metal.nextDrawable() : nil
            costs.drawable = (CACurrentMediaTime() - asked) * 1000
            guard let target = revealed ? drawable?.texture : hidden(stage.engine), let commands = stage.engine.queue.makeCommandBuffer() else { return }
            let start = CACurrentMediaTime(), report = stage.draw(scene, into: target, time: tick, budget: revealed ? 6 : 120, commands)
            // Coarse tiles are on screen: come back next refresh and finish them.
            dirty = report.refining
            // Finished, so the next frame is the first one shown. If something never finishes, show what there is.
            if !revealed, stage.populated { log?.mark(String(format: "frame %.1f%% unfinished", report.unfinished * 100), since: opened) }
            if !revealed, stage.populated, report.unfinished < 0.005 && stage.isInked || start - opened > Self.patience { log?.opening(since: opened, unfinished: report.unfinished); reveal(); moving = tick + 0.05 }
            // Movers glide to their next place by themselves, so they need display rate until they are there.
            if report.refining || report.moving { moving = tick + 0.05 }
            if let drawable {
                if feeder?.figures == true {
                    let lens = scene.lens
                    drawable.addPresentedHandler { [weak self] _ in
                        Task { @MainActor in self?.picture.presented(lens, at: tick) }
                    }
                }
                commands.present(drawable)
            }
            inFlight += 1
            let cpu = (CACurrentMediaTime() - start) * 1000
            (costs.draw, costs.world, costs.phases) = (cpu, report.cpuMilliseconds, report.phases)
            commands.addCompletedHandler { [weak self] done in
                let gpu = (done.gpuEndTime - done.gpuStartTime) * 1000
                Task { @MainActor in guard let self else { return }; self.inFlight -= 1; self.log?.add(cpu: cpu, gpu: gpu, self.stage) } }
            commands.commit()
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.update(self) }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }
}
/// `--city-frame-log`: every five seconds, how many frames were drawn and what they cost, and what the process used meanwhile.
@MainActor private final class EngineLog {
    private var cpu: [Double] = [], gpu: [Double] = [], timer: Timer?, last = EngineLog.used(), at = CACurrentMediaTime()
    private weak var stage: EngineStage?
    init() { timer = .scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.report() } } }
    private var kinds: [String: Int] = [:], steps = 0
    /// Milliseconds one turn of the display link spent on the main thread, by part. `busy`: what of it the thread was running; the rest it waited for a lock, a page or a core.
    struct Costs { var busy = 0.0, pulse = 0.0, apply = 0.0, drawable = 0.0, draw = 0.0, world = 0.0, changes = 0, phases: [(name: String, ms: Double, busy: Double)] = []; var total: Double { pulse + apply + drawable + draw } }
    private var worst: [(cost: Costs, late: Double, at: Double)] = [], defined = 0
    private let born = CACurrentMediaTime()
    func frame(_ c: Costs, late: Double) { worst.append((c, late, CACurrentMediaTime() - born)); worst.sort { $0.cost.total > $1.cost.total }; if worst.count > 3 { worst.removeLast() }
        if c.total > 12 || c.changes >= 60 { print("engine: turn", line(c, late: late, at: CACurrentMediaTime() - born)) } }
    private func line(_ c: Costs, late: Double, at: Double) -> String {
        String(format: "%.1f ms (%.1f busy) at %.1f s: publish %.1f, apply %.1f (%d changes), drawable %.1f, draw %.1f of which world %.1f (%@); %.0f ms after the one before",
               c.total, c.busy, at, c.pulse, c.apply, c.changes, c.drawable, c.draw, c.world, c.phases.filter { $0.ms > 1 }.map { String(format: $0.ms > $0.busy + 1 ? "%@ %.1f of which busy %.1f" : "%@ %.1f", $0.name, $0.ms, $0.busy) }.joined(separator: ", "), late) }
    /// Steps that held at least one change of a kind: a sky or a lamp list in every step relights far more than a walker does.
    func count(_ changes: [SceneChange]) { steps += 1
        for kind in Set(changes.map { change in switch change {
            case .define: "define"; case .put: "put"; case .move: "move"; case .remove: "remove"; case .edit: "edit"
            case .lights: "lights"; case .sky: "sky"; case .plumes: "plumes"; case .terrain: "terrain"; case .patch: "patch" } }) { kinds[kind, default: 0] += 1 } }
    /// Milliseconds from going live to the first picture that holds the world, and to one with nothing left to load.
    func opening(since start: CFTimeInterval, unfinished: Float) { mark("finished picture", since: start)
        print(String(format: "engine: first picture after %.0f ms, %.2f%% of it unfinished;", (CACurrentMediaTime() - start) * 1000, unfinished * 100), marks.joined(separator: ", ")); fflush(stdout); marks = [] }
    private var marks: [String] = []
    /// How far an opening has come.
    func mark(_ name: String, since start: CFTimeInterval) { if start > 0 { marks.append(String(format: "%@ %.0f ms", name, (CACurrentMediaTime() - start) * 1000)) } }
    func add(cpu: Double, gpu: Double, _ stage: EngineStage?) { self.cpu.append(cpu); self.gpu.append(gpu); self.stage = stage }
    private static func used() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
    private func report() {
        let now = CACurrentMediaTime(), used = Self.used(), redraws: (sky: Int, tags: Int) = stage?.redraws ?? (0, 0)
        func mid(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        print(String(format: "engine: %d frames, cpu p50 %.2f max %.2f ms, gpu p50 %.2f max %.2f ms, sky %d tags %d redraws, process %.1f%% of a core",
                     cpu.count, mid(cpu), cpu.max() ?? 0, mid(gpu), gpu.max() ?? 0, redraws.sky, redraws.tags, (used - last) / (now - at) * 100))
        print("engine: of \(steps) steps, with", kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        for w in worst { print("engine: worst turn", line(w.cost, late: w.late, at: w.at)) }
        if let passes = EngineStage.passes, !passes.isEmpty { print("engine: gpu per frame:", passes) }
        fflush(stdout)
        steps = 0; kinds.removeAll(); cpu.removeAll(); gpu.removeAll(); (last, at) = (used, now)
    }
}
/// The part of the gesture state a surface needs, without knowing the scene's own types.
@MainActor private class CitySurfaceRig {
    weak var surface: (any CitySurface)?
    var target: CityCamera?
    var isBusy: Bool { target != nil }
}

/// A body keeps its place in the crowd for physics, commands and saves. Its visible parts
/// are city instances instead of a second, atlas-sized rendition. Only the hit and sound
/// mailboxes leave the simulation lane.
final class CityGiantArt: GiantArt, @unchecked Sendable {
    typealias Point = SIMD3<Float>
    typealias Sound = (CitySoundscape.EventKind, CGPoint)
    private struct Selection { let seat: Usher.Seat, instance: Instance, boxes: [VoxelEngine.Box] }
    private struct Mail { var hits: [UInt32: Spot] = [:], selection: [Selection] = [], sounds: [Sound] = [], last = 0.0 }
    private var selection: [Selection] = []
    private let mail = OSAllocatedUnfairLock(uncheckedState: Mail())
    private struct Part { var id: InstanceID, instance: Instance }
    private var models: [String: (outline: Bool, boxes: [VoxelEngine.Box])] = [:], parts: [BodyID: [Part]] = [:], visible = Set<BodyID>()
    private var hits: [UInt32: Spot] = [:], lights: [Light] = [], beams: [Plume] = []
    private var ambient: [Light] = [], weather: [Plume] = [], lit = false, beaming = false
    private weak var owner: Realm?
    func hideCostumes(_ rows: UnsafeMutableBufferPointer<CrowdBody>, _ n: Int) {
        for id in parts.keys { let i = Int(id.index)
            if i < n, rows[i].generation == UInt8(truncatingIfNeeded: id.generation) { rows[i].generation = 0 }
        }
    }
    func pick(_ tag: UInt32) -> Spot? { mail.withLockUnchecked { $0.hits[tag] } }
    func inside(_ contains: (Point) -> Bool) -> [Usher.Seat] {
        let snapshot = mail.withLockUnchecked { $0.selection }
        var seats: [Usher.Seat] = []
        // Parts of one body are contiguous; stop at the first box in the loop.
        for part in snapshot where seats.last != part.seat {
            let x = part.instance
            for box in part.boxes {
                let middle = (box.low + box.high) * (0.5 / Float(CityScale.groundTexelsPerWorldUnit))
                if contains(x.position + CityVoxelStack.rotated(middle, angle: Int(x.yaw))) {
                    seats.append(part.seat); break
                }
            }
        }
        return seats
    }
    func sound(at p: SIMD2<Float>, roar: Bool) {
        record(at: p, roar ? .roar : .kaijuStep)
    }
    private func record(at p: SIMD2<Float>, _ kind: CitySoundscape.EventKind) {
        let now = CACurrentMediaTime(), at = IsoProjection.project(CGFloat(p.x), CGFloat(p.y))
        mail.withLockUnchecked { m in
            if now - m.last > 0.25 { m.sounds.removeAll(keepingCapacity: true) }
            if m.sounds.count < 16 { m.sounds.append((kind, at)) }; m.last = now
        }
    }
    func sounds() -> [Sound] { mail.withLockUnchecked { m in
        defer { m.sounds.removeAll() }; return CACurrentMediaTime() - m.last < 0.25 ? m.sounds : []
    } }
    static func kaiju(_ p: GiantPose) -> KaijuRig {
        let step = Double(p.walked / GiantPose.stride), walk = p.moving && !p.asleep
        let age = p.chargeAge ?? 0, pulse = CityWorldDirector.torrent(age / WorldClock.dt, charging: age < GiantPose.windup)
        var k = CityWorldDirector.KaijuPose.travelling(at: .zero, heading: -1, step: step, cycle: CGFloat(GiantPose.stride), walking: walk,
                                                       height: 0, recoil: 0, still: p.asleep, time: p.time, breath: 5.2)
        k.roar = p.roaring ? 1 : 0; k.travelYaw = CGFloat(p.yaw)
        if !p.asleep { k.dorsalCharge = CitySkyOmens.phi(log1p(Double(p.warmth) * 2)) }
        if !p.asleep, let target = p.target { let q = target - p.body.place
            k.target = CGPoint(x: CGFloat(q.x), y: CGFloat(q.y)); k.targetZ = CGFloat(q.z)
            k.dorsalCharge = max(k.dorsalCharge, pulse.charge); k.skyBeam = pulse.beam
        }
        return KaijuRig(k, still: p.asleep, night: p.night ? 1 : 0)
    }
    func mouth(_ p: GiantPose) -> Point { p.body.place + Self.kaiju(p).mouth }
    func foot(_ p: GiantPose, near: Bool) -> (SIMD2<Float>, Float) {
        let q = Self.kaiju(p).footContact(near: near), a = p.body.place
        return (SIMD2(a.x, a.y) + SIMD2(Float(q.x), Float(q.y)), CityScale.footRadius)
    }
    func draw(_ p: GiantPose, in r: Realm) {
        if owner !== r { parts.removeAll(); models.removeAll(); owner = r; ambient = []; weather = [] }
        let b = p.body, id = b.id, base = b.place, dead = b.isDead
        let tag = UInt32(0x8000_0000) | UInt32(truncatingIfNeeded: id.index) << 9 | UInt32(truncatingIfNeeded: id.generation) << 1 & 510
        let seat = Usher.Seat(row: Int(id.index), generation: UInt8(truncatingIfNeeded: id.generation))
        hits[tag] = Spot(ground: [base.x, base.y], seat: seat, height: base.z)
        visible.insert(id)
        var pieces = parts.removeValue(forKey: id) ?? [], slot = 0
        if p.species == "golem", p.moving, pieces.count == 3, let leg = pieces.last,
           leg.instance.model.hasSuffix(".0"), Int(p.walked / GiantPose.stride * 4).isMultiple(of: 2) {
            record(at: [base.x, base.y], .golem)
        }
        let remains = dead ? min(4, max(1, Int(ceil(p.meat * 4)))) : 4
        let rest = dead ? Float(0.28) : p.asleep && p.species != "golem" ? 0.72 : 1
        func place(_ q: Point) -> Point { base + q * SIMD3(1, 1, rest) }
        func emit(_ key: String, _ stack: () -> CityVoxelStack, _ yaw: Int, _ size: CGFloat, _ at: Point, _ opacity: Float) {
            let name = "realm.giant." + key + (dead ? ".fallen.\(remains)" : rest < 1 ? ".sleep" : "")
            if models[name] == nil {
                let model = stack(); var boxes = model.engineBoxes()
                if rest < 1 {
                    if remains < 4 { let top = (boxes.lazy.map(\.high.z).max() ?? 0) * Float(remains) / 4; boxes.removeAll { $0.low.z > top } }
                    for i in boxes.indices { boxes[i].low.z *= rest; boxes[i].high.z *= rest; boxes[i].emission = 0 }
                }
                // The city supplies coordinates in the sculptor's grid. Convert once, not on
                // the instance: one engine cell is always one world texel, including at zoom.
                let pitch = Float(size)
                for i in boxes.indices { boxes[i].low *= pitch; boxes[i].high *= pitch }
                models[name] = (model.drawsOutline, boxes)
                r.news.scene.append(.define(name, boxes))
            }
            var x = Instance(model: name, position: place(at), yaw: UInt8(yaw & 15))
            let model = models[name]!
            x.tag = tag; x.solid = false; x.opacity = opacity; x.outline = model.outline
            if opacity > 0 { selection.append(Selection(seat: seat, instance: x, boxes: model.boxes)) }
            x.castsShadow = opacity == 1 && !key.hasPrefix("saucer.lights") && p.species != "deepOne" && p.species != "kraken"
            if slot == pieces.count { let number = r.instance(); pieces.append(Part(id: number, instance: x)); r.news.scene.append(.put(number, x)) }
            else if pieces[slot].instance != x { let last = pieces[slot]
                if last.instance.model == name && last.instance.scale == x.scale && last.instance.opacity == opacity {
                    r.news.scene.append(.move(last.id, to: x.position, yaw: x.yaw, duration: 1 / 30))
                } else { r.news.scene.append(.put(last.id, x)) }
                pieces[slot].instance = x
            }; slot += 1
        }
        func shine(_ l: CityPixelLight, _ size: Float) {
            guard !p.asleep else { return }; var lamp = CityEngineFeed.light(l)
            lamp.position = place(lamp.position * size); lamp.radius *= size; lights.append(lamp)
        }
        func beam(_ start: Point, _ end: Point, _ radius: SIMD2<Float>, _ power: Float, _ color: UInt32) {
            beams.append(Plume(id: 0x4749_414E_0000_0000 | UInt64(tag), kind: .glow, base: place(start), reach: place(end) - place(start), radius: radius, strength: power, rate: 0, color: color))
        }
        let floor = p.carrying ? r.people.footing(near: SIMD2(base.x, base.y))?.z ?? 0 : 0
        Self.assemble(p, floor: floor, emit: emit, shine: shine, beam: beam)
        while pieces.count > slot { r.news.scene.append(.remove(pieces.removeLast().id)) }; parts[id] = pieces
    }
    static func portrait(_ species: String) -> [VoxelEngine.Box] {
        var boxes: [VoxelEngine.Box] = []
        assemble(.portrait(species), floor: 0, emit: { _, stack, yaw, scale, at, _ in
            let d = at * Float(CityScale.groundTexelsPerWorldUnit)
            for var box in stack().engineBoxes() {
                let center = CityVoxelStack.rotated((box.low + box.high) * 0.5, angle: yaw) * Float(scale) + d
                let size = (box.high - box.low) * (Float(scale) * 0.5), axis = abs(CityVoxelStack.directions[yaw & 15])
                let extent = Point(axis.x * size.x + axis.y * size.y, axis.y * size.x + axis.x * size.y, size.z)
                box.low = center - extent; box.high = center + extent; boxes.append(box)
            }
        }, shine: { _, _ in }, beam: { _, _, _, _, _ in })
        return boxes
    }
    private static func assemble(_ p: GiantPose, floor: Float,
                                 emit: (String, () -> CityVoxelStack, Int, CGFloat, Point, Float) -> Void,
                                 shine: (CityPixelLight, Float) -> Void,
                                 beam: (Point, Point, SIMD2<Float>, Float, UInt32) -> Void) {
        func show(_ key: String, _ stack: @autoclosure @escaping () -> CityVoxelStack, _ yaw: Int, _ size: CGFloat, _ at: Point = .zero, opacity: Float = 1) {
            emit(key, stack, yaw, size, at, opacity)
        }
        func actor(_ key: String, _ m: ActorModel, _ q: Point = .zero) { show(key, m.stack, m.angle, m.scale, q) }
        func light(_ l: CityPixelLight, size: Float = 1) { shine(l, size) }
        let b = p.body, base = b.place
        let clock = p.asleep ? 0 : p.time, yaw = CityVoxelStack.angleStep(heading: CGFloat(p.yaw))
        typealias Sea = CityVoxelEldritch
        switch p.species {
        case "kaiju":
            let rig = Self.kaiju(p); rig.forEachPart { actor($0, $1, $2) }; rig.lights { light($0) }
            if rig.beam > 0 { beam(rig.mouth, rig.beamTip, [0.5, 1.2], min(1, Float(rig.beam) * 1.25), 0x17D4FF) }
        case "golem":
            let phase = Int(p.walked / GiantPose.stride * 4) & 3
            let titan = CityVoxelTitan(wake: p.asleep ? 0 : 1, load: Double(b.health), winking: false, beat: clock, reduceMotion: p.asleep,
                                       yaw: (yaw + 12) & 15, gait: p.moving && !p.asleep ? .stride : .rest, step: [1, 0, -1, 0][phase], braced: b.posture == .striking)
            actor(titan.body.key, titan.body.model)
            if let legs = titan.legs { actor(legs.far.key, legs.far.model); actor(legs.near.key, legs.near.model) }
            for l in titan.lights { light(l, size: Float(CityVoxelTitan.scale)) }
        case "saucer":
            typealias Ship = CityVoxelAerial
            let frame = Ship.ufoFrame(at: clock, reduceMotion: p.asleep), size = Ship.ufoScale
            let pivot: Point = [0, 0, -Float(Ship.ufoWorld(Ship.ufoKeel))]
            show("saucer.hull", Ship.ufoHull(), 0, size, pivot)
            show("saucer.lights.\(frame)", Ship.ufoBeacons(frame: frame), 0, size, pivot)
            show("saucer.glass", Ship.ufoCanopy(), 0, size, pivot, opacity: p.night ? 0.84 : 0.7)
            light(Ship.ufoBeaconLight(at: pivot, frame: frame))
            if p.carrying && !p.asleep {
                let z = floor + 0.04 - base.z, t = Motion.cycle(clock * 0.28, period: 1), a = clock * 2.7
                beam(.zero, [0, 0, z], SIMD2(0.55, 1) * Float(Ship.beamRadius), 0.5, 0x65FFCF)
                show("ufo.tractor.crystal", CityRenderer.tractorCrystal(), CityVoxelStack.angleStep(heading: a), CityScale.tractorCrystalScale,
                     [Float(cos(a) * 0.65), Float(sin(a) * 0.65), z * Float(1 - t)], opacity: Float(min(1, t * 12, (1 - t) * 12))) }
        case "deepOne", "kraken":
            let beat = Int(clock * 1.3) & 3, deep = p.species == "deepOne"
            if deep { let z = Float(Sea.cthulhuBaseZ), u = Float(CityScale.world(1) * Sea.cthulhuScale)
                actor(Sea.cthulhuKey(beat, stirring: false), Sea.cthulhuModel(beat), [0, 0, z])
                light(.world([10 * u, -2 * u, z + 48 * u], 0x9FFFE0, 12 * u, 2.6))
            }
            for i in 0..<6 { let v = i % 3, wave = (beat + i) & 3, a = Float(i) * .pi / 3 + p.yaw
                let q = Point(cos(a), sin(a), 0) * (deep ? 12 : 2) + Point(0, 0, Float(Sea.abyssBaseZ))
                let m = Sea.rimTentacleModel(variant: v, beat: wave)
                show(Sea.cthulhuTentacleKey(variant: v, beat: wave), m.stack, CityVoxelStack.angleStep(heading: CGFloat(a)), m.scale, q)
                light(.world([q.x, q.y, 1.1], 0x53BDA7, 2.1, 0.32))
            }
        case "yellowKing":
            let beat = Int(clock * 1.7) & 3
            actor(Sea.yellowKingKey(beat: beat), Sea.yellowKingModel(beat)); light(.world([0, 0, 0.19], 0xFFE385, 2.7, 0.86))
        case "wyrm", "greatWyrm":
            let dragon = CityFantasyFrame.Dragon(x: 0, y: 0, z: 0, heading: CGFloat(p.yaw), wing: Motion.cycle(clock * 0.85, period: 1), opacity: 1).pose(still: p.asleep)
            show(CityVoxelFantasy.dragonKey(wing: dragon.phase), CityVoxelFantasy.dragon(wing: dragon.phase), dragon.angle, CityVoxelFantasy.dragonScale)
        default: preconditionFailure("No city rig for \(p.species)")
        }
    }
    func finish(_ r: Realm, whole: Bool) {
        for id in parts.keys where !visible.contains(id) { for part in parts.removeValue(forKey: id) ?? [] { r.news.scene.append(.remove(part.id)) } }
        if let a = r.news.lights { ambient = a }; if let a = r.news.plumes { weather = a }
        if lit || !lights.isEmpty { r.news.lights = ambient + lights }; if beaming || !beams.isEmpty { r.news.plumes = weather + beams }
        lit = !lights.isEmpty; beaming = !beams.isEmpty; lights.removeAll(keepingCapacity: true); beams.removeAll(keepingCapacity: true)
        mail.withLockUnchecked { swap(&$0.hits, &hits); swap(&$0.selection, &selection) }
        selection.removeAll(keepingCapacity: true); hits.removeAll(keepingCapacity: true); visible.removeAll(keepingCapacity: true)
    }
}

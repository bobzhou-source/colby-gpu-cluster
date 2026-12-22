import Foundation
import os
import simd
import VoxelEngine

/// The land people live on: its bounds and points known to be on a street. Everywhere reachable from those is walkable.
public struct SimGround: Sendable, Equatable {
    public var low, high: SIMD2<Float>, streets: [SIMD3<Float>], seed: UInt64
    public init(low: SIMD2<Float>, high: SIMD2<Float>, streets: [SIMD3<Float>], seed: UInt64 = 1) { (self.low, self.high, self.streets, self.seed) = (low, high, streets, seed) }
}

/// Runs the simulation beside the app, thirty steps a second while the city is on screen and none while it is not.
///
/// It also keeps the one list of scene changes. The app posts to it, the simulation's own edits join it, and it has two
/// readers, the drawn world and the solid one. Both see every change once and in the same order, so they cannot drift apart.
///
/// Every method may be called from any thread and returns at once: only the step itself takes time, and it has its own queue.
public final class SimDriver: @unchecked Sendable { // `inbox` is behind its lock; everything marked so belongs to `queue`
    public static let dt = 1.0 / 30
    /// Rows the crowd may use.
    public static let capacity = 24_000
    public struct Hooks: Sendable {
        /// The clock frames are drawn by.
        public var now: @Sendable () -> Double
        /// Seconds that go on while the Mac sleeps, for how long nobody looked.
        public var calendar: @Sendable () -> Double
        /// A finished step: show it from `time` on, blended over `duration` seconds; zero is a cut. On the simulation's queue.
        public var show: @Sendable (_ world: any Simulation, _ time: Double, _ duration: Double) -> Void
        public var make: @Sendable (any Solids, SimGround) -> any Simulation = { CrowdWorld(solids: $0, low: $1.low, high: $1.high, streets: $1.streets, seed: $1.seed, capacity: capacity, threads: 2) }
        public init(now: @escaping @Sendable () -> Double, calendar: @escaping @Sendable () -> Double = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) * 1e-9 },
                    show: @escaping @Sendable (any Simulation, Double, Double) -> Void) { (self.now, self.calendar, self.show) = (now, calendar, show) }
    }
    /// What the last second or so cost, in milliseconds.
    public struct Report: Sendable { public var steps = 0, dropped = 0, worst = 0.0, total = 0.0, built = 0.0, bytes = 0, solidBytes = 0, population = 0 }

    private struct Inbox { var solid: [SceneChange] = [], drawn: [SceneChange] = [], alive: Set<InstanceID> = [], marked: Set<InstanceID> = []
        var truth: Truth?, cues: [Cue] = [], ground: SimGround?, focus: (low: SIMD2<Float>, high: SIMD2<Float>)?, visible = false, left: Double?, report = Report() }
    private let inbox = OSAllocatedUnfairLock(uncheckedState: Inbox()), queue = DispatchQueue(label: "world.sim", qos: .userInitiated), hooks: Hooks, automatic: Bool, burst: Int

    // Only on `queue`.
    private let solids: SolidWorld
    private var world: (any Simulation)?, ground: SimGround?, truth = Truth(), timer: DispatchSourceTimer?, due = 0.0, cut = true, beats = 0, steps = 0

    /// `automatic` keeps time by itself. Otherwise time passes in `catchUp`, for captures.
    public convenience init(_ hooks: Hooks, automatic: Bool = true) { self.init(hooks, solids: SolidWorld(), automatic: automatic, burst: automatic ? 2 : 100_000) }
    /// `burst`: steps one beat may take before the rest is dropped.
    init(_ hooks: Hooks, solids: SolidWorld, automatic: Bool, burst: Int = 2) { (self.hooks, self.solids, self.automatic, self.burst) = (hooks, solids, automatic, burst) }
    deinit { timer?.cancel() }

    // MARK: The scene

    /// Scene changes from the app, for both readers. `whole`: this is everything there is, from a source that has forgotten what it sent before.
    public func post(_ changes: [SceneChange], whole: Bool = false) { inbox.withLockUnchecked { b in
        var before: [SceneChange] = []
        if whole {
            var named = Set<InstanceID>(); for case let .put(id, _) in changes { named.insert(id) }
            before = b.alive.subtracting(named).sorted().map { .remove($0) } + b.marked.intersection(named).sorted().map { .edit($0, .restore(fraction: 1)) }
            b.alive = []; b.marked = [] }
        for c in changes { switch c {
            case let .put(id, _): b.alive.insert(id)
            case let .remove(id): b.alive.remove(id); b.marked.remove(id)
            case let .edit(id, _): b.marked.insert(id)
            default: break } }
        b.drawn += before; b.drawn += changes
        b.solid += before; for c in changes { switch c { case .lights, .sky, .plumes: break; default: b.solid.append(c) } } } }
    /// Changes the renderer has not had yet.
    public func drain() -> [SceneChange] { inbox.withLockUnchecked { b in defer { b.drawn = [] }; return b.drawn } }

    // MARK: What the app tells

    public func tell(_ truth: Truth) { inbox.withLockUnchecked { $0.truth = truth } }
    public func play(_ cue: Cue) { inbox.withLockUnchecked { $0.cues.append(cue) } }
    /// Another ground is another city: its people start afresh.
    public func settle(on ground: SimGround) { inbox.withLockUnchecked { $0.ground = ground } }
    /// The part of the ground in view. It changes what is drawn, never what happens.
    public func look(at window: (low: SIMD2<Float>, high: SIMD2<Float>)?) { inbox.withLockUnchecked { $0.focus = window } }

    /// The city is on screen. Saying so again changes nothing.
    public func show() {
        guard inbox.withLockUnchecked({ b in defer { b.visible = true }; return !b.visible }), automatic else { return }
        queue.async { [self] in
            guard timer == nil, inbox.withLockUnchecked({ $0.visible }) else { return }
            let t = DispatchSource.makeTimerSource(queue: queue); t.schedule(deadline: .now(), repeating: Self.dt, leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.beat() }; t.resume(); timer = t } }
    /// It is not. A step under way is finished; no other begins.
    public func hide() { let now = hooks.calendar()
        guard inbox.withLockUnchecked({ b in guard b.visible else { return false }; b.visible = false; b.left = now; return true }), automatic else { return }
        queue.async { [self] in guard !inbox.withLockUnchecked({ $0.visible }) else { return }; timer?.cancel(); timer = nil } }

    /// What the simulation was told and what lives in it. Waits for a step under way, so only for logs.
    public var census: String { queue.sync { let m = truth.machines, alive = (world as? CrowdWorld)?.population
        return "told of \(m.count) machines, \(m.reduce(0) { $0 + $1.residents }) residents, \(m.reduce(0) { $0 + $1.atWork }) at work; \(solids.count) solids; \(alive.map { "\($0) alive" } ?? "no world") after \(steps) steps" } }
    /// Costs since the last call.
    public func report() -> Report { inbox.withLockUnchecked { b in defer { b.report = Report(built: b.report.built, bytes: b.report.bytes, solidBytes: b.report.solidBytes, population: b.report.population) }; return b.report } }

    // MARK: The beat

    /// Without `automatic`: take every step up to now, and return when they are done.
    public func catchUp() { queue.sync { beat() } }
    /// Take the steps that are due: normally one. Behind by more than two, the rest is dropped, so a slow moment is not followed by a rush.
    func beat() {
        typealias Mail = (changes: [SceneChange], truth: Truth?, cues: [Cue], ground: SimGround?, focus: (low: SIMD2<Float>, high: SIMD2<Float>)?, left: Double?)
        guard let mail = inbox.withLockUnchecked({ b -> Mail? in guard b.visible else { return nil }
            // Until there is a world to act in, cues wait.
            defer { b.solid = []; b.truth = nil; b.left = nil; if world != nil { b.cues = [] } }
            return (b.solid, b.truth, world == nil ? [] : b.cues, b.ground, b.focus, b.left) }) else { return }
        solids.apply(mail.changes)
        let told = mail.truth != nil && mail.truth != truth; if let t = mail.truth { truth = t }
        if let g = mail.ground, g != ground, !solids.isEmpty { let start = hooks.now()
            ground = g; world = hooks.make(solids, g); cut = true
            let ms = (hooks.now() - start) * 1000; inbox.withLockUnchecked { $0.report.built = ms } }
        guard let world else { return }
        world.focus = mail.focus
        var input = SimInput(truth: truth, cues: mail.cues)
        if let left = mail.left { cut = true
            let away = hooks.calendar() - left; if away > 0.5 { world.wake(after: away, input: input); input.cues = []; finish(world) } }
        // With reduced motion everyone stands still; only news moves them.
        if truth.reduceMotion, !cut, !told, mail.cues.isEmpty { return }
        let now = hooks.now(); if cut || truth.reduceMotion { due = now }
        for _ in 0..<burst { guard due <= now + 0.004 else { break } 
            let start = hooks.now()
            steps += 1; solids.tick(); world.step(input); input.cues = []; finish(world)
            // Half a step ahead: a beat that comes late, or takes long, is still in time.
            hooks.show(world, due + Self.dt / 2, cut || truth.reduceMotion ? 0 : Self.dt); cut = false; due += Self.dt
            let ms = (hooks.now() - start) * 1000; inbox.withLockUnchecked { $0.report.steps += 1; $0.report.total += ms; $0.report.worst = max($0.report.worst, ms) } }
        if due < now { let late = Int(((now - due) / Self.dt).rounded(.up)); due += Double(late) * Self.dt; inbox.withLockUnchecked { $0.report.dropped += late } }
        beats += 1
        if beats % 300 == 1, let w = world as? CrowdWorld { let n = (w.bytes, solids.bytes, w.population); inbox.withLockUnchecked { ($0.report.bytes, $0.report.solidBytes, $0.report.population) = n } }
    }
    /// The step's own blows go into the list like any other change. The solid world takes them in before the next step.
    private func finish(_ world: any Simulation) {
        let blows = world.events.compactMap { e -> SceneChange? in if case let .edit(id, e) = e { .edit(id, e) } else { nil } }
        if !blows.isEmpty { inbox.withLockUnchecked { $0.drawn += blows; $0.solid += blows } } }
}

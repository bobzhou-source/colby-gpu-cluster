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
    /// The things drawn at windows are numbered from here; the app's own numbers are hashes of names.
    static let panes: InstanceID = 0xFFFF_FFFF_FFFF_0000
    public struct Hooks: Sendable {
        /// The clock frames are drawn by.
        public var now: @Sendable () -> Double
        /// Seconds that go on while the Mac sleeps, for how long nobody looked.
        public var calendar: @Sendable () -> Double
        /// A finished step: show it from `time` on, blended over `duration` seconds; zero is a cut. On the simulation's queue.
        public var show: @Sendable (_ world: any Simulation, _ time: Double, _ duration: Double) -> Void
/// A world on these solids. With a survey only `changed` need be asked about again.
        public var make: @Sendable (_ solids: any Solids, _ ground: SimGround, _ survey: Data?, _ changed: [(low: SIMD3<Float>, high: SIMD3<Float>)]) -> any Simulation = {
            CrowdWorld(solids: $0, low: $1.low, high: $1.high, streets: $1.streets, seed: $1.seed, capacity: capacity, threads: 2, survey: $2, changed: $3) }
        /// What is drawn at a window that is no longer whole, in texels from the middle of the glass's lower edge, `y` into the open. Nil: nothing.
        public var dress: @Sendable (_ pane: Pane, _ look: PaneLook) -> (model: ModelID, boxes: [Box])? = { _, _ in nil }
        /// Folder for the surveyed ground, so that the next launch need not walk the city again. Nil: none is kept.
        public var cache: URL?
        public init(now: @escaping @Sendable () -> Double, calendar: @escaping @Sendable () -> Double = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) * 1e-9 },
                    show: @escaping @Sendable (any Simulation, Double, Double) -> Void) { (self.now, self.calendar, self.show) = (now, calendar, show) }
    }
    /// What the last second or so cost, in milliseconds.
    public struct Report: Sendable { public var steps = 0, dropped = 0, worst = 0.0, total = 0.0, told = 0.0, built = 0.0, moving = 0.0, piece = 0.0, first = 0.0, recalled = false, bytes = 0, solidBytes = 0, population = 0 }

    private struct Inbox { var solid: [SceneChange] = [], drawn: [SceneChange] = [], alive: Set<InstanceID> = [], own: [InstanceID: [Edit]] = [:]
        /// `own`: the damage the app itself shows, by thing. Things it once damaged stay listed, with nothing.
        var truth: Truth?, cues: [Cue] = [], ground: SimGround?, focus: (low: SIMD2<Float>, high: SIMD2<Float>)?, visible = false, left: Double?, report = Report()
        /// Everything the app moves, by number, how long it takes to get there, and what drivers must know in return.
        var movers: (list: [Mover], over: Float)?, road = RoadNews(), perils: [Peril]?, hand: Hand?
        /// By row: home machine << 8 | generation. Renewed twice a second.
        var homes: [UInt32] = [], toll = (fallen: 0, healed: 0)
        /// What hangs at windows now, for a reader that begins again.
        var panes: [InstanceID: [SceneChange]] = [:]
        /// By row: place in `sides` << 8 | generation, and what each side's groups stand for. Empty while there are none.
        var claims: [UInt32] = [], sides: [Claim] = []
        /// Who lives beside the crowd, what it has put into the scene, and the app's own lamps and smoke, which are drawn with its.
        var companion: (any Companion)?, guest = Guest(), terrain: SceneChange?, lights: [Light] = [], plumes: [Plume] = [] }
    private let inbox = OSAllocatedUnfairLock(uncheckedState: Inbox()), queue = DispatchQueue(label: "world.sim", qos: .userInitiated), hooks: Hooks, automatic: Bool; private var burst: Int

    // Only on `queue`.
    private let solids: SolidWorld
    private var world: (any Simulation)?, ground: SimGround?, truth = Truth(), timer: DispatchSourceTimer?, due = 0.0, cut = true, beats = 0, steps = 0
    /// Parts of a step the companion's haste still owes.
    private var owing = 0.0
    /// A world that has not taken a step yet, so that it may take its time.
    private var fresh = true
    /// What the ground on disk is made of, and whether ours is newer.
    private var kept: [UInt64] = [], unsaved = false
    /// Changes whose bricks are being cut elsewhere, so that no step has to. They keep their order; the picture has them already.
    private var held: [SceneChange] = []
    /// How many of them the masons are at work for, and whether a fight was kept waiting for the masons at the last beat.
    private var sent = 0, isFightWaiting = false
    private let cutting = OSAllocatedUnfairLock(initialState: false)
    private let glazed = OSAllocatedUnfairLock<WindowBook?>(initialState: nil); private var looked = 0
    /// How far from the place it starts at a fight looks for walls in its first moments, in units.
    private static let fight: Float = 30
    private static let masons = DispatchQueue(label: "world.bricks", qos: .userInitiated)
    private static let disk = DispatchQueue(label: "world.survey", qos: .utility)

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
            before = b.alive.subtracting(named).sorted().map { .remove($0) } + b.own.keys.filter(named.contains).sorted().map { .edit($0, .restore(fraction: 1)) }
            b.alive = []; b.own = [:] }
        for c in changes { switch c {
            case let .put(id, _): b.alive.insert(id); if b.own[id] != nil { b.own[id] = [] }
            case let .remove(id): b.alive.remove(id); b.own[id] = nil
            case let .edit(id, .restore(f)) where f >= 1: b.own[id] = []
            case let .edit(id, e): b.own[id, default: []].append(e)
            case .terrain: b.terrain = c
            case let .lights(l): b.lights = l
            case let .plumes(p): b.plumes = p
            default: break } }
        // What the companion built is not the app's to forget.
        let again = whole ? b.guest.scene : []
        b.drawn += before; b.drawn += b.guest.isBare ? changes : changes.map { switch $0 { case let .lights(l): .lights(l + b.guest.lights); case let .plumes(p): .plumes(p + b.guest.plumes); default: $0 } }
        if whole { for id in b.panes.keys.sorted() { b.drawn += b.panes[id]! }; b.drawn += again; if !b.guest.isBare { b.drawn += [.lights(b.lights + b.guest.lights), .plumes(b.plumes + b.guest.plumes)] } }
        b.solid += before; for c in changes { switch c { case .lights, .sky, .plumes: break; default: b.solid.append(c) } }; b.solid += again } }
    /// What a companion wants shown, for both readers.
    private func post(_ news: CompanionNews) { guard !news.scene.isEmpty || !news.cues.isEmpty || news.plumes != nil || news.lights != nil else { return }
        inbox.withLockUnchecked { b in
            guard b.companion === joined else { return }
            if !news.scene.isEmpty {
                // Usually the same batch goes to both readers. Share it until another batch arrives.
                if b.drawn.isEmpty { b.drawn = news.scene } else { b.drawn += news.scene }
                var first = 0
                for (i, c) in news.scene.enumerated() {
                    b.guest.note(c)
                    switch c {
                    case .lights, .sky, .plumes:
                        b.solid += news.scene[first..<i]; first = i + 1
                    default: break
                    }
                }
                if first == 0 && b.solid.isEmpty { b.solid = news.scene } else { b.solid += news.scene[first...] }
            }
            if let l = news.lights, l != b.guest.lights { b.guest.lights = l; b.drawn.append(.lights(b.lights + l)) }
            if let p = news.plumes, p != b.guest.plumes { b.guest.plumes = p; b.drawn.append(.plumes(b.plumes + p)) }
            b.cues += news.cues } }
    /// Changes the renderer has not had yet.
    public func drain() -> [SceneChange] { inbox.withLockUnchecked { b in defer { b.drawn = [] }; return b.drawn } }

    // MARK: The companion

    /// Lets somebody live beside the crowd: stepped after it from the next beat on, on the simulation's queue. Nil lets go, and everything it put into the scene goes with it.
    /// A world with a companion may be without machines, buildings or streets.
    public func join(_ companion: (any Companion)?) { inbox.withLockUnchecked { b in
        if let old = b.companion, let new = companion, old === new { return }
        let gone = b.guest.leave(); b.drawn += gone; b.solid += gone
        if b.guest.changedGround, let original = b.terrain { b.drawn.append(original); b.solid.append(original) }
        if !b.guest.isBare { b.drawn += [.lights(b.lights), .plumes(b.plumes)] }
        b.guest = Guest(); b.companion = companion } }

    // MARK: What the app tells

    /// With the ground that goes with it, if that is another one: no step sees one without the other.
    public func tell(_ truth: Truth, on ground: SimGround? = nil) { inbox.withLockUnchecked { $0.truth = truth; if let ground { $0.ground = ground } } }
    /// Everything solid that the app moves, in the order of its numbers, and the seconds until it gets there. What is not named is gone.
    public func drive(_ movers: [Mover], over seconds: Float) { inbox.withLockUnchecked { $0.movers = (movers, seconds) } }
    /// Everything the app shows falling, burning or hovering. What is not named is gone.
    public func warn(_ perils: [Peril]) { inbox.withLockUnchecked { $0.perils = perils } }
    /// Who stands in the way of cars, and how the cars look that were fought over.
    public var road: RoadNews { inbox.withLockUnchecked { $0.road } }
    public func play(_ cue: Cue) { inbox.withLockUnchecked { $0.cues.append(cue) } }
    /// Holds somebody up, until told otherwise. Nil lets go.
    public func hold(_ hand: Hand?) { inbox.withLockUnchecked { $0.hand = hand } }
    /// How many of the people fell and how many were healed since the city came alive.
    public var toll: (fallen: Int, healed: Int) { inbox.withLockUnchecked { $0.toll } }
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
        queue.async { [self] in guard !inbox.withLockUnchecked({ $0.visible }) else { return }; timer?.cancel(); timer = nil; keep() } }

    /// What the simulation was told and what lives in it. Waits for a step under way, so only for logs.
    public var census: String { queue.sync { let m = truth.machines, alive = (world as? CrowdWorld)?.population
        return "told of \(m.count) machines, \(m.reduce(0) { $0 + $1.residents }) residents, \(m.reduce(0) { $0 + $1.atWork }) at work; \(solids.count) solids; \(alive.map { "\($0) alive" } ?? "no world") after \(steps) steps" } }
    /// Which machine, as a place in `truth.machines`, a person on screen belongs to. Nil for somebody new, gone or without a home.
    public func home(row: Int, generation: UInt8) -> Int? { inbox.withLockUnchecked { b in guard row >= 0, row < b.homes.count, b.homes[row] & 255 == UInt32(generation) else { return nil }
        let k = Int(b.homes[row] >> 8); return k < Int(Store.none) ? k : nil } }
    /// Which job a zombie or a soldier on screen stands for. Nil for everybody else.
    public func claim(row: Int, generation: UInt8) -> Claim? { inbox.withLockUnchecked { b in guard row >= 0, row < b.claims.count, b.claims[row] & 255 == UInt32(generation) else { return nil }
        let k = Int(b.claims[row] >> 8); return k < b.sides.count ? b.sides[k] : nil } }
    /// Both sides as measured and as they stand. Waits for a step under way, so only for logs and tests.
    public var muster: (zombies: CrowdWorld.Muster, soldiers: CrowdWorld.Muster)? { queue.sync { (world as? CrowdWorld)?.muster() } }
    /// How long the city took to come alive.
    public var opening: String { inbox.withLockUnchecked { String(format: "scene %.0f ms, ground %.0f ms (%@), people %.0f ms in pieces of %.0f at most, first step %.0f ms", $0.report.told, $0.report.built, $0.report.recalled ? "from disk" : "surveyed", $0.report.moving, $0.report.piece, $0.report.first) } }
    /// Costs since the last call.
    public func report() -> Report { inbox.withLockUnchecked { b in defer { b.report = Report(told: b.report.told, built: b.report.built, moving: b.report.moving, piece: b.report.piece, first: b.report.first, recalled: b.report.recalled, bytes: b.report.bytes, solidBytes: b.report.solidBytes, population: b.report.population) }; return b.report } }

    // MARK: The beat

    /// Without `automatic`: take every step up to now, and return when they are done.
    public func catchUp() { queue.sync { beat() } }
    /// Without `automatic`: come alive and take one step, however long that takes.
    public func stepOnce() { queue.sync { let all = burst; burst = 1; beat(); burst = all } }
    /// Take the steps that are due: normally one. Behind by more than two, the rest is dropped, so a slow moment is not followed by a rush.
    func beat() {
        typealias Mail = (changes: [SceneChange], truth: Truth?, cues: [Cue], ground: SimGround?, focus: (low: SIMD2<Float>, high: SIMD2<Float>)?, left: Double?, movers: (list: [Mover], over: Float)?, perils: [Peril]?, companion: (any Companion)?)
        guard var mail = inbox.withLockUnchecked({ b -> Mail? in guard b.visible else { return nil }
            // Until there is a world to act in, cues wait.
            defer { b.solid = []; b.truth = nil; b.left = nil; if world != nil { b.cues = []; b.movers = nil; b.perils = nil } }
            return (b.solid, b.truth, world == nil ? [] : b.cues, b.ground, b.focus, b.left, world == nil ? nil : b.movers, world == nil ? nil : b.perils, b.companion) }) else { return }
        let begun = hooks.now(), moving = mail.ground != nil && mail.ground != ground; take(mail.changes, atOnce: world == nil || moving); if world == nil, !mail.changes.isEmpty { let ms = (hooks.now() - begun) * 1000; inbox.withLockUnchecked { $0.report.told = ms } }
        // Nobody is told of a fight before the bricks around it are there; everything else goes on meanwhile.
        if !fresh, !moving, mail.truth.map({ $0.held != truth.held }) ?? false || !mail.cues.isEmpty, !isCut(mail.truth ?? truth, mail.cues) {
            inbox.withLockUnchecked { b in b.truth = b.truth ?? mail.truth; b.cues = mail.cues + b.cues }; (mail.truth, mail.cues) = (nil, []) }
        let told = mail.truth != nil && mail.truth != truth; if let t = mail.truth { truth = t }
        let companion = mail.companion
        if companion !== joined { if joined != nil { (world as? CrowdWorld)?.disband() }; joined = companion; owing = 0 }
        if let g = mail.ground, g != ground, !solids.isEmpty || companion != nil { let start = hooks.now()
            // Without streets there is nothing to survey.
            let cache = g.streets.isEmpty ? nil : hooks.cache
            ground = g; let prints = cache == nil ? [] : solids.fingerprints(), old = SurveyFile.read(cache, g)
            // A city that is mostly another one is surveyed afresh.
            let changed = old.flatMap { SolidWorld.changes($0.prints, prints) }.flatMap { c in c.reduce(0) { $0 + ($1.high.x - $1.low.x) * ($1.high.y - $1.low.y) } < 0.3 * (g.high.x - g.low.x) * (g.high.y - g.low.y) ? c : nil }
            inbox.withLockUnchecked { b in b.drawn += b.panes.keys.sorted().map { .remove($0) }; b.panes = [:] }
            world = hooks.make(solids, g, changed == nil ? nil : old?.survey, changed ?? []); cut = true; fresh = true
            solids.rest() // The survey asked about every brick of the city; from here on only a few are.
            let recalled = (world as? CrowdWorld)?.recalled ?? false; kept = recalled ? old?.prints ?? [] : []; unsaved = !recalled || changed?.isEmpty == false
            let ms = (hooks.now() - start) * 1000; inbox.withLockUnchecked { $0.report.built = ms; $0.report.recalled = recalled } }
        guard let world else { return }
        if let w = world as? CrowdWorld, !moveIn(w) || fresh && !isCut(truth, mail.cues) {       // What was said meanwhile waits for the first step.
            inbox.withLockUnchecked { b in b.cues = mail.cues + b.cues; b.movers = b.movers ?? mail.movers; b.perils = b.perils ?? mail.perils; b.left = b.left ?? mail.left }; return }
        if let w = world as? CrowdWorld { glaze(w); if let m = mail.movers { w.drive(m.list, over: m.over) }; if let p = mail.perils { w.warn(p) } }
        world.focus = mail.focus
        if let w = world as? CrowdWorld { w.hand = inbox.withLockUnchecked { $0.hand } }
        var input = SimInput(truth: truth, cues: mail.cues)
        if let left = mail.left { cut = true
            let away = hooks.calendar() - left; if companion == nil, away > 0.5 { world.wake(after: away, input: input); input.cues = []; finish(world) } }
        // With reduced motion everyone stands still; only news moves them.
        if truth.reduceMotion, companion == nil, !cut, !told, mail.cues.isEmpty { return }
        let now = hooks.now(); if cut || truth.reduceMotion { due = now }
        for _ in 0..<burst { guard due <= now + 0.004 else { break } 
            let start = hooks.now()
            if let companion, let w = world as? CrowdWorld { live(w, companion, &input) } else { steps += 1; fresh = false; solids.tick(); world.step(input); input.cues = []; finish(world) }
            // Half a step ahead: a beat that comes late, or takes long, is still in time.
            hooks.show(world, due + Self.dt / 2, cut || truth.reduceMotion ? 0 : Self.dt); cut = false; due += Self.dt
            let ms = (hooks.now() - start) * 1000; inbox.withLockUnchecked { if $0.report.first == 0 { $0.report.first = ms }; $0.report.steps += 1; $0.report.total += ms; $0.report.worst = max($0.report.worst, ms) } }
        // Nothing was due in this beat: what was to happen happens with the next step.
        if !input.cues.isEmpty { inbox.withLockUnchecked { $0.cues = input.cues + $0.cues } }
        if due < now { let late = Int(((now - due) / Self.dt).rounded(.up)); due += Double(late) * Self.dt; inbox.withLockUnchecked { $0.report.dropped += late } }
        if beats & 1 == 0, let w = world as? CrowdWorld { let road = w.road; inbox.withLockUnchecked { $0.road = road } }
        if beats % 15 == 0, let w = world as? CrowdWorld { let c = w.store.columns, homes = (0..<w.store.rows).map { c.flags[$0].contains(.alive) ? UInt32(c.home[$0]) << 8 | c.generation[$0] & 255 : UInt32(Store.none) << 8 }; let sides = w.sides.isAwake ? w.claims() : []
            let claims = sides.isEmpty ? [] : (0..<w.store.rows).map { i in UInt32(c.flags[i].contains(.alive) ? w.sides.group(i, c.generation[i]) ?? Int(Sides.none) : Int(Sides.none)) << 8 | c.generation[i] & 255 }
            inbox.withLockUnchecked { ($0.homes, $0.claims, $0.sides, $0.toll) = (homes, claims, sides, (w.life.tally.lost, w.life.tally.healed)) } }
        beats += 1; if beats == 150, unsaved, kept.isEmpty { keep() } // Nothing on disk yet: do not wait for the popover to close.
        if beats % 300 == 1, let w = world as? CrowdWorld { let n = (w.bytes, solids.bytes, w.population); inbox.withLockUnchecked { ($0.report.bytes, $0.report.solidBytes, $0.report.population) = n } }
    }
    /// The companion on `queue`.
    private var joined: (any Companion)?
    /// As many steps as its haste asks for, each with the companion's own after it. At a standstill it still hears what it is told and shows what changed.
    private func live(_ w: CrowdWorld, _ companion: any Companion, _ input: inout SimInput) {
        owing += max(0, min(10, companion.haste)); var heard: [SimEvent] = []; let n = Int(owing); owing -= Double(n); fresh = false
        guard n > 0 else { w.recount(nil); if owing == 0 || companion.haste == 0 { post(companion.step(w, truth: truth, events: [], dt: 0)) }; return }
        let begun = hooks.now()
        for k in 0..<n {
            // Time runs only as fast as it can be worked out: what is left over is let go.
            if k > 0, automatic, hooks.now() - begun > Self.dt * 0.7 { break }
            if k > 0 {
                for event in w.events {
                    if heard.count == 4000 { break } // recount only keeps this prefix
                    switch event { case .edit, .pane: break; default: heard.append(event) }
                }
                // What was built in the last of them stands in the way in this one.
                let news = inbox.withLockUnchecked { b in defer { b.solid = [] }; return b.solid }; if !news.isEmpty { take(news, atOnce: false) } }
            steps += 1; solids.tick(); w.step(input); input.cues = []; finish(w)
            post(companion.step(w, truth: truth, events: w.events, dt: Self.dt)) }
        if !heard.isEmpty { w.recount(heard) } }
    /// The people move in over as many beats as it takes. Without `automatic` nobody waits for a beat, so it is done at once.
    private func moveIn(_ w: CrowdWorld) -> Bool {
        guard !w.settled, !truth.machines.isEmpty else { return true }
        let begun = hooks.now(); var last = begun, piece = 0.0, done = false
        repeat { done = w.open(truth.machines, work: 20_000); let now = hooks.now(); piece = max(piece, now - last); last = now } while !done && (!automatic || last - begun < Self.dt / 2)
        inbox.withLockUnchecked { $0.report.moving += (last - begun) * 1000; $0.report.piece = max($0.report.piece, piece * 1000) }
        return done
    }
    /// Hand changes to the solids, once the bricks around them are there. `atOnce`: a new city is about to be built on them.
    private func take(_ news: [SceneChange], atOnce: Bool) {
        if held.isEmpty { held = news } else { held += news }
        let fight = isFightWaiting; isFightWaiting = false
        if atOnce { sent = held.count } else if cutting.withLock({ $0 }) { return }
        // What the masons were sent for goes in now, whatever has come since: news without end must not keep everything waiting.
        if sent > 0 {
            if sent == held.count { solids.apply(held); held = [] }
            else { solids.apply(Array(held.prefix(sent))); held.removeFirst(sent) }
            sent = 0
        }
        // The masons take turns between news and fights.
        guard !held.isEmpty, !fight else { return }
        if cutFirst({ solids.uncut(about: held) }) { solids.apply(held); held = [] } else { sent = held.count } }
    /// True when nothing is left to cut. Otherwise the masons begin, and it is worth asking again at the next beat.
    private func cutFirst(_ list: () -> [SolidWorld.Uncut]) -> Bool {
        if cutting.withLock({ $0 }) { return false }
        let todo = list(); if todo.isEmpty { return true }
        guard automatic else { for u in todo { u.cut() }; return true }
        cutting.withLock { $0 = true }; Self.masons.async { [cutting] in for u in todo { u.cut() }; cutting.withLock { $0 = false } }; return false }
    /// Who climbs, takes cover or aims asks about every brick around, and all of them in the very step a fight begins.
    private func isCut(_ truth: Truth, _ cues: [Cue]) -> Bool {
        var at: [(low: SIMD2<Float>, high: SIMD2<Float>)] = []
        func add(_ low: SIMD3<Float>, _ high: SIMD3<Float>) { at.append((SIMD2(low.x, low.y) - Self.fight, SIMD2(high.x, high.y) + Self.fight)) }
        func machine(_ id: UInt32) { if let m = truth.machines.first(where: { $0.id == id }) { add(m.low, m.high) } }
        for h in truth.held { machine(h.machine) }
        for c in cues { switch c { case let .outbreak(p, _), let .fire(p), let .crash(p), let .saucer(p), let .soldiers(p, _, _): add(p, p); case let .kaiju(id): machine(id); case .calm, .heal: break } }
        let done = cutFirst { solids.uncut(near: at) }; isFightWaiting = !done; return done }
    /// Look for the windows again when the buildings changed and somebody is about who breaks them; every ten seconds at most.
    private func glaze(_ w: CrowdWorld) {
        if let b = glazed.withLock({ b in defer { b = nil }; return b }) { w.windows.open(b) }
        guard w.windows.isWanted, w.windows.made != solids.built || w.windows.machines != truth.machines.count, w.windows.made == nil || steps - looked >= 300 else { return }
        w.windows.made = solids.built; w.windows.machines = truth.machines.count; looked = steps
        let things = solids.glazing(), machines = truth.machines
        if automatic { Self.masons.async { [glazed] in let b = WindowBook(things.panes(), machines); glazed.withLock { $0 = b } } } else { w.windows.open(WindowBook(things.panes(), machines)) }
    }
    /// Write the ground down if it is news. On `queue`, between steps; the disk has its own.
    private func keep() { guard let cache = hooks.cache, let g = ground, !g.streets.isEmpty, let w = world as? CrowdWorld else { return }
        let prints = solids.fingerprints(); guard unsaved || prints != kept else { return }
        let survey = w.survey(); guard !survey.isEmpty else { return } // Still taking in a change; the next time will do.
        (kept, unsaved) = (prints, false); Self.disk.async { SurveyFile(prints: prints, survey: survey).write(cache, g) } }
    /// For tools: write it now, and wait until it is there.
    public func save() { queue.sync { keep() }; Self.disk.sync {} }
    /// The step's own blows go into the list like any other change. The solid world takes them in before the next step.
    private func finish(_ world: any Simulation) {
        let events = world.events
        guard !events.isEmpty else { return }
        for case let .pane(k, pane, look) in events {
            let id = Self.panes + UInt64(k), art = look == .whole ? nil : hooks.dress(pane, look)
            let turn = pane.out.y > 0.5 ? 0 : pane.out.x < -0.5 ? 4 : pane.out.y < -0.5 ? 8 : 12
            let news: [SceneChange] = art.map { a in var i = Instance(model: a.model, position: pane.at, yaw: UInt8(turn)); (i.solid, i.castsShadow, i.outline) = (false, false, false); return [.define(a.model, a.boxes), .put(id, i)] } ?? []
            inbox.withLockUnchecked { b in let had = b.panes.removeValue(forKey: id) != nil
                if news.isEmpty { if had { b.drawn.append(.remove(id)) } } else { b.panes[id] = news; b.drawn += news } } }
        let blows = events.compactMap { e -> SceneChange? in if case let .edit(id, e) = e { .edit(id, e) } else { nil } }
        guard !blows.isEmpty else { return }
        // Nothing comes down because a wall was made whole.
        solids.expect(blows.filter { if case .edit(_, .restore) = $0 { false } else { true } })
        inbox.withLockUnchecked { b in for c in blows { b.drawn.append(c); b.solid.append(c); b.guest.note(c)
            // Only the simulation's own holes are mended: what the app shows as damaged is damaged again.
            if case let .edit(id, .restore) = c { for e in b.own[id] ?? [] { b.drawn.append(.edit(id, e)); b.solid.append(.edit(id, e)) } } } } }
}

/// Everything a companion has in the scene now, for a reader that begins again and for the day it leaves.
struct Guest {
    private var models: [ModelID: [Box]] = [:], things: [InstanceID: Instance] = [:], edits: [InstanceID: [Edit]] = [:], land: SceneChange?
    // Runs coalesce differently on every stroke. Keep only the last value of each
    // touched cell; otherwise a busy world saves a growing history of rectangles.
    private struct Cell { var height, water: Float; var paint: UInt32; var skin: GroundSkin }
    private var patches: [SIMD2<Int32>: Cell] = [:]
    var changedGround: Bool { land != nil || !patches.isEmpty }
    private func replay() -> [SceneChange] {
        let keys = patches.keys.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
        var out: [SceneChange] = [], i = 0
        while i < keys.count {
            let low = keys[i]; var j = i + 1
            while j < keys.count, keys[j].y == low.y, keys[j].x == keys[j - 1].x + 1 { j += 1 }
            let row = keys[i..<j].map { patches[$0]! }
            out.append(.patch(low: low, size: SIMD2(Int32(j - i), 1), heights: row.map(\.height), paint: row.map(\.paint), water: row.map(\.water), skin: row.map(\.skin)))
            i = j
        }
        return out
    }
    var lights: [Light] = [], plumes: [Plume] = []
    var isBare: Bool { lights.isEmpty && plumes.isEmpty }

    mutating func note(_ c: SceneChange) { switch c {
        case let .define(m, boxes): models[m] = boxes.isEmpty ? nil : boxes
        case let .put(id, i): things[id] = i; edits[id] = nil
        case let .move(id, to, yaw, _): things[id]?.position = to; things[id]?.yaw = yaw
        case let .remove(id): things[id] = nil; edits[id] = nil
        case let .edit(id, e): guard things[id] != nil else { return }; if case .restore(let f) = e, f >= 1 { edits[id] = nil } else { edits[id, default: []].append(e) }
        case .terrain: land = c; patches = [:]
        case let .patch(low, size, h, paint, water, skin):
            let w = Int(size.x), d = Int(size.y)
            guard w > 0, d > 0, low.x >= 0, low.y >= 0, low.x <= Int32.max - size.x, low.y <= Int32.max - size.y,
                  h.count == w * d, paint.count == h.count, water.count == h.count, skin.count == h.count else { return }
            for y in 0..<d { for x in 0..<w { let i = y * w + x
                patches[low &+ SIMD2(Int32(x), Int32(y))] = Cell(height: h[i], water: water[i], paint: paint[i], skin: skin[i])
            } }
        case .lights, .sky, .plumes: break } }
    var scene: [SceneChange] { (land.map { [$0] } ?? []) + replay() + models.keys.sorted().map { .define($0, models[$0]!) }
        + things.keys.sorted().flatMap { id in [SceneChange.put(id, things[id]!)] + (edits[id] ?? []).map { .edit(id, $0) } } }
    func leave() -> [SceneChange] { things.keys.sorted().map { .remove($0) } + models.keys.sorted().map { .define($0, []) } }
}

/// The surveyed ground of one city and what it was made of, tile by tile.
struct SurveyFile {
    var prints: [UInt64], survey: Data
    /// Raise it whenever the same solids would get other fingerprints.
    private static let magic: UInt64 = 0x4D53_4743, version: UInt64 = 1
    private static var front: [UInt64] { [magic, version, SurveyWriter.version, UInt64(SolidWorld.tiles * SolidWorld.tiles)] }
    private static func name(_ g: SimGround) -> String { var h: UInt64 = 0xcbf2_9ce4_8422_2325; func mix(_ v: Float) { h = (h ^ UInt64(v.bitPattern)) &* 0x100_0000_01b3 }
        for v in [g.low, g.high] { mix(v.x); mix(v.y) }; for s in g.streets { mix(s.x); mix(s.y) }; return String(h, radix: 16) + ".ground" }

    static func read(_ folder: URL?, _ g: SimGround) -> SurveyFile? {
        guard let folder, let d = try? Data(contentsOf: folder.appendingPathComponent(name(g)), options: .mappedIfSafe) else { return nil }
        let n = SolidWorld.tiles * SolidWorld.tiles, head = front.count + n; guard d.count > head * 8 else { return nil }
        let words = d.withUnsafeBytes { p in (0..<head).map { p.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self) } }
        guard Array(words[..<front.count]) == front else { return nil }
        return .init(prints: Array(words[front.count...]), survey: d.subdata(in: head * 8..<d.count)) }
    func write(_ folder: URL, _ g: SimGround) { let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        var d = (Self.front + prints).withUnsafeBytes { Data($0) }; d.append(survey); try? d.write(to: folder.appendingPathComponent(Self.name(g)), options: .atomic)
        // Another plan of the city leaves its own file. Three are plenty.
        let old = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { $0.pathExtension == "ground" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }.sorted { $0.1 > $1.1 }
        for (u, _) in old.dropFirst(3) { try? files.removeItem(at: u) } }
}

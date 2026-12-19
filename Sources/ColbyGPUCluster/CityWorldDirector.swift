import Foundation
import SwiftUI
enum WorldTempo { static let kaijuCooldown = 18.0, meteorFall = 2.2, reclaim = 7_200.0 }
struct CityWorldDirectives { let fantasy: CityFantasyFrame, kaiju: CityWorldDirector.KaijuPose, ufo: CityWorldDirector.UFOEvent
    let balloon: CityWorldDirector.Balloon, focalPoint, focalGroundPoint: CGPoint?, panicSources: [CGPoint]
    let panicElapsed: TimeInterval?, celebrationPulse: Double, celebrationElapsed: TimeInterval?
    let ruinTiers: [String: RuinTier], telemetry: CityTelemetryDirectives
    private(set) var power: CityBlockPower
    let hazards: WorldSpace.Hazards
    let shroud: Bool
    private(set) var world: WorldSnapshot
    let closing: Set<String>, skyOmens: CitySkyOmens
    mutating func publishStreet(_ snapshot: WorldSnapshot) {
        // Street publication leaves the power grid unchanged. Don't pin the
        // pre-walk bodies through the renderer's copy of the power lookup.
        world = snapshot
        power.world = snapshot
    }
    var sites: [String: SiteLifecycle] { power.sites } }
enum CityFantasyShowcase: String, CaseIterable, Sendable { case alien, meteor, zombies, kaijuBeam = "kaiju-beam", golemWard = "golem-ward", dragon, cthulhu, yellowKing = "yellow-king", eldritch }
enum CityFantasyKind: String, CaseIterable, Sendable { case cthulhu, yellowKing, meteor, dragon, alien, zombie, fairyRing }
struct CityFantasyFrame: Sendable, Equatable {
    enum Emote: Sendable, Equatable { case question, alarm }
    struct Actor: Sendable, Equatable { var x, y, z, heading: CGFloat, phase: Double, opacity = 1.0, emote: Emote? = nil, walking = false }
    struct AlienVisit: Sendable, Equatable { let landing: CityFantasySites.Landing, ufo: CityWorldDirector.UFOEvent, scouts: [Actor], reasonText: String }
    struct CropCircle: Sendable, Equatable { let center: CGPoint, opacity: Double }
    struct Meteor: Sendable, Equatable { let site: CGPoint, fall, impact: Double?, elapsed: Double
        var grand = false, reasonText = "", plotID: String? = nil, handoff = false, z: CGFloat = 0 }
    struct ShootingStar: Sendable, Equatable { let start, end: CGPoint, progress: Double }
    struct Kaiju: Sendable, Equatable { var skyBeam: CGFloat = 0, charge = 0.0, reasonText: String?, target: CGPoint?, elapsed = 0.0, targetZ: CGFloat = 0 }
    struct Golem: Sendable, Equatable { var runes = 0.0, birds = 0, ward = 0.0, center: CGPoint = .zero, radius: CGFloat = 0, reasonText: String?
        var location, recoverySite, threat: CGPoint?
        var restoration = 0.0, heading: CGFloat?, gait = CityVoxelTitan.Gait.rest, strideStep = 0, bloom = 0.0 }
    struct Cthulhu: Sendable, Equatable {
        enum Stage: Sendable, Equatable { case stirring, risen }
        let site: CGPoint, stage: Stage, rise, clock: Double, reasonText: String
        var monoliths: [CityAbyssMonolith] = [], edge, water: CGPoint?
        /// Open-ended abyss intensity, tentacle reach upriver (station `s`, 0.94 → 0.30) and gunfire flinch (§C12d).
        var abyss = 0.0, reach: CGFloat = 0.94, flinch = 0.0, tentacles: [CGPoint] = [] }
    struct YellowKing: Sendable, Equatable { let court: CityCarcosaCourt, intensity, clock: Double, reasonText: String
        var rise = 1.0
        var plotID: String { court.plotID }
        var x: CGFloat { court.center.x }
        var y: CGFloat { court.center.y }
        var deck: DeckPlane? = nil
        func floor(at point: CGPoint) -> CGFloat { deck?.height(point) ?? court.floor }
        var z: CGFloat { floor(at: court.throne) + CityVoxelEldritch.theaterDeckHeight + 0.28 + 0.10 * sin(clock * 1.3) }
        var floor: CGFloat { deck?.z ?? court.floor }
        var footprint: CGRect { court.footprint } }
    struct Dragon: Sendable, Equatable { let x, y, z, heading: CGFloat, wing, opacity: Double
        var elapsed = 0.0, reasonText = "" }
    struct FairyRing: Sendable, Equatable { let center: CGPoint, glow: Double
        var reasonText = "" }
    var alien: AlienVisit?, cropCircle: CropCircle?, meteors: [Meteor] = [], stars: [ShootingStar] = [], dread = 0.0
    var doomsday: Bool { dread >= 0.8 }
    var meteor: Meteor? { meteors.first }
    var kaiju = Kaiju(), golem = Golem(), dragon: Dragon?, fairy: FairyRing?, cthulhu: Cthulhu?, yellowKing: YellowKing?
    var studySite: CGPoint?
    static let empty = Self()
    var hasEldritch: Bool { cthulhu != nil || yellowKing != nil }
    func reasonText(for kind: CityFantasyKind) -> String? {
        let text: String? = switch kind {
        case .cthulhu: cthulhu?.reasonText; case .yellowKing: yellowKing?.reasonText
        case .meteor: meteor?.reasonText; case .dragon: dragon?.reasonText
        case .alien: alien?.reasonText; case .zombie: nil
        case .fairyRing: fairy?.reasonText }
        return text?.isEmpty == false ? text : nil } }
// The observation is reduced once; event memory can then age without rescanning the cluster.
struct CityMythicSignals: Equatable, Sendable {
    struct Fault: Equatable, Sendable { let plotID, host: String, downFor: TimeInterval
        static let silence = 43_200.0
        var silent: Bool { downFor >= Self.silence }
        // Ease through the last hour before silence, then keep accumulating depth.
        var emergence: Double { silent ? 1 : Curve.ss(Self.silence - 3600, Self.silence, downFor) }
        var intensity: Double { 0.6 * emergence + 0.4 * DurationIntegrator(age: downFor).depth(tau: Self.silence, delay: Self.silence) / log(28.0) } }
    struct JobBeat: Equatable, Sendable { let jobID, user: String, gpus: Int, own: Bool, plotIDs: [String], at: Date }
    static let memory: TimeInterval = 1_800
    var totalGPUs = 0, usedGPUs = 0, pendingGPU = 0, tier: WeatherTier = .calm
    var faults: [Fault] = [], ruinTiers: [String: RuinTier] = [:], incidents = Set<String>(), ruinAprons: [CGRect] = []
    var ownMilestone: Date?, started, completed: JobBeat?
    var thermal: CityWorldDirector.KaijuLure?, cpuLoad = 0.0, shroud = false
    var freeGPUs: Int { max(0, totalGPUs - usedGPUs) }
    var freeFraction: Double { totalGPUs > 0 ? Double(freeGPUs) / Double(totalGPUs) : 0 }
    static func make(scape: CityScape, vitals v: ClusterVitals, sites: [String: SiteLifecycle]) -> Self {
        var s = Self(totalGPUs: v.totalGPUs, usedGPUs: v.usedGPUs, pendingGPU: v.pendingJobs)
        for p in scape.plots { if let site = sites[p.id] { s.record(p, site) } }
        return s }
    mutating func record(_ p: CityPlot, _ site: SiteLifecycle) {
        guard !site.fortified, let tier = site.health else { return }
        ruinTiers[p.id] = tier
        if tier.dark { ruinAprons.append(CityVoxelRuins.apron(of: p)) }
        let fault = Fault(plotID: p.id, host: p.node.name, downFor: site.downFor)
        if tier.dark || fault.emergence > 0 { faults.append(fault) }
    }
    func applying(events: [StampedWorldEvent], date: Date) -> Self { var s = self
        for e in events.reversed() { let at = e.date, age = date.timeIntervalSince(at)
            guard (0...Self.memory).contains(age) else { continue }
            switch e.event {
            case let .jobStarted(job, ids, _, own), let .jobCompleted(job, ids, true, own, _):
                let key: WritableKeyPath<Self, JobBeat?> = if case .jobStarted = e.event { \.started } else { \.completed }
                if s[keyPath: key] == nil { s[keyPath: key] = .init(jobID: job.id, user: job.user, gpus: max(1, job.requestedGPUCount ?? ids.count), own: own, plotIDs: ids, at: at) }
                if own, s.ownMilestone == nil { s.ownMilestone = at }
            case let .jobFailedOrCancelled(_, ids, state) where age < 120 && CityBlockPower.isIncident(state):
                s.incidents.formUnion(ids)
            default: break } }
        return s } }
/// W37 C11b §13A.5: open-ended sky intensities. `dread = φ(x_d)`, `carcosaLevel = ψ(H_s)`, `abyssLevel = φ(y)`, `storm ∈ [0, ∞)`.
/// `doomsday`, `carcosa` and `abyss` are narration regions of those scalars (P6), never drivers of a switch.
struct CitySkyOmens: Equatable, Sendable { var dread = 0.0, carcosaLevel = 0.0, abyssLevel = 0.0, storm = 0.0
    var doomsday: Bool { dread >= 0.8 }
    var carcosa: Bool { carcosaLevel > 0 }
    var abyss: CityFantasyFrame.Cthulhu.Stage? { abyssLevel >= 0.4999 ? .risen : abyssLevel >= 0.42 ? .stirring : nil }
    static func phi(_ x: Double) -> Double { x / (1 + x) }

    static func follow(_ x: Double, _ target: Double, rise: Double = 20, fall: Double = 60) -> Double {
        x + (target - x) * Curve.lag(WorldClock.dt, target > x ? rise : fall) }
    init(dread: Double = 0, carcosa: Double = 0, abyss: Double = 0, storm: Double = 0) { (self.dread, carcosaLevel, abyssLevel, self.storm) = (dread, carcosa, abyss, storm) }
    init(frame: CityFantasyFrame) {
        self.init(dread: frame.dread, carcosa: frame.yellowKing.map { $0.rise * Curve.psi(3 * $0.intensity) } ?? 0,
                  abyss: frame.cthulhu?.abyss ?? 0) }
    init(signals s: CityMythicSignals, showcase: CityFantasyShowcase?) {
        let storm = Double(s.tier.rawValue) / 3
        if let showcase {
            // Showcases set the inputs, not the outputs (§13A.5): x_d = 9, H_s = 9, y = 9.
            self.init(dread: showcase == .eldritch && s.tier == .storm ? Self.phi(9) : 0,
                      carcosa: !s.faults.isEmpty && (showcase == .yellowKing || showcase == .eldritch) ? Curve.psi(9) : 0,
                      abyss: showcase == .cthulhu || showcase == .eldritch ? Self.phi(9) : 0, storm: storm)
        } else {
            var xd = 0.0, hs = 0.0
            for fault in s.faults {
                let weight = fault.emergence, base = s.ruinTiers[fault.plotID]?.dark == false ? 0.0 : 0.3
                xd += (base + (1 - base) * weight) * fault.downFor / 14_400
                hs += weight * fault.downFor / 3_600
            }
            // A queue only pulls the abyss in when fewer than one in eight slots are free.
            let saturation = s.totalGPUs > 0 ? 1 - Curve.ss(0.0625, 0.125, s.freeFraction) : 0
            let y = Double(max(0, s.pendingGPU)) / 4 * saturation
            self.init(dread: Self.phi(xd), carcosa: Curve.psi(hs), abyss: Self.phi(y), storm: storm) } }
    static let moons = [CGPoint(x: 0.147, y: 0.114), CGPoint(x: 0.201, y: 0.079)]
    static let blackStars = [(CGFloat(0.064), CGFloat(0.12)), (0.102, 0.066), (0.222, 0.148), (0.266, 0.109),
        (0.74, 0.067), (0.824, 0.136), (0.868, 0.099), (0.942, 0.182)].map(CGPoint.init(city:))
    func blackStarVisibility(night: Double) -> Double { max(dread, carcosaLevel * Curve.ss(0.3, 0.85, night)) }
    /// Strike period shortens continuously with dread: `13.7 s / (1 + 3·dread)`.
    func lightning(_ time: TimeInterval) -> Double { let p = Motion.cycle(time * (1 + 3 * dread), period: 13.7)
        return max(0, 1 - abs(p - 0.16) * 6, 0.57 - abs(p - 0.48) * 4) }
    static func lightning(_ time: TimeInterval) -> Double { CitySkyOmens().lightning(time) } }
enum CityWorldDirector {
    struct Sky { let policy: CityWorldPolicy, signals: CityMythicSignals, omens: CitySkyOmens, stars: [CityFantasyFrame.ShootingStar], staged: Bool
        func court(_ layout: CityFantasyLayout) -> CityCarcosaCourt? { audience(layout)?.court }
        func audience(_ layout: CityFantasyLayout) -> (court: CityCarcosaCourt, fault: CityMythicSignals.Fault)? {
            guard omens.carcosa else { return nil }
            var best: (court: CityCarcosaCourt, fault: CityMythicSignals.Fault)?
            for fault in signals.faults {
                guard let court = layout.carcosaCourts[fault.plotID] else { continue }
                if staged && !court.civic { return (court, fault) }
                if staged ? best == nil : fault.emergence > 0 && fault.downFor > (best?.fault.downFor ?? 0) { best = (court, fault) }
            }
            return best }
        init(policy: CityWorldPolicy, signals: CityMythicSignals, date: Date, beat: Double = 0, showcase: CityFantasyShowcase?, reduceMotion: Bool) {
            (self.policy, self.signals, omens, staged) = (policy, signals, .init(signals: signals, showcase: showcase), showcase != nil)
            stars = shootingStars(date: date, beat: beat, policy: policy, signals: signals, showcase: showcase, reduceMotion: reduceMotion) } }
    struct EasedSignal<Value: BinaryFloatingPoint> { var from, to: Value, start: Date
        func sample(at date: Date, over duration: TimeInterval) -> Value { let t = Value(min(1, max(0, date.timeIntervalSince(start) / duration)))
            return from + (to - from) * t * t * (3 - 2 * t) } }
    static let panicDuration = 7.5, meteorFallDuration = Double(WorldState.fallSteps) * WorldClock.dt, meteorAcceleration = 1.35
    static let dragonFlight = 56.0, scoutTexels = 22, completionStarBurst = 8.0
    static let handoffDelay = 12.0
    static func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) { let t = 1 - CGFloat(pow(min(max(fall, 0), 1), meteorAcceleration))
        return (site.x - 31 * t, site.y + 16 * t, 42 * t) }
    static func frame(sky: Sky, layout: CityFantasyLayout, plots: [CityPlot], date: Date, reduceMotion still: Bool,
        showcase: CityFantasyShowcase?, wind: Double, events: [StampedWorldEvent], kaiju pose: KaijuPose, roarAt: Date?, burner: Date?,
        telemetry: CityTelemetryDirectives, sites: [String: SiteLifecycle], world: WorldSnapshot, decks: [String: SitePose]) -> CityWorldDirectives {
        let s = sky.signals
        var f = vignettes(layout: layout, sky: sky, showcase: showcase, reduceMotion: still, kaiju: pose, plots: plots, world: world)
        for i in f.meteors.indices { if let id = f.meteors[i].plotID { f.meteors[i].z = decks[id]?.deckZ ?? CityScale.plotSlabHeight } }
        let ufo: UFOEvent
        if let staged = f.alien?.ufo { ufo = staged }
        else if let c = world.crews.first(where: { $0.role == .ufo && $0.phase != .idle }), let air = c.air, let lease = world.ufoLease {
            let p = c.position(world.alpha), beam = air.beam(world.alpha) * (lease.boost ? 1 : 0.82)
            let bob = c.phase == .working && !still ? 0.3 * beam * Motion.wave(world.beat, hz: 0.175) : 0
            ufo = .init(x: p.x, y: p.y, altitude: c.height(world.alpha) + bob, beam: beam, tint: lease.tint, reasonText: lease.reason)
        } else { ufo = .absent }
        let notice = WorldSpace.Hazards.Notice(ufo: ufo)
        var kaiju = pose, panic: [CGPoint] = [], elapsed: Double?
        let abyssAge = world.abyssSince.map { world.beat - $0 } ?? 0
        let risen = f.cthulhu.flatMap { $0.stage == .risen ? $0.site : nil }
        // Monotone in rise (addendum §3.5): no stage-switch steps.
        let bend = f.cthulhu.map { WorldSpace.Hazards.Current(site: $0.water ?? $0.site, strength: max(0.5 * Curve.ss(0, 1, abyssAge / 8), $0.rise)) }
        var stimuli = world.stimuli
        // The court's path coordinates never move. Its rendered support does.
        if let id = f.yellowKing?.plotID { f.yellowKing?.deck = decks[id]?.plane }
        let king = f.yellowKing.map { WorldSpace.Hazards.King(court: $0.court, radius: 6 + 2 * $0.intensity) }
        if let king { stimuli.append(.init(kind: .king, center: king.center, radius: king.radius)) }
        if let target = f.kaiju.target { stimuli.append(.init(kind: .thermal, center: target, radius: 9)) }
        if let edge = f.cthulhu?.edge ?? f.cthulhu?.site { stimuli.append(.init(kind: .lagoon, center: edge, radius: 15)) }
        let hazards = WorldSpace.Hazards(stimuli, field: world.field, river: f.cthulhu?.water, king: king, blight: s.ruinAprons, notice: notice, current: bend)
        let closing = telemetry.closing.isEmpty ? telemetry.closing : telemetry.closing.intersection(plots.lazy.map(\.id))
        func startle(_ point: CGPoint, _ age: Double) { guard !still, (0..<panicDuration).contains(age) else { return }
            panic.insert(point, at: age < (elapsed ?? .infinity) ? 0 : panic.count)
            elapsed = min(elapsed ?? age, age) }
        if let roarAt { startle(.init(x: pose.x, y: pose.y), date.timeIntervalSince(roarAt)) }
        for m in f.meteors { startle(m.site, m.elapsed - meteorFallDuration) }
        if let risen { startle(risen, abyssAge) }
        var pulse = 0.0, since: Double?
        func celebrate(_ age: Double, _ strength: Double) { if age >= 0, strength > 0, strength > pulse || strength == pulse && age < (since ?? .infinity) { (pulse, since) = (strength, age) } }
        for case let start? in [s.completed?.at, s.ownMilestone] { let age = date.timeIntervalSince(start)
            celebrate(age, 1 - Curve.ss(2, 8, age)) }
        if let dragon = f.dragon { celebrate(dragon.elapsed, dragon.opacity) }
        let balloon = balloon(date: date, beat: world.beat, reduceMotion: still, celebration: pulse, wind: wind, burnerSince: burner)
        func lookout() -> (CGFloat, CGFloat, CGFloat) {
            if let m = f.meteor, let fall = m.fall { return meteorPosition(site: m.site, fall: fall) }
            if ufo.visible { return (ufo.x, ufo.y, ufo.altitude) }
            if let d = f.dragon, d.opacity > 0.02 { return (d.x, d.y, d.z) }
            if let risen { return (risen.x, risen.y, 6) }
            return (balloon.x, balloon.y, balloon.z + balloon.bob) }
        let (x, y, z) = lookout(), cross = pose.heading < 0 ? pose.x - x : y - pose.y
        (kaiju.skyBeam, kaiju.dorsalCharge, kaiju.glance) = (f.kaiju.skyBeam, max(pose.dorsalCharge, f.kaiju.charge), abs(cross) < 1 ? 0 : cross > 0 ? 1 : -1)
        return .init(fantasy: f, kaiju: kaiju, ufo: ufo, balloon: balloon, focalPoint: IsoProjection.project(x, y, z),
            focalGroundPoint: .init(x: x, y: y), panicSources: panic, panicElapsed: elapsed, celebrationPulse: pulse,
            celebrationElapsed: since, ruinTiers: s.ruinTiers, telemetry: telemetry, power: .init(world: world,
            ruinTiers: s.ruinTiers, events: events, date: date, notice: notice, reduceMotion: still, sites: sites,
            abyssEdge: f.cthulhu?.edge), hazards: hazards,
            shroud: s.shroud, world: world, closing: closing, skyOmens: world.omens) }
    private static func window(_ x: Double, _ a: Double, _ b: Double) -> Double { min(max((x - a) / (b - a), 0), 1) }
    private static func envelope(_ x: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { Curve.ss(a, b, x) * (1 - Curve.ss(c, d, x)) }
    static func vignettes(layout l: CityFantasyLayout, sky: Sky, showcase show: CityFantasyShowcase?,
        reduceMotion still: Bool, kaiju: KaijuPose, plots: [CityPlot], world: WorldSnapshot) -> CityFantasyFrame {
        let s = sky.signals, p = sky.policy, sites = l.sites, omens = world.omens, live = show == nil
        let now = still ? 0 : world.beat, free = s.freeGPUs
        var f = CityFantasyFrame(stars: sky.stars, dread: omens.dread)
        func center(_ id: String) -> CGPoint? { plots.first { $0.id == id }?.footprint.cityCenter }

        if show == .alien, let landing = sites.landing {
            let c = landing.center, reason = "Alien scouts · staged landing"
            f.alien = .init(landing: landing, ufo: .init(x: c.x, y: c.y, altitude: 13, beam: 0.5, reasonText: reason),
                scouts: [.init(x: c.x - 0.42, y: c.y, z: 0, heading: 0, phase: 0.8, emote: .question),
                         .init(x: c.x + 0.42, y: c.y, z: 0, heading: 0, phase: 0.3)], reasonText: reason)
            f.cropCircle = .init(center: c, opacity: 1) }

        var next: (key: String, value: Impact, age: Double)?
        if live || show == .dragon {
            for (id, impact) in world.impacts { let t = world.impactAge(id), a = meteorFallDuration
                if impact.handoff, (handoffDelay..<(handoffDelay + dragonFlight)).contains(t),
                   next.map({ (t, id) < ($0.age, $0.key) }) ?? true { next = (id, impact, t) }
                guard live, (0..<handoffDelay).contains(t), s.ruinTiers[id] == nil, world.plots[id]?.pressure.fortified != true, let site = center(id) else { continue }
                let text = t < a ? "job \(impact.job) finished · incoming" : world.impactText(id)
                guard let text, t < a || world.craters[id] != nil else { continue }
                f.meteors.append(.init(site: site, fall: t < a ? t / a : nil, impact: (a..<(a + 2.4)).contains(t) ? (t - a) / 2.4 : nil,
                    elapsed: t, grand: impact.grand, reasonText: text, plotID: id, handoff: impact.handoff)) }
            f.meteors.sort { ($0.elapsed, $0.plotID ?? "") < ($1.elapsed, $1.plotID ?? "") }
        } else if show == .meteor, let site = world.craters[""], let text = world.impactText("") {
            f.meteors = [.init(site: site, fall: nil, impact: 0.45 / 2.4, elapsed: meteorFallDuration + 0.45, grand: true, reasonText: text)]
            f.studySite = site }

        if let target = kaiju.target, kaiju.strike != nil {
            let step = Double(world.beamPhase) + world.alpha, t = step * WorldClock.dt
            f.kaiju = .init(skyBeam: world.beamPhase < 8 ? 0 : 1 - Curve.ss(19, 22, step), charge: envelope(step, 0, 8, 22, 28),
                reasonText: kaiju.reasonText, target: target, elapsed: t - 2, targetZ: kaiju.targetZ) }
        if let stage = world.cthulhuStage, let site = l.abyss, stage == .stirring || world.cthulhuRise > 0.001 {
            f.cthulhu = .init(site: site, stage: stage, rise: world.cthulhuRise, clock: now,
                              reasonText: stage == .stirring ? "Cthulhu · beyond the rim" : world.cthulhuReason,
                              monoliths: l.abyssMonoliths, edge: l.abyssEdge, water: l.abyssWater,
                              abyss: world.abyssLevel, reach: world.tentacleReach, flinch: world.tentacleFlinch, tentacles: world.tentacles) }
        if let omen = world.carcosa, world.carcosaRise > 0.001 {
            f.yellowKing = .init(court: omen.court, intensity: omen.intensity, clock: now, reasonText: omen.reason, rise: world.carcosaRise) }
        let threat = f.yellowKing.map { CGPoint(x: $0.x, y: $0.y) } ?? f.cthulhu?.edge ?? f.kaiju.target
            ?? world.containments.lazy.filter { $0.value.strength > 0 && world.phase($0.key).map { $0 == .spreading || $0 == .holding } == true }.map(\.key).min().flatMap(center)
        let golem = world.crews.first { $0.role == .golem }, working = golem?.phase == .working
        let ward = threat != nil || s.thermal != nil || show == .golemWard || working, runes = CityWorldSimulation.titanWakeTarget(cpuFraction: s.cpuLoad)
        let bloom = world.wardSince.map { still ? 1 : window(world.beat - $0, 0, 1.15) } ?? 0
        f.golem = .init(runes: runes, birds: !ward && runes == 0 && p.golemBirds ? 2 : 0,
            ward: ward ? 1 : 0, center: l.wardCenter, radius: l.wardRadius,
            reasonText: ward ? "Moss Golem · warding the town" : runes > 0 ? "Moss Golem · charging CPU tethers" : "Moss Golem · slumbering",
            location: golem?.position(world.alpha), threat: threat, bloom: bloom)
        if let golem, golem.phase != .idle {
            let rolling = golem.phase == .rolling, striding = rolling || golem.phase == .returning
            let s = golem.prevS + (golem.s - golem.prevS) * world.alpha, dir = striding ? golem.lane.heading : golem.lane.tangent(s)
            f.golem.heading = atan2(dir.dy, dir.dx)
            f.golem.gait = striding ? .stride : working ? .kneel : .rest
            if striding, !still {
                // Route distance keeps the step continuous across lanes and frozen at a stop.
                let beat = Int((rolling ? golem.route.prefix(golem.edge) : golem.route.dropFirst(golem.edge + 1)).reduce(s) { $0 + $1.length } / 2) & 3
                f.golem.strideStep = beat == 0 ? 1 : beat == 2 ? -1 : 0 }
            if let plot = plots.first(where: { $0.id == golem.plot }) {
                f.golem.recoverySite = plot.footprint.cityCenter
                f.golem.reasonText = "Moss Golem · restoring \(plot.node.name)"
                f.golem.restoration = working ? window(world.beat - golem.since, 0, 2) : 0 } }
        let flight = show == .dragon ? dragonFlight * 0.807 : next.map { $0.age - handoffDelay }, path = l.dragonPath
        if let t = flight, path.length > 0 {
            let u = t / dragonFlight, (point, tangent) = path.sampleTangent(distance: path.length * u)
            var position = point, heading = atan2(tangent.dy, tangent.dx)
            // Sweep the actual handoff first, then bank toward the river route.
            if live, t < 22, let next, let plot = center(next.key) {
                func fly(_ seconds: Double) -> CGPoint {
                    let local = CGPoint(x: plot.x - 26 + 6 * seconds, y: plot.y + 12 - 2.8 * seconds), blend = Curve.ss(7, 22, seconds)
                    guard blend > 0 else { return local }
                    let pathPoint = path.sampleTangent(distance: path.length * seconds / dragonFlight).0
                    return CGPoint(x: local.x + blend * (pathPoint.x - local.x), y: local.y + blend * (pathPoint.y - local.y)) }
                position = fly(t)
                let ahead = fly(t + 0.05)
                heading = atan2(ahead.y - position.y, ahead.x - position.x) }
            f.dragon = .init(x: position.x, y: position.y, z: 26 + 1.6 * Motion.wave(t, hz: 0.11), heading: heading,
                wing: Motion.cycle(t * 0.85, period: 1), opacity: window(u, 0, 0.04) * (1 - window(u, 0.92, 1)),
                elapsed: t, reasonText: next.map { "Sky-Dragon · new build after job \($0.value.job)" } ?? "Sky-Dragon · gliding") }
        f.fairy = sites.fairyRing.map { .init(center: $0, glow: Curve.ss(0, 0.5, s.freeFraction) * max(0.35, p.fairyGlow),
            reasonText: free > 0 ? "Fairy Ring · \(free) \(free == 1 ? "GPU" : "GPUs") free" : "Fairy Ring · dormant · every GPU busy") }
        return f }
    static func shootingStars(date: Date, beat: Double, policy p: CityWorldPolicy, signals s: CityMythicSignals, showcase show: CityFantasyShowcase?, reduceMotion: Bool) -> [CityFantasyFrame.ShootingStar] {
        let staged = show == .meteor || show == .alien
        guard !reduceMotion || staged else { return [] }
        var stars: [CityFantasyFrame.ShootingStar] = []
        func star(_ slot: String, _ cycle: Int, _ t: Double) { guard (0..<1.1).contains(t) else { return }
            func seed(_ tag: String) -> Double { unitSeed("star\(tag)\(slot)#\(cycle)") }
            let u = seed(""), x = 0.12 + 0.76 * u, y = 0.04 + 0.16 * seed("y"), d = 0.10 + 0.08 * seed("l")
            stars.append(.init(start: .init(x: x, y: y), end: .init(x: x + (u < 0.5 ? d : -d), y: y + d * 0.42), progress: t / 1.1)) }
        if show == nil, !p.wet, p.night >= 0.35, let completed = s.completed {
            let age = date.timeIntervalSince(completed.at)
            if (0..<completionStarBurst).contains(age) {
                let cycle = Int(unitSeed(completed.jobID) * 1_000_000)
                for k in 0..<3 { star("done\(k)", cycle, age - Double(k) * 0.7) }
            }
        }
        guard staged || show == nil && p.shootingStars && s.freeGPUs > 0 else { return stars }
        let t = staged ? 4.5 : beat
        for (i, period) in [11.0, 17.0].prefix(staged || s.freeFraction >= 0.5 ? 2 : 1).enumerated() { let cycle = Int(floor(t / period))
            star("\(i)", cycle, t - Double(cycle) * period) }
        return stars } }
extension WorldSpace.Hazards {
struct Current: Sendable, Equatable { let site: CGPoint, strength: CGFloat
    func duckStation(_ station: CGFloat) -> CGFloat { station * (1 - strength * (1 - max(0, (site.y - 51) / 112))) }
    func position(_ p: CGPoint, bankClearance: CGFloat) -> CGPoint { let (s, x) = CityFantasyLayout.riverCoordinates(p)
        return (0...1).contains(s) && abs(p.y - site.y) < 17 ? position(station: s, lateral: x, bankClearance: bankClearance) : p }
    func position(station s: CGFloat, lateral x: CGFloat, bankClearance pad: CGFloat) -> CGPoint {
        let p = CGPoint(city: CityScape.riverPoint(s, lateral: x))
        guard strength > 0, (0...1).contains(s), abs(p.y - site.y) < 17 else { return p }
        let t = min(1, (17 - p.cityDistance(site)) / 10)
        guard t > 0 else { return p }
        let steer = max(-1, min(1, (x - CityFantasyLayout.riverCoordinates(site).lateral) / 2)), west = steer <= 0
        let half = CityScape.riverHalfWidth(s), lens = CityScape.riverIslandHalfLens(s), island = CityScape.riverIslandLateral
        let limit = west ? (lens > 0 && x > island + lens ? island + lens : -half) + pad : (lens > 0 && x < island - lens ? island - lens : half + CityScape.riverLagoonBulge(s)) - pad
        let shift = 4.8 * abs(steer) * strength * t * t * (3 - 2 * t)
        return .init(x: p.x + (west ? -min(shift, max(0, x - limit)) : min(shift, max(0, limit - x))), y: p.y) }
}
struct Notice: Sendable, Equatable { let center: CGPoint, radius: CGFloat
    init?(ufo: CityWorldDirector.UFOEvent) { guard ufo.visible, ufo.beam >= 0.18 else { return nil }
        (center, radius) = (ufo.worldCenter, 8 + 4 * ufo.beam) }
    func contains(_ point: CGPoint) -> Bool { center.cityDistance(point) <= radius } }
}
struct CityBlockPower {
    static func isIncident(_ state: String) -> Bool { guard let code = state.split(whereSeparator: { $0 == "+" || $0.isWhitespace }).first else { return false }
        return ["FAILED", "OUT_OF_MEMORY", "NODE_FAIL", "TIMEOUT"].contains(code.uppercased()) }
    struct Failure { let age: TimeInterval, still: Bool
        var arc: Bool { !still && (age < 0.24 || (0.46..<0.65).contains(age)) }
        var strength: Double { min(1, (18 - age) / 6) } }
    private(set) var sites: [String: SiteLifecycle] = [:]
    fileprivate var world: WorldSnapshot?
    private var failures: [String: Failure] = [:], interference: WorldSpace.Hazards.Notice?, tick = 0
    private(set) var abyssEdge: CGPoint?
    var revision: UInt64 { world?.field.powerRevision ?? 0 }
    init() {}
    init(world: WorldSnapshot, ruinTiers: [String: RuinTier], events: [StampedWorldEvent], date: Date,
         notice: WorldSpace.Hazards.Notice?, reduceMotion: Bool, sites: [String: SiteLifecycle], abyssEdge: CGPoint? = nil) {
        (self.world, self.sites, self.abyssEdge, interference) = (world, sites, abyssEdge, notice)
        for (id, site) in sites {
            guard let job = site.reopening else { continue }
            self.sites[id]?.work = job.progress(at: date, target: site.spare)
        }
        tick = notice == nil || reduceMotion ? 0 : Int(world.beat * 5)
        for e in events.reversed() { guard case let .jobFailedOrCancelled(_, ids, state) = e.event else { continue }
            let age = date.timeIntervalSince(e.date)
            guard (0..<18).contains(age), Self.isIncident(state) else { continue }
            for id in ids where failures[id] == nil && ruinTiers[id] == nil && !wear(for: id).shellLost { failures[id] = .init(age: age, still: reduceMotion) }
        } }
    func wear(for id: String) -> Wear { sites[id]?.surfaceWear ?? 0 }
    func economy(_ id: String) -> CityStateStyle.Economy { sites[id]?.economy ?? .none }
    func street(_ point: CGPoint) -> CityStateStyle.Economy {
        guard let field = world?.field, let i = field.index(point) else { return .none }
        let ordinal = Int(field.frontage[i])
        return ordinal == 0 ? .none : economy(field.plotIDs[ordinal - 1])
    }
    func admit(_ person: CityAgentFrame) -> Bool {
        if person.activity == .telemetry && person.state == .workRepair,
           let id = person.plotID, economy(id).recovering { return true }
        return street(.init(x: person.x, y: person.y)).admits(person.appearanceSeed)
    }
    func brownout(_ id: String) -> Bool { if wear(for: id) >= 0.10 || sites[id]?.health?.dark == true { return true }
        return world?.field.unpowered(id) ?? false }
    func failure(_ id: String) -> Failure? { failures[id] }
    func lampOut(_ p: CGPoint) -> Bool { if let field = world?.field, let i = field.index(p),
        field.power[i] == 0 || !street(p).liveLamp(CityBayer.rank(i % field.w, i / field.w)) { return true }
        guard interference?.contains(p) == true else { return false }
        let phase = (tick &+ Int(p.x * 13 + p.y * 7)) & 7
        return phase < 3 || phase == 5 } }
extension WorldState {
    mutating func updatePower() {
        for circuit in field.circuits { guard let first = circuit.cells.first else { continue }
            let live = plots[circuit.plotID].map { state in
                let slot = circuit.station.slot
                return state.pressure.health?.dark != true && state.buildings.indices.contains(slot) && state.buildings[slot].integrity > 0.3
            } == true && !circuit.stationCells.contains { field.fire[$0] >= 128 }
            let level: UInt8 = live ? UInt8((255 * (field.circuitGain[circuit.plotID] ?? 1)).rounded()) : 0
            guard field.power[first] != level else { continue }
            for i in circuit.cells { field.power[i] = level }
            field.powerRevision &+= 1 } } }
struct CityFantasySites: Sendable, Equatable {
    struct Landing: Sendable, Equatable { let center, target: CGPoint }
    static let fairyHalf: CGFloat = 1.25, craterHalf: CGFloat = 1.7, landingHalf: CGFloat = 1.6, siteGap: CGFloat = 0.5
    var fairyRing, crater: CGPoint?, landing: Landing?
    var footprints: [(name: String, rect: CGRect)] {
        [("fairy-ring", fairyRing, Self.fairyHalf), ("meteor-crater", crater, Self.craterHalf), ("alien-landing", landing?.center, Self.landingHalf)]
            .compactMap { name, center, half in center.map { (name, $0.citySquare(half)) } } }
    static func resolve(scape: CityScape, occupancy o: inout WorldSpace.Statics, groundBounds b: CGRect, intactMeadow: (CGRect) -> Bool = { _ in true }) -> Self {
        let safe = b.cityInset(4), plots = scape.plots, n = CGFloat(plots.count)
        let hub = plots.isEmpty ? b.cityCenter : CGPoint(x: plots.reduce(0) { $0 + $1.footprint.midX } / n, y: plots.reduce(0) { $0 + $1.footprint.midY } / n)
        func reserve(_ center: CGPoint, _ radii: some Sequence<CGFloat>, _ steps: Int, _ half: CGFloat, _ pad: CGFloat = 0) -> CGPoint? {
            for r in radii { for i in 0..<steps {
                let a = CGFloat(i) / CGFloat(steps) * 2 * .pi
                let p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r), rect = p.citySquare(half + pad)
                guard safe.contains(rect), intactMeadow(rect), o.isClear(rect: rect.cityInset(-siteGap), blockedBy: CityWorldDirector.meadowActivityBlockers) else { continue }
                o.register(rect: p.citySquare(half), tag: .activity)
                return p
            } }
            return nil }
        func rank(_ r: CGRect) -> (CGFloat, CGFloat, CGFloat) { (r.cityCenter.cityDistance(hub), r.minX, r.minY) }
        let woods = o.footprints.filter { $0.tag == .woodland }.sorted { rank($0.rect) < rank($1.rect) }
        var sites = Self()
        for wood in woods.prefix(400) {
            let r = wood.rect, reach = max(r.width, r.height) / 2 + fairyHalf + siteGap + 0.4
            sites.fairyRing = reserve(r.cityCenter, [reach, reach + 1.2], 8, fairyHalf)
            if sites.fairyRing != nil { break } }
        sites.landing = reserve(hub, stride(from: 12, through: 90, by: 3), 16, landingHalf).map { .init(center: $0, target: CityVehicleSystem.queueHead) }
        sites.crater = reserve(hub, stride(from: 10, through: 110, by: 2.5), 20, craterHalf, 0.6)
        return sites } }
struct CityCarcosaCourt: Sendable, Equatable { let plotID: String, center: CGPoint, floor: CGFloat, civic: Bool
    var footprint: CGRect { CityVoxelEldritch.theaterFootprint.offsetBy(dx: center.x, dy: center.y) }
    var paving: CGFloat { floor + CityVoxelEldritch.theaterDeckHeight }
    var throne: CGPoint { point(CityVoxelEldritch.kingOffset, 0) }
    func point(_ x: Int, _ y: Int) -> CGPoint { CityVoxelEldritch.theaterPoint(center, x, y) }
    init?(plot: CityPlot, world: CityWorldLayout, occupancy: WorldSpace.Statics) {
        (plotID, center, civic) = (plot.id, plot.footprint.cityCenter, plot.isCivic)
        floor = civic ? LandingSite(plot: plot).restingDeckZ : CityScale.plotSlabHeight
        let bounds = footprint.cityInset(-0.04)
        guard plot.footprint.contains(bounds),
              occupancy.isClear(rect: bounds, blockedBy: [.road, .avenue, .intersection, .bridge, .river]) else { return nil }
        if civic {
            guard floor > CanyonTerrain.waterZ, center.citySquare(CityVoxelProps.crashedIslandCourtRadius).contains(bounds) else { return nil }
        } else { guard world.podiumContains(bounds), world.valley?.intersects(bounds) != true else { return nil } } } }
struct CityFantasyLayout: Sendable {
    struct StudySpot: Sendable, Equatable { let node: Int, spot: CGPoint }
    let sites: CityFantasySites, studySpots: [StudySpot]
    var fairyStudySpots: [StudySpot] = [], cropStudySpots: [StudySpot] = []
    let dragonPath: CityWorldDirector.RouteMetrics, wardCenter: CGPoint, wardRadius: CGFloat, abyss: CGPoint?
    var abyssMonoliths: [CityAbyssMonolith] = [], abyssEdge, abyssWater: CGPoint?, carcosaCourts: [String: CityCarcosaCourt] = [:]
    static func make(scape: CityScape, staticPaths paths: CitySceneStaticPaths, graph: CityPathGraph,
        occupancy o: WorldSpace.Statics, roadCondition roads: CityRoadCondition?) -> Self {
        let world = paths.worldLayout, bounds = paths.groundWorldBounds, civic = scape.plots.filter(\.isCivic)
        func meadow(_ p: CGPoint, _ half: CGFloat) -> Bool { world.surface(for: p.citySquare(half), condition: roads) == .dryMeadowAboveValley }
        var sites = paths.placement.fantasy
        if let p = sites.fairyRing, !meadow(p, CityFantasySites.fairyHalf) { sites.fairyRing = nil }
        if let p = sites.crater, !meadow(p, CityFantasySites.craterHalf) { sites.crater = nil }
        if let p = sites.landing, !meadow(p.center, CityFantasySites.landingHalf) { sites.landing = nil }
        func study(_ center: CGPoint?) -> [StudySpot] { guard let center else { return [] }
            var spots: [StudySpot] = []
            for i in 0..<16 {
                let a = CGFloat(i % 8) / 8 * 2 * .pi + 0.3, r: CGFloat = i < 8 ? 2.35 : 3.3, clear = CityPathGraph.blockers, p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
                guard meadow(p, 0.3), o.isClear(point: p.cityPair, clearances: clear), let id = graph.nearestNode(to: p, kinds: [.park, .sidewalk, .apron]),
                      !spots.contains(where: { $0.node == id }) else { continue }
                let node = graph.nodes[id], start = CGPoint(x: node.x, y: node.y)
                guard start.cityDistance(p) < 14, o.isClear(segmentFrom: start, to: p, clearances: clear), roads?.closures.blocks(start, p) != true else { continue }
                spots.append(.init(node: id, spot: p))
                if spots.count == 3 { break } }
            return spots }
        let titan = CityVoxelTitan.resting.worldBox(at: CityVoxelTitan.center(in: bounds, civicPlots: civic)).footprint
        let water = CGPoint(city: CityScape.riverPoint(0.92, lateral: 0))
        let edge = CGPoint(x: min(bounds.maxX - 27, max(bounds.minX + 27, water.x)), y: bounds.maxY), abyss = CGPoint(x: edge.x, y: edge.y + 7)
        let rocks = [-25.0, -18, 19, 27].enumerated().map { i, dx in
            CityAbyssMonolith(variant: i, center: .init(x: edge.x + dx, y: edge.y + 1.5 + Double(i % 2) * 2)) }
        let district = scape.plots.lazy.filter { !$0.isCivic }.reduce(CGRect.null) { $0.union($1.footprint) }
        let town = (district.isNull ? bounds : district).cityCenter, field = sites.crater ?? CGPoint(x: bounds.maxX - 32, y: bounds.maxY - 35)
        return .init(sites: sites, studySpots: study(sites.crater), fairyStudySpots: study(sites.fairyRing), cropStudySpots: study(sites.landing?.center),
            dragonPath: .init([(town.x - 46, town.y + 26), town.cityPair, (town.x + (field.x - town.x) * 0.52 + 10, town.y + (field.y - town.y) * 0.52 - 10),
                field.cityPair, (field.x + 38, field.y - 12)]), wardCenter: titan.cityCenter, wardRadius: hypot(titan.width, titan.height) * 0.31 + 1.5,
            abyss: abyss, abyssMonoliths: rocks, abyssEdge: edge, abyssWater: water, carcosaCourts: Dictionary(uniqueKeysWithValues:
                scape.plots.compactMap { plot in CityCarcosaCourt(plot: plot, world: world, occupancy: o).map { (plot.id, $0) } })) }
    static func riverCoordinates(_ p: CGPoint) -> (s: CGFloat, lateral: CGFloat) { let s = (p.y - 28) / 112
        return (s, p.x - CityScape.riverCenter(s).x) }
    func eldritchViolations(bounds: CGRect) -> [String] {
        abyss.map { $0.y > bounds.maxY ? [] : ["cthulhu: intersects the world slab"] } ?? ["cthulhu: no abyss site"] } }
extension CityWorldDirector {
    struct Tint: Equatable, Sendable { let red, green, blue, opacity: Double
        var color: Color { Color(red: red, green: green, blue: blue).opacity(opacity) } }
    struct RouteMetrics: Equatable, Sendable {
        struct Segment: Equatable, Sendable { let startX, startY, endX, endY, length, prefixLength: CGFloat
            var tangent: CGVector { .init(dx: endX - startX, dy: endY - startY) } }
        let segments: [Segment], length: CGFloat
        private let fallback: CGPoint
        init(_ points: CityLine) { var path = [Segment](), total: CGFloat = 0
            path.reserveCapacity(max(0, points.count - 1))
            for (a, b) in points.cityEdges { let d = hypot(b.0 - a.0, b.1 - a.1)
                guard d > 0 else { continue }
                path.append(.init(startX: a.0, startY: a.1, endX: b.0, endY: b.1, length: d, prefixLength: total))
                total += d }
            (segments, length, fallback) = (path, total, points.first.map(CGPoint.init(city:)) ?? .zero) }
        func sample(distance: CGFloat) -> (x: CGFloat, y: CGFloat) { sampleTangent(distance: distance).0.cityPair }
        func projection(of p: CGPoint) -> CGFloat { var closest = CGFloat.infinity, result: CGFloat = 0
            for leg in segments { let x = p.x - leg.startX, y = p.y - leg.startY, d = leg.tangent
                let t = ((x * d.dx + y * d.dy) / (leg.length * leg.length)).clamped(to: 0...1)
                let dx = x - t * d.dx, dy = y - t * d.dy, squared = dx * dx + dy * dy
                if squared < closest { (closest, result) = (squared, leg.prefixLength + t * leg.length) } }
            return result }
        func sampleTangent(distance: CGFloat) -> (CGPoint, CGVector) { guard !segments.isEmpty else { return (fallback, .init(dx: 1, dy: 0)) }
            let d = min(max(0, distance), length)
            var lo = 0, hi = segments.count - 1
            while lo < hi { let mid = (lo + hi) / 2, leg = segments[mid]
                if leg.prefixLength + leg.length < d { lo = mid + 1 } else { hi = mid } }
            let s = segments[lo], a = CGPoint(x: s.startX, y: s.startY)
            return (a.cityShift(s.tangent, (d - s.prefixLength) / s.length), s.tangent) } }
    struct Balloon: Equatable, Sendable { let x, y, z, bob: CGFloat, tint: Tint, celebration: Double
        var wind = 0.0, sway: CGFloat = 0, burner = 0.0, burnerProgress: Double? }
    struct Spark: Equatable, Sendable { let x, y, z, radius: CGFloat, opacity: Double, tint: Tint }
    static func balloon(date: Date, beat t: Double, reduceMotion still: Bool, celebration: Double = 0, wind: Double = 0, burnerSince: Date? = nil) -> Balloon {
        let gust = min(1, max(0, wind)), base = Motion.cycle(t, period: 70) / 70
        let p = still ? 0.4 : base + 0.5 * gust * sin(base * 2 * .pi) / (2 * .pi), sway = still ? 0 : Motion.wave(t, hz: 0.1 + gust * 0.064) * gust
        let burst = CityWorldSimulation.eventProgress(since: burnerSince, duration: 3.2, at: date), climb = burst.map { pow(sin($0 * .pi), 0.75) } ?? 0
        let tint = still || Int(floor(t / 70)).isMultiple(of: 2) ? Tint(red: 1, green: 0.58, blue: 0.24, opacity: 0.92) : Tint(red: 0.96, green: 0.34, blue: 0.28, opacity: 0.92)
        return .init(x: -10 + 180 * p, y: 110 - 60 * p, z: 20 + (still ? 0 : 5.5 * climb), bob: still ? 0 : 2 * sin(p * .pi * 6) + sway * 0.8,
            tint: tint, celebration: min(1, max(0, celebration)), wind: gust, sway: sway, burner: burst.map { min(1, (1 - $0) * 2.4) } ?? 0, burnerProgress: burst)
    }
    static func fireflies(plotID id: String, anchor a: (x: CGFloat, y: CGFloat), count: Int, beat t: Double, reduceMotion still: Bool) -> [Spark] {
        return (0..<max(0, count)).map { i in
            func seed(_ tag: String) -> Double { unitSeed("\(id):firefly\(tag):\(i)") }
            let s = seed(""), angle = (still ? s : Motion.cycle(t * (0.35 + s * 0.4) + s * 7, period: 1)) * .pi * 2
            let blink = still ? 0.7 : 0.35 + 0.65 * pow(0.5 + 0.5 * Motion.wave(t, hz: 0.35 + s * 0.32, phase: s * 20), 2)
            return .init(x: a.x + cos(angle) * (1.2 + seed("-orbit-x") * 1.6), y: a.y + sin(angle * 1.3) * (0.9 + seed("-orbit-y") * 1.2),
                z: 0.9 + (0.5 + 0.5 * sin(angle * 2 + s * 9)), radius: 0.14, opacity: blink, tint: .init(red: 0.78, green: 0.98, blue: 0.52, opacity: blink)) }
    }
    static func searchlightAngle(plotID: String, beat: Double) -> Angle {
        .radians(-0.85 + Motion.wave(beat, hz: 1 / 14, phase: unitSeed("\(plotID):searchlight") * .pi * 2) * 0.7) }
    enum ActivityKind: Int, CaseIterable, Sendable { case picnic, kite, dogWalk, ballGame, gardening
        var extent: CGRect { activities[rawValue].extent }
        var activity: CityAgentActivity { activities[rawValue].activity }
        var cast: [ActivitySeat] { activities[rawValue].cast }
        var includesPet: Bool { cast.contains { $0.role == .corgi } }
        func footprint(x: CGFloat, y: CGFloat) -> CGRect { extent.offsetBy(dx: x, dy: y) }
        func motion(plot: String, role: AgentArchetype) -> CityActivityCitizen.Choreography {
            switch self {
            case .kite: .kite(phase: Double(cityStableByteHash("\(plot)-kite").magnitude % 7))
            case .dogWalk: .orbit(phase: Double(cityStableByteHash("\(plot)-dog") % 13), lead: role == .corgi ? CityRenderer.dogWalkLead : 0, spread: role == .corgi ? CityRenderer.dogWalkSpread : 1)
            default: .fixed } } }
    struct ActivitySeat: Sendable { let id: String, state: AgentState, reason: String
        var x: CGFloat = 0, y: CGFloat = 0, heading: AgentHeading = .se, role: AgentArchetype = .visitor, owner: String? }
    private static let activities: [(activity: CityAgentActivity, extent: CGRect, cast: [ActivitySeat])] = [
        (.picnic, .init(x: -0.85, y: -0.75, width: 1.7, height: 1.95), CityRenderer.picnicSitters.enumerated().map { i, s in
            .init(id: "sitter-\(i)", state: .sit, reason: "Picnicking on the lawn", x: s.dx, y: s.dy, heading: .from(dx: s.faceX, dy: -s.dy))
        } + [.init(id: "corgi", state: .sit, reason: "Sitting beside the picnic", x: CityRenderer.picnicCorgiOffset.x, y: CityRenderer.picnicCorgiOffset.y, role: .corgi, owner: "sitter-0")]),
        (.kite, CGPoint.zero.citySquare(0.45), [.init(id: "flyer", state: .idle, reason: "Flying a kite")]),
        (.dogWalk, .init(x: -1.25, y: -0.92, width: 2.5, height: 1.84), [.init(id: "owner", state: .walk, reason: "Walking the corgi"),
            .init(id: "corgi", state: .walk, reason: "Trotting beside their owner", role: .corgi, owner: "owner")]),
        (.ballGame, .init(x: -1.5, y: -0.4, width: 3, height: 0.8), [.init(id: "player-0", state: .idle, reason: "Playing catch", x: -CityRenderer.ballGameReach),
            .init(id: "player-1", state: .idle, reason: "Playing catch", x: CityRenderer.ballGameReach, heading: .nw)]),
        (.gardening, .init(x: -0.35, y: -0.35, width: 1.4, height: 0.8), [.init(id: "gardener", state: .work, reason: "Tending the garden")])]
    struct ActivityScene: Equatable, Sendable { let kind: ActivityKind, x, y: CGFloat
        var z: CGFloat = 0
        var footprint: CGRect { kind.footprint(x: x, y: y) } }
    static let plotSlabHeight = CityScale.plotSlabHeight, activityMargin: CGFloat = 1, plotCurbLaneDepth: CGFloat = 1.6
    static func activityKind(plotID: String) -> ActivityKind { let kinds = ActivityKind.allCases
        return kinds[min(kinds.count - 1, Int(unitSeed("\(plotID)-activity") * Double(kinds.count)))] }
    static let plazaActivityBlockers: Set<WorldSpace.Statics.Tag> = [.road, .avenue, .parkingLot, .parkingDriveway, .building, .shop, .tree, .lamp, .lotCorner, .prop, .fixture, .parkedCar, .activity]
    static let meadowActivityBlockers = plazaActivityBlockers.subtracting([.lotCorner]).union([.river, .bridge, .plot, .woodland, .intersection, .campground, .campClearing, .terrain])
    static func activityScene(for plot: CityPlot, occupancy o: WorldSpace.Statics, groundBounds: CGRect?) -> ActivityScene? {
        guard !plot.isCivic else { return nil }
        let k = activityKind(plotID: plot.id), e = k.extent, b = plot.footprint, gap = activityMargin, seed = unitSeed("\(plot.id)-activity-corner")
        func scene(_ x: CGFloat, _ y: CGFloat, _ slab: Bool = false) -> ActivityScene? {
            let rect = k.footprint(x: x, y: y)
            guard slab || groundBounds?.cityInset(3).contains(rect) != false, o.isClear(rect: rect.cityInset(slab ? -0.4 : -gap), blockedBy: slab ? plazaActivityBlockers : meadowActivityBlockers) else { return nil }
            return .init(kind: k, x: x, y: y, z: slab ? plotSlabHeight : 0) }
        for extra: CGFloat in [0, 3, 5, 7, 9] { let reach = gap + extra
            for edge in 0..<4 { for i in 0..<3 {
                let t: CGFloat = [0.3, 0.55, 0.8][(Int(seed * 3) + i) % 3], x = edge == 1 ? b.maxX + reach - e.minX : edge == 3 ? b.minX - reach - e.maxX : b.minX + b.width * t
                let y = edge == 0 ? b.maxY + reach - e.minY : edge == 2 ? b.minY - reach - e.maxY : b.minY + b.height * t
                if let site = scene(x, y) { return site }
            } }
            let w = b.width - gap - gap, h = b.height - gap - plotCurbLaneDepth
            guard extra == 0, w >= e.width, h >= e.height else { continue }
            let x = b.minX + gap - e.minX, y = b.minY + gap - e.minY, r = b.minX + gap + w - e.maxX, d = b.minY + gap + h - e.maxY
            let mx = (x + r) / 2, my = (y + d) / 2, slab = [(x, d), (r, d), (mx, d), (r, my), (x, my), (x, y), (r, y), (mx, y)]
            for i in slab.indices { let (a, b) = slab[(Int(seed * 8) + i) % 8]
                if let site = scene(a, b, true) { return site } } }
        return nil }
    enum KaijuState: Equatable, Sendable { case meadowLounge, heatPatrol, roarSalute, stormFlinch }
    struct KaijuPose: Equatable, Sendable { let x, y, heading: CGFloat
        var bob: CGFloat, step: CGFloat = 0.31, stride: CGFloat = 0.2, tailPhase: CGFloat = 1.1, roar: CGFloat = 0, liveliness: CGFloat = 1
        var state: KaijuState = .meadowLounge, dorsalCharge = 0.0, roarProgress: Double?, reasonText = "Lounging by the river", skyBeam: CGFloat = 0, glance = 0
        var target: CGPoint?, strike: BuildingID?, targetZ: CGFloat = 0, travelYaw: CGFloat? = nil
        var strikeFocus: CGPoint { guard let target else { return IsoProjection.project(x, y, CityScale.kaijuHeight * 0.5) }
            let hit = IsoProjection.project(target.x, target.y, targetZ), body = CityVoxelKaiju.bounds(self, still: true)
            return body.union(CGRect(origin: hit, size: .zero)).cityCenter
        } }
    struct KaijuHabitat: Sendable { let corridor: RouteMetrics, reserve: CGRect?
        init(bounds b: CGRect, occupancy o: WorldSpace.Statics, around town: CGPoint, excluding wards: [CGRect]) {
            let meadow = meadowActivityBlockers.subtracting([.lamp, .intersection, .parkedCar])
            let solid: Set<WorldSpace.Statics.Tag> = [.building, .shop, .tree, .river, .bridge, .terrain, .fixture]
            // Leave a field-cell margin around the actual walking hips as well
            // as the resting silhouette. Plant scenery around this reservation.
            let foot = CityVoxelKaiju.worldBox(.init(x: 0, y: 0, heading: -1, bob: 0), still: true).footprint
                .union(CGPoint.zero.citySquare(CityScale.kaijuRadius)).cityInset(-2)
            for tags in [meadow, solid] {
                let blockers = WorldSpace.Statics.TagTable(tags)
                for walk: CGFloat in [5, 0] {
                    let sweep = foot.union(foot.offsetBy(dx: 0, dy: walk))
                    var best: (p: CGPoint, hull: CGRect, distance: CGFloat)?
                    func consider(_ p: CGPoint) {
                        let distance = p.cityDistance(town)
                        guard distance < (best?.distance ?? .infinity) else { return }
                        let hull = sweep.offsetBy(dx: p.x, dy: p.y)
                        guard b.contains(hull), !wards.contains(where: hull.intersects), o.isClear(hull, against: blockers) else { return }
                        best = (p, hull, distance)
                    }
                    // Sample the banks and the larger dry shoulders beyond the
                    // river's endpoints; the atlas can grow well past its river.
                    for bank in CityScape.riverStations {
                        for gap in stride(from: CGFloat(6), through: 48, by: 2.5) {
                            consider(.init(x: bank.x + bank.east + gap, y: bank.y))
                            consider(.init(x: bank.x + bank.west - gap, y: bank.y))
                        }
                    }
                    for y in stride(from: b.minY - sweep.minY, through: b.maxY - sweep.maxY, by: 4) {
                        for x in stride(from: b.minX - sweep.minX, through: b.maxX - sweep.maxX, by: 4) {
                            consider(.init(x: x, y: y))
                        }
                    }
                    if let best {
                        corridor = .init([best.p.cityPair, (best.p.x, best.p.y + walk)])
                        reserve = best.hull
                        return
                    }
                }
            }
            (corridor, reserve) = (.init([]), nil) } }
    struct KaijuLure: Equatable, Sendable { let plotID, reasonText: String
        static func hottest(in scape: CityScape, mood: ClusterMood) -> Self? {
            var score: Float = 0, best: Self?
            for p in scape.plots {
                if let node = mood.nodesByPlotID[p.id] { consider(p, node, score: &score, best: &best) }
            }
            return best }
        static func consider(_ p: CityPlot, _ node: NodeMood, burn: DurationIntegrator = .init(), score: inout Float, best: inout Self?) {
            guard !p.isCivic, p.node.acceptsAllocations, node.isHot else { return }
            let reading = node.slotTelemetry, history = ClusterPressure.thermalHistory(p.node) != nil
            guard history || reading?.isDeviceReading == true else { return }
            let heat = node.activity.heat
            // A sustained burn breaks ties between currently hot devices. Cold history
            // alone cannot keep a cooled facade under attack.
            let weight = heat * Float(1 + 0.15 * burn.blend(tau: 900))
            guard weight > score else { return }
            func label(_ value: Double?, _ unit: String) -> String? {
                guard let value, value.isFinite else { return nil }
                return "\(value.formatted(.number.precision(.fractionLength(0))))\(unit)"
            }
            let detail = history ? "30m heat \(Int((100 * heat).rounded()))%" : [
                label(reading?.temperatureCelsius, "°C"), label(reading?.powerWattsPerDevice, " W")
            ].compactMap { $0 }.joined(separator: " · ")
            (score, best) = (weight, .init(plotID: p.id, reasonText: "Thermal beast · \(p.node.name) · \(detail)")) } }
    struct KaijuSalute: Equatable, Sendable { static let duration = 2.6
        let start: Date, reasonText: String }
    enum UFOBeamTint: Sendable { case cyan, marigold, amber
        var rgb: UInt32 {
            switch self { case .cyan: CityStateStyle.Pigment.work.enamel; case .marigold: CityStateStyle.Pigment.gold.enamel; case .amber: CityStateStyle.Pigment.wait.enamel }
        }
        var pigment: RGB { RGB(r: Double((rgb >> 16) & 255), g: Double((rgb >> 8) & 255), b: Double(rgb & 255)) } }
    struct UFOEvent: Equatable, Sendable { let x, y, altitude, beam: CGFloat
        var tint: UFOBeamTint = .cyan, reasonText = "", visible = true
        static let absent = Self(x: 0, y: 0, altitude: 0, beam: 0, visible: false)
        var worldCenter: CGPoint { CGPoint(x: x, y: y) }
        var projectedCenter: CGPoint { IsoProjection.project(x, y, altitude) }
        var groundLight: CityPixelLight { let d = Float(CityScale.groundTexelsPerWorldUnit)
            return .init(position: SIMD3(Float(x), Float(y), 3.5) * d, color: tint.rgb, radius: (6 + 3 * Float(beam)) * d, intensity: 1.45 * Float(beam)) }
    }
    static func unitSeed(_ value: String) -> Double { let hash = value.utf8.reduce(UInt64(1_469_598_103_934_665_603)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return Double(hash % 1_000_000) / 1_000_000 } }
extension WeatherTier {
    init(storm: Double) { self = storm < 0.25 ? .calm : storm < 0.5 ? .active : storm < 0.75 ? .surge : .storm }
}
struct CityWorldPolicy: Equatable, Sendable { static let rainTier: WeatherTier = .surge, highWind = 0.85
    let night: Double, wet, balloonsFlying: Bool, pedestrianHurryFactor, lawnLeisureOpacity, cafePatronOpacity, campfireIntensity, fairyGlow: Double
    let campersOutside, birdsActive, rowboatActive, pedestrianUmbrellas, scaffoldWorkersActive, scaffoldWorkLampsOn: Bool
    /// Darkness folds night and rain into one continuous input; the headlamp level ramps from it (W37 §9.3).
    let darkness, headlightLamp: Double
    let shootingStars, zombieHour, golemBirds: Bool
    var kitesFlying: Bool { balloonsFlying && lawnLeisureOpacity > 0 }
    init(night: Double, weatherTier tier: WeatherTier, storm: Bool, wind: Double) {
        let n = min(max(night, 0), 1), rain = storm || tier >= Self.rainTier, clear = !rain && tier <= .active, severe = storm || tier == .storm
        (self.night, wet, balloonsFlying, birdsActive, pedestrianUmbrellas) = (n, rain, !rain && wind <= Self.highWind, !rain && n < 0.45, rain)
        (campersOutside, rowboatActive, scaffoldWorkersActive, scaffoldWorkLampsOn) = (!rain, !rain, !severe && n < 0.6, n >= 0.25 || severe)
        darkness = Self.darkness(night: n, wet: rain)
        headlightLamp = max(Curve.ss(0.10, 0.45, darkness), rain ? 0.25 : 0)
        (shootingStars, zombieHour, golemBirds) = (clear && n >= 0.75, n >= 0.6, clear && n < 0.6)
        (pedestrianHurryFactor, lawnLeisureOpacity) = (storm ? 1.6 : rain ? 1.35 : 1, rain ? 0 : 1 - Curve.ss(0.52, 0.72, n))
        (cafePatronOpacity, campfireIntensity) = rain ? (0, 0.22) : (1 - 0.75 * Curve.ss(0.75, 0.85, n), 0.55 + 0.45 * Curve.ss(0.2, 0.5, n))
        fairyGlow = Curve.ss(0.4, 0.75, n) * (rain ? 0.45 : 1) }
    init(sample: CityPalette.Sample, weatherTier: WeatherTier, storm: Bool, wind: Double) {
        self.init(night: sample.night, weatherTier: weatherTier, storm: storm, wind: wind) }
    static func darkness(night: Double, wet: Bool) -> Double { min(1, max(0, night) + (wet ? 0.25 : 0)) }
    func permitsScaffoldWork(brownout: Bool) -> Bool { scaffoldWorkersActive && !brownout }
}

import Foundation
import SwiftUI
struct CityWorldDirectives {
    let fantasy: CityFantasyFrame, kaiju: CityWorldDirector.KaijuPose, ufo: CityWorldDirector.UFOEvent
    let balloon: CityWorldDirector.Balloon, focalPoint, focalGroundPoint: CGPoint?, panicSources: [CGPoint]
    let panicElapsed: TimeInterval?, celebrationPulse: Double, celebrationElapsed: TimeInterval?
    let ruinTiers: [String: RuinTier], telemetry: CityTelemetryDirectives, power: CityBlockPower
    let hazards: CityPedestrianHazards, ufoNotice: CityUFOGroundNotice?, riverAvoidance: CityRiverAvoidance?
    let shroud: Bool
    var sites: [String: SiteLifecycle] { power.sites }
}
enum CityFantasyShowcase: String, CaseIterable, Sendable { case alien, meteor, zombies, kaijuBeam = "kaiju-beam", golemWard = "golem-ward", dragon, cthulhu, yellowKing = "yellow-king", eldritch }
enum CityFantasyKind: String, CaseIterable, Sendable { case cthulhu, yellowKing, meteor, dragon, alien, zombie, fairyRing }
struct CityFantasyFrame: Sendable, Equatable {
    enum Emote: Sendable, Equatable { case question, alarm }
    struct Actor: Sendable, Equatable { var x, y, z, heading: CGFloat, phase: Double, opacity = 1.0, emote: Emote?, walking = false }
    struct AlienVisit: Sendable, Equatable { let landing: CityFantasySites.Landing, ufo: CityWorldDirector.UFOEvent, beam: Double, scouts: [Actor], elapsed: Double
        var reasonText = "" }
    struct CropCircle: Sendable, Equatable { let center: CGPoint, opacity: Double }
    struct Meteor: Sendable, Equatable { let site: CGPoint, fall, impact: Double?, crater, heat, reentrySmoke, steam, elapsed: Double
        var grand = false, reasonText = "", plotID: String? = nil, handoff = false }
    struct ShootingStar: Sendable, Equatable { let start, end: CGPoint, progress: Double }
    struct Kaiju: Sendable, Equatable { var skyBeam: CGFloat = 0, charge = 0.0, reasonText: String?, target: CGPoint?, scorch = 0.0 }
    struct Golem: Sendable, Equatable {
        var runes = 0.0, birds = 0, ward = 0.0, center: CGPoint = .zero, radius: CGFloat = 0, reasonText: String?
        var location, recoverySite, threat: CGPoint?
        var restoration = 0.0, heading: CGFloat?, mossSites: [CGPoint] = []
    }
    struct Cthulhu: Sendable, Equatable {
        enum Stage: Sendable, Equatable { case stirring, risen }
        let site: CGPoint, stage: Stage, rise, clock: Double, reasonText: String
        var monoliths: [CityAbyssMonolith] = [], edge, water: CGPoint? }
    struct YellowKing: Sendable, Equatable {
        let court: CityCarcosaCourt, intensity, clock: Double, reasonText: String
        var plotID: String { court.plotID }
        var x: CGFloat { court.center.x }
        var y: CGFloat { court.center.y }
        var z: CGFloat { court.paving + 0.28 + 0.10 * sin(clock * 1.3) }
        var floor: CGFloat { court.floor }
        var footprint: CGRect { court.footprint }
    }
    struct Dragon: Sendable, Equatable { let x, y, z, heading: CGFloat, wing, opacity: Double
        var elapsed = 0.0, reasonText = "" }
    struct FairyRing: Sendable, Equatable { let center: CGPoint, glow: Double
        var reasonText = "" }
    var alien: AlienVisit?, cropCircle: CropCircle?, meteors: [Meteor] = [], stars: [ShootingStar] = [], doomsday = false
    var meteor: Meteor? { meteors.first }
    var kaiju = Kaiju(), golem = Golem(), dragon: Dragon?, fairy: FairyRing?, cthulhu: Cthulhu?, yellowKing: YellowKing?
    var zombieReasonText = "", startle: [CGPoint] = [], startleReason = "", studySite: CGPoint?
    var outbreaks: [String: Double] = [:]
    static let empty = Self()
    var hasEldritch: Bool { cthulhu != nil || yellowKing != nil || !zombieReasonText.isEmpty }
    var isQuiet: Bool { alien == nil && cropCircle == nil && meteor == nil && stars.isEmpty && !hasEldritch && kaiju.skyBeam == 0 && golem.ward == 0 && dragon == nil }
    func reasonText(for kind: CityFantasyKind) -> String? {
        let text: String? = switch kind {
        case .cthulhu: cthulhu?.reasonText
        case .yellowKing: yellowKing?.reasonText
        case .meteor: meteor?.reasonText
        case .dragon: dragon?.reasonText
        case .alien: alien?.reasonText
        case .zombie: zombieReasonText
        case .fairyRing: fairy?.reasonText
        }
        return text?.isEmpty == false ? text : nil
    }
}
// The observation is reduced once; event memory can then age without rescanning the cluster.
struct CityMythicSignals: Equatable, Sendable {
    enum FaultKind: String, Sendable, Equatable { case drained, down, maint, failedJob, lease }
    struct Finish: Equatable, Sendable { let job: JobBeat, handoff: Bool }
    struct Recovery: Equatable, Sendable { let plotID: String, tier: RuinTier, at: Date }
    struct Fault: Equatable, Sendable { let kind: FaultKind, plotID: String?, label: String
        var at: Date? }
    struct HotGPU: Equatable, Sendable { let plotID, node: String, celsius: Double }
    struct JobBeat: Equatable, Sendable { let jobID, user: String, gpus: Int, own: Bool, plotIDs: [String], at: Date }
    static let memory: TimeInterval = 1_800
    var totalGPUs = 0, usedGPUs = 0, pendingGPU = 0, load = 0.0, tier: WeatherTier = .calm, utilization: Double?
    var ownJobs = 0, hot: [HotGPU] = [], faults: [Fault] = [], ruinTiers: [String: RuinTier] = [:]
    var repairPlots = Set<String>(), ruinAprons: [CGRect] = [], circuits = CityBlockPower.Circuits()
    var busiestHost: String?, firstFreeGPU: CGPoint?, ownMilestone: Date?, started, completed: JobBeat?, queuedAt: Date?, leaseMinutes: Int?, leaseAt: Date?
    var finishes: [String: Finish] = [:], recoveries: [String: Recovery] = [:]
    var thermal: CityWorldDirector.KaijuLure?, cpuLoad = 0.0, shroud = false
    var freeGPUs: Int { max(0, totalGPUs - usedGPUs) }
    var freeFraction: Double { totalGPUs > 0 ? Double(freeGPUs) / Double(totalGPUs) : 0 }
    var hottest: HotGPU? { hot.max { $0.celsius < $1.celsius } }
    static func make(scape: CityScape, mood: ClusterMood, vitals v: ClusterVitals, identity: ClusterIdentity, events: [StampedWorldEvent], date: Date, sites: [String: SiteLifecycle]? = nil) -> Self {
        var s = Self(totalGPUs: v.totalGPUs, usedGPUs: v.usedGPUs, pendingGPU: mood.pendingGPU, load: mood.load, tier: mood.tier)
        var sum = 0.0, count = 0, own = Set<String>(), faults: [String: (tier: RuinTier, index: Int)] = [:]
        for p in scape.plots {
            let id = p.id, host = p.node.name, tier = sites.map { $0[id]?.health } ?? RuinTier.tier(for: p)
            if id == v.busiestPlotID { s.busiestHost = host }
            if !p.isCivic {
                if p.mode == .vacant, tier == nil, s.firstFreeGPU == nil { s.firstFreeGPU = p.footprint.cityCenter }
                if let c = mood.slotTelemetry(plotID: id)?.temperatureCelsius, c.isFinite, c >= ClusterMood.hotTemperatureCelsius { s.hot.append(.init(plotID: id, node: host, celsius: c)) }
                if let u = mood.nodesByPlotID[id]?.utilization, u.isFinite { (sum, count) = (sum + u, count + 1) }
                for job in p.node.jobs where job.state == "RUNNING" && identity.isOwn(job.user) { own.insert(job.id) }
            }
            guard let tier else { continue }
            s.ruinTiers[id] = tier
            if tier.dark {
                let apron = CityVoxelRuins.apron(of: p)
                s.ruinAprons.append(apron)
                if !p.isCivic { s.circuits.add(apron, tier: tier) }
            }
            let prior = faults[host], index = prior?.index ?? s.faults.count
            if let prior, prior.tier >= tier { continue }
            let kind: FaultKind = tier == .collapsed ? .down : tier == .abandoned ? .drained : .maint
            let label = tier == .quarantined ? "quarantined" : kind.rawValue
            let fault = Fault(kind: kind, plotID: id, label: "\(host) \(label)")
            if prior == nil { s.faults.append(fault) } else { s.faults[index] = fault }
            faults[host] = (tier, index)
        }
        (s.ownJobs, s.utilization) = (own.count, count > 0 ? sum / Double(count) : nil)
        return events.isEmpty ? s : s.applying(events: events, date: date)
    }
    func applying(events: [StampedWorldEvent], date: Date, leases: CityLeaseLedger? = nil) -> Self {
        var s = self, failed = Set<String>()
        for e in events.reversed() {
            let at = e.date, age = date.timeIntervalSince(at)
            guard (0...Self.memory).contains(age) else { continue }
            switch e.event {
            case let .jobStarted(job, ids, _, own), let .jobCompleted(job, ids, true, own, _):
                let key: WritableKeyPath<Self, JobBeat?> = if case .jobStarted = e.event { \.started } else { \.completed }
                if s[keyPath: key] == nil { s[keyPath: key] = .init(jobID: job.id, user: job.user, gpus: max(1, job.requestedGPUCount ?? ids.count), own: own, plotIDs: ids, at: at) }
                if own, s.ownMilestone == nil { s.ownMilestone = at }
            case let .jobFailedOrCancelled(job, ids, state) where CityBlockPower.isIncident(state) && failed.insert(job.id).inserted:
                if age < CityBlockPower.repairDuration { s.repairPlots.formUnion(ids) }
                if age < CityWorldDirector.cropCircleLife { s.faults.append(.init(kind: .failedJob, plotID: ids.first, label: "job \(job.id) \(state.uppercased())", at: at)) }
            case let .nodeStateChanged(id, _, .drain, _):
                if let i = s.faults.firstIndex(where: { $0.plotID == id && ($0.kind == .down || $0.kind == .drained) && $0.at == nil }) {
                    s.faults[i].at = at
                }
            case let .jobQueued(job) where s.queuedAt == nil && (job.requestedGPUCount ?? 0) > 0: s.queuedAt = at
            case let .leaseExpiring(id, plot, seconds) where s.leaseAt == nil:
                let left = leases.map { $0.entries[id]?.warning(at: date)?.timeIntervalSince(date) ?? 0 } ?? Double(seconds) - age
                guard left > 0 else { continue }
                let minutes = max(1, Int(ceil(left / 60)))
                (s.leaseAt, s.leaseMinutes) = (at, minutes)
                s.faults.append(.init(kind: .lease, plotID: plot, label: "lease exp \(minutes)m", at: at))
            default: break
            }
        }
        return s
    }
}
struct CitySkyOmens: Equatable, Sendable {
    let abyss: CityFantasyFrame.Cthulhu.Stage?, carcosa, doomsday: Bool
    init(frame: CityFantasyFrame) { (abyss, carcosa, doomsday) = (frame.cthulhu?.stage, frame.yellowKing != nil, frame.doomsday) }
    init(signals s: CityMythicSignals, showcase: CityFantasyShowcase?) {
        let dead = s.faults.count { $0.kind == .down || $0.kind == .drained }
        if let showcase {
            abyss = showcase == .cthulhu || showcase == .eldritch ? .risen : nil
            carcosa = dead > 0 && (showcase == .yellowKing || showcase == .eldritch)
            doomsday = showcase == .eldritch && s.tier == .storm
        } else {
            carcosa = dead > 0
            doomsday = dead >= 2
            abyss = s.totalGPUs > 0 && s.freeFraction <= 0.10 && s.pendingGPU >= 4 ? .risen : nil
        }
    }
    static let moons = [CGPoint(x: 0.147, y: 0.114), CGPoint(x: 0.201, y: 0.079)]
    static let blackStars = [(CGFloat(0.064), CGFloat(0.12)), (0.102, 0.066), (0.222, 0.148), (0.266, 0.109),
        (0.74, 0.067), (0.824, 0.136), (0.868, 0.099), (0.942, 0.182)].map(CGPoint.init(city:))
    func blackStarVisibility(night: Double) -> Double { doomsday ? 1 : carcosa ? min(1, max(0, (night - 0.3) / 0.55)) : 0 }
    static func lightning(_ time: TimeInterval) -> Double { let p = time.truncatingRemainder(dividingBy: 13.7)
        return max(0, 1 - abs(p - 0.16) * 6, 0.57 - abs(p - 0.48) * 4) }
}
enum CityWorldDirector {
    struct Sky {
        let policy: CityWorldPolicy, signals: CityMythicSignals, omens: CitySkyOmens, stars: [CityFantasyFrame.ShootingStar]
        init(policy: CityWorldPolicy, signals: CityMythicSignals, date: Date, showcase: CityFantasyShowcase?, reduceMotion: Bool) {
            (self.policy, self.signals, omens) = (policy, signals, .init(signals: signals, showcase: showcase))
            stars = shootingStars(date: date, policy: policy, signals: signals, showcase: showcase, reduceMotion: reduceMotion)
        }
    }
    struct EasedSignal<Value: BinaryFloatingPoint> {
        var from, to: Value, start: Date
        func sample(at date: Date, over duration: TimeInterval) -> Value { let t = Value(min(1, max(0, date.timeIntervalSince(start) / duration)))
            return from + (to - from) * t * t * (3 - 2 * t) }
        mutating func redirect(to value: Value, at date: Date, over duration: TimeInterval) { self = Self(from: sample(at: date, over: duration), to: value, start: date) }
    }
    static let panicDuration = 7.5, meteorFallDuration = 2.2, meteorAcceleration = 1.35
    static let meteorLife = 190.0, kaijuBeamPeriod = 26.0, dragonFlight = 56.0, scoutTexels = 22, completionStarBurst = 8.0
    static let handoffDelay = 12.0, recoverySlam = 8.0, recoveryDuration = 20.0, thermalTemperature = 78.0
    fileprivate static let cropCircleLife = 55.0
    static func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) { let t = 1 - CGFloat(pow(min(max(fall, 0), 1), meteorAcceleration))
        return (site.x - 31 * t, site.y + 16 * t, 42 * t) }
    private static func leasedUFO(_ leases: CityLeaseLedger?, _ plots: [CityPlot], _ date: Date, _ still: Bool, _ visitor: Date?) -> UFOEvent? {
        guard let lease = leases?.entries.values.filter({ entry in
            ["acquiring", "active", "expiring"].contains(entry.row.state?.lowercased() ?? "") &&
                entry.plotID != nil && entry.row.expiresAt.map { $0 > date } != false
        }).min(by: { ($0.warning(at: date) == nil ? 1 : 0, $0.row.id) < ($1.warning(at: date) == nil ? 1 : 0, $1.row.id) }),
            let plot = plots.first(where: { $0.id == lease.plotID }) else { return nil }
        let p = plot.leaseCourt, t = still ? 0 : date.timeIntervalSinceReferenceDate
        let warning = lease.warning(at: date) != nil || lease.row.state?.lowercased() == "expiring"
        let boost = visitor.map { (0..<4).contains(date.timeIntervalSince($0)) } == true
        let state = warning ? "expiring" : lease.isAcquiring ? "acquiring" : "active"
        return .init(x: p.x + 0.35 * sin(t), y: p.y + 0.3 * sin(t * 0.7), altitude: 15 + 0.5 * sin(t * 1.1),
                     beam: boost ? 1 : 0.69 + 0.12 * sin(t * 2), tint: warning ? .amber : .marigold,
                     reasonText: "Tractor beam · \(state) lease · \(plot.node.name)")
    }
    static func frame(sky: Sky, layout: CityFantasyLayout, plots: [CityPlot], bounds: CGRect, date: Date, reduceMotion still: Bool,
        showcase: CityFantasyShowcase?, vitals v: ClusterVitals, wind: Double, events: [StampedWorldEvent], celebrations: [String: Date],
        kaiju pose: KaijuPose, roarAt: Date?, visitor: Date?, burner: Date?, river: CityRiverAvoidance.Transition,
        telemetry: CityTelemetryDirectives, sites: [String: SiteLifecycle] = [:], leases: CityLeaseLedger? = nil) -> (directives: CityWorldDirectives, river: CityRiverAvoidance.Transition) {
        let s = sky.signals, patrol = ufoEvent(date: date, reduceMotion: still, bounds: bounds)
        let f = vignettes(layout: layout, date: date, sky: sky, showcase: showcase, reduceMotion: still, patrol: patrol,
                          kaiju: pose, plots: plots, telemetry: telemetry, lifecycles: sites)
        let ufo = f.alien?.ufo ?? leasedUFO(leases, plots, date, still, visitor) ?? patrol, notice = CityUFOGroundNotice(ufo: ufo)
        var transition = river, kaiju = pose, panic: [CGPoint] = [], elapsed: Double?, burst: (point: CGPoint, age: Double)?
        let bend = transition.sample(f.cthulhu, at: date, reduceMotion: still), risen = f.cthulhu.flatMap { $0.stage == .risen ? $0.site : nil }
        let hazards = CityPedestrianHazards(river: f.cthulhu?.water, king: f.yellowKing.map { .init(court: $0.court, radius: 6 + 2 * $0.intensity) },
            blight: s.ruinAprons, abyssEdge: f.cthulhu?.edge, thermal: f.kaiju.target,
            impacts: f.meteors.compactMap { $0.impact != nil ? $0.site : nil })
        func startle(_ point: CGPoint, _ age: Double) {
            guard !still, (0..<panicDuration).contains(age) else { return }
            panic.insert(point, at: age < (elapsed ?? .infinity) ? 0 : panic.count)
            elapsed = min(elapsed ?? age, age)
        }
        if let roarAt { startle(.init(x: pose.x, y: pose.y), date.timeIntervalSince(roarAt)) }
        for m in f.meteors { startle(m.site, m.elapsed - meteorFallDuration) }
        if let risen, let age = bend?.elapsed { startle(risen, age) }
        if !celebrations.isEmpty { for p in plots {
            guard let launch = celebrations[p.id] else { continue }
            let age = date.timeIntervalSince(launch), point = p.footprint.cityCenter
            startle(point, age)
            if age >= 0, age < min(3.2, burst?.age ?? .infinity) { burst = (point, age) }
        } }
        var pulse = 0.0, since: Double?
        func celebrate(_ age: Double, _ strength: Double) { if age >= 0, strength > 0, strength > pulse || strength == pulse && age < (since ?? .infinity) { (pulse, since) = (strength, age) } }
        for case let start? in [s.completed?.at, s.ownMilestone] { let age = date.timeIntervalSince(start)
            celebrate(age, 1 - fade(age, 2, 8)) }
        if let burst { celebrate(burst.age, 1) }
        if let dragon = f.dragon { celebrate(dragon.elapsed, dragon.opacity) }
        let balloon = balloon(date: date, reduceMotion: still, celebration: pulse, wind: wind, burnerSince: burner)
        func lookout() -> (CGFloat, CGFloat, CGFloat) {
            if let m = f.meteor, let fall = m.fall { return meteorPosition(site: m.site, fall: fall) }
            if let b = burst { return (b.point.x, b.point.y, 0.3 + 8 * min(1, b.age / 0.7)) }
            if ufo.visible { return (ufo.x, ufo.y, ufo.altitude) }
            if let d = f.dragon, d.opacity > 0.02 { return (d.x, d.y, d.z) }
            if let risen { return (risen.x, risen.y, 6) }
            return (balloon.x, balloon.y, balloon.z + balloon.bob)
        }
        let (x, y, z) = lookout(), cross = pose.heading < 0 ? pose.x - x : y - pose.y
        (kaiju.skyBeam, kaiju.dorsalCharge, kaiju.glance) = (f.kaiju.skyBeam, max(pose.dorsalCharge, f.kaiju.charge), abs(cross) < 1 ? 0 : cross > 0 ? 1 : -1)
        kaiju.target = f.kaiju.target
        if let reason = f.kaiju.reasonText, pose.state == .heatPatrol || showcase == .kaijuBeam || showcase == .eldritch { kaiju.reasonText = reason }
        return (.init(fantasy: f, kaiju: kaiju, ufo: ufo, balloon: balloon, focalPoint: IsoProjection.project(x, y, z),
            focalGroundPoint: .init(x: x, y: y), panicSources: panic, panicElapsed: elapsed, celebrationPulse: pulse,
            celebrationElapsed: since, ruinTiers: s.ruinTiers, telemetry: telemetry, power: .init(circuits: s.circuits,
            ruinTiers: s.ruinTiers, events: events, date: date, notice: notice, reduceMotion: still, sites: sites,
            repairPlots: s.repairPlots, finishes: s.finishes, abyssEdge: f.cthulhu?.edge), hazards: hazards, ufoNotice: notice, riverAvoidance: bend,
            shroud: s.shroud), transition)
    }
    private static func window(_ x: Double, _ a: Double, _ b: Double) -> Double { min(max((x - a) / (b - a), 0), 1) }
    private static func fade(_ x: Double, _ a: Double, _ b: Double) -> Double { CityWorldPolicy.smoothstep(a, b, x) }
    private static func envelope(_ x: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { fade(x, a, b) * (1 - fade(x, c, d)) }
    static func vignettes(layout l: CityFantasyLayout, date: Date, sky: Sky, showcase show: CityFantasyShowcase?,
        reduceMotion still: Bool, patrol: UFOEvent, kaiju: KaijuPose, plots: [CityPlot] = [], telemetry: CityTelemetryDirectives = .empty,
        lifecycles: [String: SiteLifecycle] = [:]) -> CityFantasyFrame {
        let s = sky.signals, p = sky.policy, sites = l.sites, omens = sky.omens, live = show == nil
        let time = date.timeIntervalSinceReferenceDate, now = still ? 0 : time, free = s.freeGPUs
        var f = CityFantasyFrame(stars: sky.stars, doomsday: omens.doomsday)
        func age(_ at: Date) -> Double { date.timeIntervalSince(at) }
        func center(_ id: String) -> CGPoint? { plots.first { $0.id == id }?.footprint.cityCenter }

        if show == .alien, let landing = sites.landing {
            f.alien = alienFrame(landing: landing, elapsed: 18, patrol: patrol, scouts: 2, reason: "Alien scouts · staged landing")
            f.cropCircle = .init(center: landing.center, opacity: 1)
        }

        func strike(_ site: CGPoint, _ id: String?, _ job: CityMythicSignals.JobBeat?, _ t: Double, _ handoff: Bool) -> CityFantasyFrame.Meteor {
            let a = meteorFallDuration, b = a + 2.4
            let end = handoff ? handoffDelay : meteorLife
            return .init(site: site, fall: t < a ? t / a : nil, impact: (a..<b).contains(t) ? window(t, a, b) : nil,
                crater: t < a ? 0 : 1 - window(t, handoff ? b : 150, end), heat: 1 - 0.85 * window(t, 4, handoff ? end : 150),
                reentrySmoke: window(t, 0, 0.35) * (1 - fade(t, b, 12)), steam: envelope(t, a, 3.8, handoff ? 7 : 38, handoff ? end : 145),
                elapsed: t, grand: show == .meteor || (job?.gpus ?? 0) >= 2 || job?.own == true,
                reasonText: job.map { "Meteor · job \($0.jobID) finished · \(handoff ? "clearing for handoff" : "outbreak impact")" } ?? "Meteor · impact",
                plotID: id, handoff: handoff)
        }
        if live && !s.finishes.isEmpty {
            for (id, finish) in s.finishes {
                let t = age(finish.job.at)
                guard (0..<(finish.handoff ? handoffDelay : meteorLife)).contains(t), s.ruinTiers[id] == nil, let site = center(id) else { continue }
                f.meteors.append(strike(site, id, finish.job, t, finish.handoff))
            }
            f.meteors.sort { ($0.elapsed, $0.plotID ?? "") < ($1.elapsed, $1.plotID ?? "") }
        } else if show == .meteor, let site = sites.crater {
            f.meteors = [strike(site, nil, nil, 2.65, false)]
            f.studySite = site
        }

        if live { for plot in plots {
            let id = plot.id, tier = s.ruinTiers[id], site = lifecycles[id]
            if tier == .quarantined {
                f.outbreaks[id] = telemetry.ledger.fortified(id) ? 1 : 0.35
            } else if tier == nil, plot.mode == .vacant, site?.occupancy != .reserved {
                let stage = site?.abandonment ?? .maintained
                let landed = s.finishes[id].map { !$0.handoff && age($0.job.at) >= meteorFallDuration } == true
                if landed || plot.isCivic && site?.occupancy == .free && stage > .maintained { f.outbreaks[id] = 0.22 + Double(stage.rawValue) * 0.19 }
            }
        } }
        if show == .zombies, let plot = plots.first(where: { !$0.isCivic }) { f.outbreaks[plot.id] = 1 }
        if !f.outbreaks.isEmpty {
            f.zombieReasonText = s.ruinTiers.values.contains(.quarantined) && live ? "Outbreak Zero · quarantine" : "Shamblers · abandoned district"
        }

        if show == .kaijuBeam || show == .eldritch {
            f.kaiju = .init(skyBeam: 0.95, charge: 1, reasonText: "Thermal beast · plasma torrent",
                            target: sites.crater ?? plots.first { !$0.isCivic }?.footprint.cityCenter, scorch: 1)
        } else if live, let thermal = s.thermal {
            let t = still ? 3.75 : positiveRemainder(time, kaijuBeamPeriod)
            let beam = (2..<5.5).contains(t) ? sin((t - 2) / 3.5 * .pi) : 0
            f.kaiju = .init(skyBeam: beam, charge: envelope(t, 0, 2, 5.5, 7), reasonText: thermal.reasonText, target: thermal.anchor,
                            scorch: envelope(t, 2, 3.5, 5.5, 12))
        }
        if let stage = omens.abyss, let site = l.abyss {
            f.cthulhu = .init(site: site, stage: stage, rise: 1, clock: now, reasonText: cthulhuText(stage, s),
                              monoliths: l.abyssMonoliths, edge: l.abyssEdge, water: l.abyssWater)
        }
        if omens.carcosa {
            let dead = s.faults.filter { $0.kind == .down || $0.kind == .drained }
            var chosen: (CityMythicSignals.Fault, CityCarcosaCourt)?
            for fault in dead {
                guard let id = fault.plotID, let court = l.carcosaCourts[id] else { continue }
                if chosen == nil || (!court.civic && chosen?.1.civic == true) { chosen = (fault, court) }
                if !court.civic { break }
            }
            if let (fault, court) = chosen {
                f.yellowKing = .init(court: court, intensity: dead.count >= 2 ? 1 : 0.8, clock: now,
                    reasonText: "The Yellow King · \(fault.label)")
            }
        }

        let threat = f.yellowKing.map { CGPoint(x: $0.x, y: $0.y) } ?? f.cthulhu?.edge ?? f.kaiju.target
            ?? f.outbreaks.keys.sorted().first.flatMap(center)
        let ward = threat != nil || show == .golemWard, runes = CityWorldSimulation.titanWakeTarget(cpuFraction: s.cpuLoad)
        f.golem = .init(runes: runes, birds: !ward && runes == 0 && p.golemBirds ? 2 : 0,
            ward: ward ? 1 : 0, center: l.wardCenter, radius: l.wardRadius,
            reasonText: ward ? "Moss Golem · warding the town" : runes > 0 ? "Moss Golem · charging CPU tethers" : "Moss Golem · slumbering",
            threat: threat)
        if live && !s.recoveries.isEmpty {
            f.golem.mossSites = s.recoveries.keys.sorted().compactMap { id in
                guard let recovery = s.recoveries[id], age(recovery.at) >= recoverySlam, s.ruinTiers[id] == nil else { return nil }
                return center(id)
            }
        }
        if live, let recovery = s.recoveries.values.filter({ (0..<recoveryDuration).contains(age($0.at)) }).min(by: { $0.plotID < $1.plotID }),
           let target = center(recovery.plotID) {
            let t = age(recovery.at), home = l.wardCenter
            // Approach from the flank so the body doesn't hide the masonry being restored.
            let flank = CGPoint(x: target.x - 19, y: target.y + 5)
            let u = CGFloat(envelope(t, 0, recoverySlam, 13, recoveryDuration))
            let location = CGPoint(x: home.x + (flank.x - home.x) * u, y: home.y + (flank.y - home.y) * u)
            f.golem.location = location
            f.golem.recoverySite = target
            f.golem.restoration = envelope(t, recoverySlam - 0.18, recoverySlam + 0.3, 11, 13)
            f.golem.runes = max(runes, 0.65)
            f.golem.birds = 0
            f.golem.ward = 0
            f.golem.heading = u > 0.97 ? atan2(target.y - flank.y, target.x - flank.x)
                : atan2(flank.y - home.y, flank.x - home.x) + (t >= 13 ? .pi : 0)
            f.golem.reasonText = "Moss Golem · restoring \(plots.first { $0.id == recovery.plotID }?.node.name ?? recovery.plotID)"
        }

        let next = s.finishes.lazy.filter { $0.value.handoff && (handoffDelay..<(handoffDelay + dragonFlight)).contains(age($0.value.job.at)) }
            .max { ($0.value.job.at, $0.key) < ($1.value.job.at, $1.key) }
        let flight = show == .dragon ? dragonFlight * 0.807 : live ? next.map { age($0.value.job.at) - handoffDelay } : nil, path = l.dragonPath
        if let t = flight, path.length > 0 {
            let u = t / dragonFlight, (point, tangent) = path.sampleTangent(distance: path.length * u)
            var position = point, heading = atan2(tangent.dy, tangent.dx)
            // Sweep the actual handoff first, then bank toward the river route.
            if live, t < 22, let next, let plot = center(next.key) {
                func fly(_ seconds: Double) -> CGPoint {
                    let local = CGPoint(x: plot.x - 26 + 6 * seconds, y: plot.y + 12 - 2.8 * seconds)
                    let blend = fade(seconds, 7, 22)
                    guard blend > 0 else { return local }
                    let pathPoint = path.sampleTangent(distance: path.length * seconds / dragonFlight).0
                    return CGPoint(x: local.x + blend * (pathPoint.x - local.x), y: local.y + blend * (pathPoint.y - local.y))
                }
                position = fly(t)
                let ahead = fly(t + 0.05)
                heading = atan2(ahead.y - position.y, ahead.x - position.x)
            }
            f.dragon = .init(x: position.x, y: position.y, z: 26 + 1.6 * sin(t * 0.7), heading: heading,
                wing: (t * 0.85).truncatingRemainder(dividingBy: 1), opacity: window(u, 0, 0.04) * (1 - window(u, 0.92, 1)),
                elapsed: t, reasonText: next.map { "Sky-Dragon · new build after job \($0.value.job.jobID)" } ?? "Sky-Dragon · gliding")
        }
        f.fairy = sites.fairyRing.map { .init(center: $0, glow: fade(s.freeFraction, 0, 0.5) * max(0.35, p.fairyGlow),
            reasonText: free > 0 ? "Fairy Ring · \(free) \(free == 1 ? "GPU" : "GPUs") free" : "Fairy Ring · dormant · every GPU busy") }
        return f
    }
    static func cthulhuText(_ stage: CityFantasyFrame.Cthulhu.Stage, _ s: CityMythicSignals) -> String {
        stage == .risen && s.totalGPUs > 0
            ? "Cthulhu risen · \(s.usedGPUs)/\(s.totalGPUs) GPUs · \(s.pendingGPU) queued"
            : "Cthulhu · beyond the rim"
    }
    static func shootingStars(date: Date, policy p: CityWorldPolicy, signals s: CityMythicSignals, showcase show: CityFantasyShowcase?, reduceMotion: Bool) -> [CityFantasyFrame.ShootingStar] {
        let staged = show == .meteor || show == .alien
        guard !reduceMotion || staged else { return [] }
        var stars: [CityFantasyFrame.ShootingStar] = []
        func star(_ slot: String, _ cycle: Int, _ t: Double) {
            guard (0..<1.1).contains(t) else { return }
            func seed(_ tag: String) -> Double { unitSeed("star\(tag)\(slot)#\(cycle)") }
            let u = seed(""), x = 0.12 + 0.76 * u, y = 0.04 + 0.16 * seed("y"), d = 0.10 + 0.08 * seed("l")
            stars.append(.init(start: .init(x: x, y: y), end: .init(x: x + (u < 0.5 ? d : -d), y: y + d * 0.42), progress: t / 1.1))
        }
        if show == nil, !p.wet, p.night >= 0.35, let at = s.completed?.at, (0..<completionStarBurst).contains(date.timeIntervalSince(at)) {
            for k in 0..<3 { star("done\(k)", Int(at.timeIntervalSinceReferenceDate), date.timeIntervalSince(at) - Double(k) * 0.7) } }
        guard staged || show == nil && p.shootingStars && s.freeGPUs > 0 else { return stars }
        let t = staged ? 4.5 : date.timeIntervalSinceReferenceDate
        for (i, period) in [11.0, 17.0].prefix(staged || s.freeFraction >= 0.5 ? 2 : 1).enumerated() { let cycle = Int(floor(t / period))
            star("\(i)", cycle, t - Double(cycle) * period) }
        return stars
    }
    static func alienFrame(landing l: CityFantasySites.Landing, elapsed t: Double, patrol: UFOEvent, scouts count: Int, reason: String) -> CityFantasyFrame.AlienVisit {
        let approach = envelope(t, 0, 5, 35, 40), beam = window(t, 5, 6.2) * (1 - window(t, 33.5, 35)), center = l.center
        let ufo = UFOEvent(x: patrol.x + (center.x - patrol.x) * approach, y: patrol.y + (center.y - patrol.y) * approach,
                           altitude: 13, beam: 0.5 * beam, reasonText: reason)
        let dx = l.inspect.x - center.x, dy = l.inspect.y - center.y, length = max(0.001, hypot(dx, dy))
        let travel = envelope(t, 8.5, 15, 25, 30.5), back = t > 25 && t < 30.5, heading = back ? atan2(-dy, -dx) : atan2(dy, dx)
        let scouts: [CityFantasyFrame.Actor] = (0..<count).map { i in
            let lane: CGFloat = count == 1 ? 0 : i == 0 ? -0.42 : 0.42, k = Double(i), down = window(t, 5.4 + k, 7.4 + k), up = window(t, 31 + k * 0.6, 33 + k * 0.6)
            return .init(x: center.x + dx * travel - dy / length * lane, y: center.y + dy * travel + dx / length * lane,
                z: (1 - down) * 5 + up * 5, heading: heading, phase: (t * 1.6 + k * 0.5).truncatingRemainder(dividingBy: 1),
                opacity: down * (1 - up), emote: (15..<25).contains(t) && (i == 0 || t > 18) ? .question : nil, walking: back || t > 8.5 && t < 15) }
        return .init(landing: l, ufo: ufo, beam: beam, scouts: scouts, elapsed: t, reasonText: reason)
    }
}
struct CityPedestrianHazards: Equatable {
    enum Threat: String, Equatable {
        case lagoon = "Hurrying inland from the abyss", king = "Keeping clear of the Yellow King", blight = "Avoiding the blighted sidewalk"
        case thermal = "Fleeing the thermal beast", impact = "Fleeing the meteor strike"
        var reason: String { rawValue } }
    struct King: Equatable { let court: CityCarcosaCourt, radius: CGFloat
        var center: CGPoint { court.center } }
    var river: CGPoint?, king: King?, blight: [CGRect] = [], abyssEdge, thermal: CGPoint?, impacts: [CGPoint] = []
    var isEmpty: Bool { river == nil && king == nil && blight.isEmpty && abyssEdge == nil && thermal == nil && impacts.isEmpty }
    func threat(at p: CGPoint) -> Threat? {
        if affects(p, threat: .lagoon) { return .lagoon }
        if affects(p, threat: .king) { return .king }
        if affects(p, threat: .thermal) { return .thermal }
        if affects(p, threat: .impact) { return .impact }
        return affects(p, threat: .blight) ? .blight : nil
    }
    func affects(_ p: CGPoint, threat: Threat) -> Bool {
        switch threat {
        case .lagoon: waterfront(p) || abyssEdge.map { p.cityDistance($0) < 15 } == true
        case .thermal: thermal.map { p.cityDistance($0) < 9 } == true
        case .impact: impacts.contains { p.cityDistance($0) < 7 }
        case .king: king.map { p.cityDistance($0.center) < $0.radius } ?? false
        case .blight: blight.contains { $0.contains(p) }
        }
    }
    func canTraverse(from a: CGPoint, to b: CGPoint) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        guard dx * dx + dy * dy > 1e-9 else { return true }
        func enters(_ center: CGPoint?, _ radius: CGFloat) -> Bool {
            guard let c = center else { return false }
            return a.cityDistance(c) < radius ? (a.x - c.x) * dx + (a.y - c.y) * dy < -1e-6
                : cityPointSegmentDistance(c, a, b) < radius
        }
        if enters(king?.center, king?.radius ?? 0) || enters(thermal, 9) || enters(abyssEdge, 15) || impacts.contains(where: { enters($0, 7) }) { return false }
        for r in blight {
            if r.contains(a) { let w = a.x - r.minX, e = r.maxX - a.x, n = a.y - r.minY, s = r.maxY - a.y, exit = min(w, e, n, s) + 0.001
                guard w <= exit && dx < 0 || e <= exit && dx > 0 || n <= exit && dy < 0 || s <= exit && dy > 0 else { return false }
            } else {
                var enter: CGFloat = 0, leave: CGFloat = 1
                func clip(_ x: CGFloat, _ d: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> Bool {
                    if d == 0 { return lo < x && x < hi }
                    let u = (lo - x) / d, v = (hi - x) / d
                    (enter, leave) = (max(enter, min(u, v)), min(leave, max(u, v)))
                    return enter < leave }
                if clip(a.x, dx, r.minX, r.maxX), clip(a.y, dy, r.minY, r.maxY) { return false }
            }
        }
        if river == nil { return true }
        if waterfront(a) { return inland(a, b, -0.001) }
        return !waterfront(b) && !waterfront(.init(x: a.x + dx / 2, y: a.y + dy / 2))
    }
    func isRefuge(_ p: CGPoint, from a: CGPoint) -> Bool { threat(at: p) == nil && (!waterfront(a) || inland(a, p, 1)) }
    private func inland(_ a: CGPoint, _ b: CGPoint, _ gap: CGFloat) -> Bool { guard let start = bank(a), let end = bank(b) else { return false }
        return start.west == end.west && end.depth >= start.depth + gap }
    private func waterfront(_ p: CGPoint) -> Bool { guard let river, abs(p.x - river.x) < 24, abs(p.y - river.y) < 16, let bank = bank(p) else { return false }
        return (-0.15...5.5).contains(bank.depth) }
    private func bank(_ p: CGPoint) -> (west: Bool, depth: CGFloat)? { let (s, x) = CityFantasyLayout.riverCoordinates(p)
        return (0...1).contains(s) ? (x < 0, abs(x) - CityScape.riverHalfWidth(s) - (x < 0 ? 0 : CityScape.riverLagoonBulge(s))) : nil }
}
struct CityRiverAvoidance: Sendable, Equatable {
    let site: CGPoint, strength: CGFloat, elapsed: TimeInterval?
    var monolithFootprints: [CGRect] = []
    func duckStation(_ station: CGFloat) -> CGFloat { station * (1 - (elapsed != nil ? 1 : strength) * (1 - max(0, (site.y - 51) / 112))) }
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
        var shift = 4.8 * abs(steer) * strength * t * t * (3 - 2 * t)
        for rock in monolithFootprints {
            let r = rock.cityInset(-pad), gap = max(0, r.minY - p.y, p.y - r.maxY)
            guard gap < 1.5, west ? p.x >= r.minX : p.x <= r.maxX else { continue }
            let room = max(0, west ? p.x - r.maxX : r.minX - p.x)
            shift = min(shift, shift + (room - shift) * (1 - gap / 1.5)) }
        return .init(x: p.x + (west ? -min(shift, max(0, x - limit)) : min(shift, max(0, limit - x))), y: p.y)
    }
    struct Transition {
        private var site: CGPoint?, signal = CityWorldDirector.EasedSignal<CGFloat>(from: 0, to: 0, start: .distantPast)
        mutating func sample(_ event: CityFantasyFrame.Cthulhu?, at date: Date, reduceMotion still: Bool) -> CityRiverAvoidance? {
            let target: CGFloat = event.map { $0.stage == .risen ? 1 : 0.5 } ?? 0, duration = 1.4
            if let p = event.map({ $0.water ?? $0.site }), p != site { (site, signal) = (p, .init(from: 0, to: target, start: date)) }
            else if signal.to != target || date < signal.start { signal.redirect(to: target, at: date, over: duration) }
            let value = still ? target : signal.sample(at: date, over: duration)
            guard let site, target > 0 || value > 0 else { return nil }
            return .init(site: site, strength: value, elapsed: target > 0 ? (still ? 0 : date.timeIntervalSince(signal.start)) : nil)
        }
    }
}
struct CityUFOGroundNotice: Sendable, Equatable {
    let center: CGPoint, radius: CGFloat
    init?(ufo: CityWorldDirector.UFOEvent) { guard ufo.altitude <= 18, ufo.beam >= 0.18 else { return nil }
        (center, radius) = (ufo.worldCenter, 8 + 4 * ufo.beam) }
    func contains(_ point: CGPoint) -> Bool { center.cityDistance(point) <= radius }
}
struct CityBlockPower {
    static let repairDuration: TimeInterval = 120
    static func isIncident(_ state: String) -> Bool { guard let code = state.split(whereSeparator: { $0 == "+" || $0.isWhitespace }).first else { return false }
        return !["CANCELLED", "CANCELED", "PREEMPTED", "TIMEOUT"].contains(code.uppercased()) }
    struct Failure { let age: TimeInterval, still: Bool
        var arc: Bool { !still && (age < 0.24 || (0.46..<0.65).contains(age)) }
        var strength: Double { min(1, (18 - age) / 6) } }
    struct Circuits: Equatable, Sendable {
        var deadBlocks: [CGRect] = [], collapsedBlocks: [CGRect] = []
        mutating func add(_ apron: CGRect, tier: RuinTier) {
            deadBlocks.append(apron)
            if tier == .collapsed { collapsedBlocks.append(apron) }
        }
    }
    private(set) var sites: [String: SiteLifecycle] = [:], repairPlots = Set<String>()
    private var failures: [String: Failure] = [:], circuits = Circuits(), interference: CityUFOGroundNotice?, tick = 0
    private var finishes: [String: CityMythicSignals.Finish] = [:], date = Date.distantPast
    private(set) var abyssEdge: CGPoint?
    init() {}
    init(circuits: Circuits, ruinTiers: [String: RuinTier], events: [StampedWorldEvent], date: Date,
         notice: CityUFOGroundNotice?, reduceMotion: Bool, sites: [String: SiteLifecycle], repairPlots: Set<String>,
         finishes: [String: CityMythicSignals.Finish] = [:], abyssEdge: CGPoint? = nil) {
        (self.finishes, self.date, self.abyssEdge) = (finishes, date, abyssEdge)
        (self.sites, self.circuits, interference, tick) = (sites, circuits, notice, reduceMotion ? 0 : Int(date.timeIntervalSinceReferenceDate * 5))
        self.repairPlots = repairPlots.filter { sites[$0]?.abandonment.removesBuildings != true }
        for e in events.reversed() {
            guard case let .jobFailedOrCancelled(_, ids, state) = e.event else { continue }
            let age = date.timeIntervalSince(e.date)
            guard (0..<18).contains(age), Self.isIncident(state) else { continue }
            for id in ids where failures[id] == nil && ruinTiers[id] == nil && !stage(for: id).removesBuildings { failures[id] = .init(age: age, still: reduceMotion) }
        }
    }
    func handoffPhase(for id: String) -> Double? {
        guard let finish = finishes[id], finish.handoff, sites[id]?.health == nil else { return nil }
        let age = date.timeIntervalSince(finish.job.at)
        return (0..<CityWorldDirector.handoffDelay).contains(age) ? age / CityWorldDirector.handoffDelay : nil
    }
    func stage(for id: String) -> AbandonmentStage { sites[id]?.abandonment ?? .maintained }
    func brownout(_ id: String) -> Bool { stage(for: id) != .maintained || sites[id]?.health?.dark == true }
    func failure(_ id: String) -> Failure? { failures[id] }
    func lampFallen(_ p: CGPoint) -> Bool { circuits.collapsedBlocks.contains { $0.contains(p) } }
    func lampOut(_ p: CGPoint) -> Bool {
        if circuits.deadBlocks.contains(where: { $0.contains(p) }) { return true }
        guard interference?.contains(p) == true else { return false }
        let phase = (tick &+ Int(p.x * 13 + p.y * 7)) & 7
        return phase < 3 || phase == 5 }
    static func cooling(temperature: Double?, utilization: Double?) -> Bool { (temperature ?? 0) >= ClusterMood.hotTemperatureCelsius || (utilization ?? 0) >= 85 }
}
struct CityFantasySites: Sendable, Equatable {
    enum InspectKind: String, Sendable, Equatable { case lease, crater, freeGPU, queue }
    struct Landing: Sendable, Equatable { let center, target: CGPoint, kind: InspectKind, inspect: CGPoint }
    static let fairyHalf: CGFloat = 1.25, craterHalf: CGFloat = 1.7, landingHalf: CGFloat = 1.6, siteGap: CGFloat = 0.5
    var fairyRing, crater: CGPoint?, landing: Landing?
    var footprints: [(name: String, rect: CGRect)] {
        [("fairy-ring", fairyRing, Self.fairyHalf), ("meteor-crater", crater, Self.craterHalf), ("alien-landing", landing?.center, Self.landingHalf)]
            .compactMap { name, center, half in center.map { (name, $0.citySquare(half)) } } }
    private static func ring(_ p: CGPoint, _ radius: CGFloat, _ steps: Int) -> [CGPoint] {
        (0..<steps).map { i in let a = CGFloat(i) / CGFloat(steps) * 2 * .pi
            return CGPoint(x: p.x + cos(a) * radius, y: p.y + sin(a) * radius) }
    }
    static func resolve(scape: CityScape, occupancy o: inout CityOccupancy, groundBounds b: CGRect, intactMeadow: (CGRect) -> Bool = { _ in true }) -> Self {
        let safe = b.cityInset(4), plots = scape.plots, n = CGFloat(plots.count)
        let hub = plots.isEmpty ? b.cityCenter : CGPoint(x: plots.reduce(0) { $0 + $1.footprint.midX } / n, y: plots.reduce(0) { $0 + $1.footprint.midY } / n)
        func reserve(_ center: CGPoint, _ radii: some Sequence<CGFloat>, _ steps: Int, _ half: CGFloat, _ pad: CGFloat = 0) -> CGPoint? {
            for r in radii { for p in ring(center, r, steps) {
                let rect = p.citySquare(half + pad)
                guard safe.contains(rect), intactMeadow(rect), o.isClear(rect: rect.cityInset(-siteGap), blockedBy: CityWorldDirector.meadowActivityBlockers) else { continue }
                o.register(rect: p.citySquare(half), tag: .activity)
                return p
            } }
            return nil
        }
        func rank(_ r: CGRect) -> (CGFloat, CGFloat, CGFloat) { (r.cityCenter.cityDistance(hub), r.minX, r.minY) }
        let woods = o.footprints.filter { $0.tag == .woodland }.sorted { rank($0.rect) < rank($1.rect) }
        var sites = Self()
        for wood in woods.prefix(400) {
            let r = wood.rect, reach = max(r.width, r.height) / 2 + fairyHalf + siteGap + 0.4
            sites.fairyRing = reserve(r.cityCenter, [reach, reach + 1.2], 8, fairyHalf)
            if sites.fairyRing != nil { break }
        }
        sites.landing = reserve(hub, stride(from: 12, through: 90, by: 3), 16, landingHalf).map { .init(center: $0, target: CityVehicleSystem.queueHead, kind: .queue, inspect: $0) }
        sites.crater = reserve(hub, stride(from: 10, through: 110, by: 2.5), 20, craterHalf, 0.6)
        return sites
    }
}
struct CityCarcosaCourt: Sendable, Equatable {
    let plotID: String, center: CGPoint, floor: CGFloat, civic: Bool
    var footprint: CGRect { CityVoxelEldritch.theaterFootprint.offsetBy(dx: center.x, dy: center.y) }
    var paving: CGFloat { floor + CityVoxelEldritch.theaterDeckHeight }
    var throne: CGPoint { point(CityVoxelEldritch.kingOffset, 0) }
    func point(_ x: Int, _ y: Int) -> CGPoint { CityVoxelEldritch.theaterPoint(center, x, y) }
    init?(plot: CityPlot, world: CityWorldLayout, occupancy: CityOccupancy) {
        (plotID, center, civic) = (plot.id, plot.footprint.cityCenter, plot.isCivic)
        floor = civic ? LandingSite(plot: plot).restingDeckZ : CityScale.plotSlabHeight
        let bounds = footprint.cityInset(-0.04)
        guard plot.footprint.contains(bounds),
              occupancy.isClear(rect: bounds, blockedBy: [.road, .avenue, .intersection, .bridge, .river]) else { return nil }
        if civic {
            guard floor > CanyonTerrain.waterZ, center.citySquare(CityVoxelProps.crashedIslandCourtRadius).contains(bounds) else { return nil }
        } else {
            guard world.podiumContains(bounds), world.valley?.intersects(bounds) != true else { return nil }
        }
    }
}
struct CityFantasyLayout: Sendable {
    struct StudySpot: Sendable, Equatable { let node: Int, spot: CGPoint }
    let sites: CityFantasySites, studySpots: [StudySpot]
    var fairyStudySpots: [StudySpot] = [], cropStudySpots: [StudySpot] = []
    let dragonPath: CityWorldDirector.RouteMetrics, wardCenter: CGPoint, wardRadius: CGFloat, abyss: CGPoint?
    var abyssMonoliths: [CityAbyssMonolith] = [], abyssEdge, abyssWater: CGPoint?
    var carcosaCourts: [String: CityCarcosaCourt] = [:]
    static let lampKeepAway: CGFloat = 1.7, shambleSpeed: CGFloat = 0.42
    @MainActor static func make(scape: CityScape, staticPaths paths: CitySceneStaticPaths, graph: CityNavGraph,
        occupancy o: CityOccupancy, roadCondition roads: CityRoadCondition?) -> Self {
        let world = paths.worldLayout, bounds = paths.groundWorldBounds, civic = scape.plots.filter(\.isCivic)
        func meadow(_ p: CGPoint, _ half: CGFloat) -> Bool { world.surface(for: p.citySquare(half), condition: roads) == .dryMeadowAboveValley }
        var sites = paths.placement.fantasy
        if let p = sites.fairyRing, !meadow(p, CityFantasySites.fairyHalf) { sites.fairyRing = nil }
        if let p = sites.crater, !meadow(p, CityFantasySites.craterHalf) { sites.crater = nil }
        if let p = sites.landing, !meadow(p.center, CityFantasySites.landingHalf) { sites.landing = nil }
        func study(_ center: CGPoint?) -> [StudySpot] {
            guard let center else { return [] }
            var spots: [StudySpot] = []
            for i in 0..<16 {
                let a = CGFloat(i % 8) / 8 * 2 * .pi + 0.3, r: CGFloat = i < 8 ? 2.35 : 3.3, clear = CityNavGraph.blockers, p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
                guard meadow(p, 0.3), o.isClear(point: p.cityPair, clearances: clear), let id = graph.nearestNode(to: p, kinds: [.park, .sidewalk, .apron]),
                      !spots.contains(where: { $0.node == id }) else { continue }
                let node = graph.nodes[id], start = CGPoint(x: node.x, y: node.y)
                guard start.cityDistance(p) < 14, o.isClear(segmentFrom: start, to: p, clearances: clear), roads?.closures.blocks(start, p) != true else { continue }
                spots.append(.init(node: id, spot: p))
                if spots.count == 3 { break }
            }
            return spots
        }
        let titan = CityVoxelTitan.resting.worldBox(at: CityVoxelTitan.center(in: bounds, civicPlots: civic)).footprint
        let water = CGPoint(city: CityScape.riverPoint(0.92, lateral: 0))
        let edge = CGPoint(x: min(bounds.maxX - 27, max(bounds.minX + 27, water.x)), y: bounds.maxY)
        let abyss = CGPoint(x: edge.x, y: edge.y + 7)
        let rocks = [-25.0, -18, 19, 27].enumerated().map { i, dx in
            CityAbyssMonolith(variant: i, center: .init(x: edge.x + dx, y: edge.y + 1.5 + Double(i % 2) * 2))
        }
        let district = scape.plots.lazy.filter { !$0.isCivic }.reduce(CGRect.null) { $0.union($1.footprint) }
        let town = (district.isNull ? bounds : district).cityCenter, field = sites.crater ?? CGPoint(x: bounds.maxX - 32, y: bounds.maxY - 35)
        return .init(sites: sites, studySpots: study(sites.crater), fairyStudySpots: study(sites.fairyRing), cropStudySpots: study(sites.landing?.center),
            dragonPath: .init([(town.x - 46, town.y + 26), town.cityPair, (town.x + (field.x - town.x) * 0.52 + 10, town.y + (field.y - town.y) * 0.52 - 10),
                field.cityPair, (field.x + 38, field.y - 12)]), wardCenter: titan.cityCenter, wardRadius: hypot(titan.width, titan.height) * 0.31 + 1.5,
            abyss: abyss, abyssMonoliths: rocks, abyssEdge: edge, abyssWater: water, carcosaCourts: Dictionary(uniqueKeysWithValues:
                scape.plots.compactMap { plot in CityCarcosaCourt(plot: plot, world: world, occupancy: o).map { (plot.id, $0) } }))
    }
    static func riverCoordinates(_ p: CGPoint) -> (s: CGFloat, lateral: CGFloat) { let s = (p.y - 28) / 112
        return (s, p.x - CityScape.riverCenter(s).x) }
    func eldritchViolations(bounds: CGRect) -> [String] {
        abyss.map { $0.y > bounds.maxY ? [] : ["cthulhu: intersects the world slab"] } ?? ["cthulhu: no abyss site"]
    }
}
extension CityWorldDirector {
    struct Tint: Equatable, Sendable { let red, green, blue, opacity: Double
        var color: Color { Color(red: red, green: green, blue: blue).opacity(opacity) } }
    struct RouteMetrics: Equatable, Sendable {
        struct Segment: Equatable, Sendable { let startX, startY, endX, endY, length, prefixLength: CGFloat
            var tangent: CGVector { .init(dx: endX - startX, dy: endY - startY) } }
        let segments: [Segment], length: CGFloat
        private let fallback: CGPoint
        init(_ points: CityLine) {
            var path = [Segment](), total: CGFloat = 0
            path.reserveCapacity(max(0, points.count - 1))
            for (a, b) in zip(points, points.dropFirst()) {
                let d = hypot(b.0 - a.0, b.1 - a.1)
                guard d > 0 else { continue }
                path.append(.init(startX: a.0, startY: a.1, endX: b.0, endY: b.1, length: d, prefixLength: total))
                total += d }
            (segments, length, fallback) = (path, total, points.first.map(CGPoint.init(city:)) ?? .zero)
        }
        func sample(distance: CGFloat) -> (x: CGFloat, y: CGFloat) { sampleTangent(distance: distance).0.cityPair }
        func sampleTangent(distance: CGFloat) -> (CGPoint, CGVector) {
            guard !segments.isEmpty else { return (fallback, .init(dx: 1, dy: 0)) }
            let d = min(max(0, distance), length)
            var lo = 0, hi = segments.count - 1
            while lo < hi { let mid = (lo + hi) / 2, leg = segments[mid]
                if leg.prefixLength + leg.length < d { lo = mid + 1 } else { hi = mid } }
            let s = segments[lo], a = CGPoint(x: s.startX, y: s.startY)
            return (a.cityShift(s.tangent, (d - s.prefixLength) / s.length), s.tangent)
        }
    }
    struct Bird: Equatable, Sendable { let x, y, z: CGFloat, flapPhase: Double
        func origin(in b: CGRect) -> CGPoint { .init(x: b.minX + (x + 20) / 200 * b.width, y: b.minY + (y - 6) / 48 * b.height) } }
    struct Balloon: Equatable, Sendable { let x, y, z, bob: CGFloat, tint: Tint, celebration: Double
        var wind = 0.0, sway: CGFloat = 0, burner = 0.0, burnerProgress: Double? }
    struct Spark: Equatable, Sendable { let x, y, z, radius: CGFloat, opacity: Double, tint: Tint }
    static func birds(date: Date, reduceMotion still: Bool, active: Bool = true) -> [Bird] {
        guard active else { return [] }
        let t = date.timeIntervalSinceReferenceDate, p = still ? 0.35 : positiveRemainder(t / 45, 1), y = 30 + 24 * sin(p * .pi * 2 * 0.5)
        return [0.0, 1, -1, 2, -2].map { i in .init(x: -20 + 200 * p - 2.2 * abs(i), y: y + 1.6 * i, z: 15 - 0.3 * abs(i), flapPhase: still ? 0 : t * 6 + abs(i)) } }
    static func balloon(date: Date, reduceMotion still: Bool, celebration: Double = 0, wind: Double = 0, burnerSince: Date? = nil) -> Balloon {
        let t = date.timeIntervalSinceReferenceDate, gust = min(1, max(0, wind)), base = positiveRemainder(t / 70, 1)
        let p = still ? 0.4 : base + 0.5 * gust * sin(base * 2 * .pi) / (2 * .pi), sway = still ? 0 : sin(t * (0.63 + gust * 0.4)) * gust
        let burst = burnerSince.map(date.timeIntervalSince).flatMap { (0..<3.2).contains($0) ? $0 / 3.2 : nil }, climb = burst.map { pow(sin($0 * .pi), 0.75) } ?? 0
        let tint = still || Int(floor(t / 70)).isMultiple(of: 2) ? Tint(red: 1, green: 0.58, blue: 0.24, opacity: 0.92) : Tint(red: 0.96, green: 0.34, blue: 0.28, opacity: 0.92)
        return .init(x: -10 + 180 * p, y: 110 - 60 * p, z: 20 + (still ? 0 : 5.5 * climb), bob: still ? 0 : 2 * sin(p * .pi * 6) + sway * 0.8,
            tint: tint, celebration: min(1, max(0, celebration)), wind: gust, sway: sway, burner: burst.map { min(1, (1 - $0) * 2.4) } ?? 0, burnerProgress: burst)
    }
    static func fireflies(plotID id: String, anchor a: (x: CGFloat, y: CGFloat), count: Int, date: Date, reduceMotion still: Bool) -> [Spark] {
        let t = date.timeIntervalSinceReferenceDate
        return (0..<max(0, count)).map { i in
            func seed(_ tag: String) -> Double { unitSeed("\(id):firefly\(tag):\(i)") }
            let s = seed(""), angle = (still ? s : positiveRemainder(t * (0.35 + s * 0.4) + s * 7, 1)) * .pi * 2
            let blink = still ? 0.7 : 0.35 + 0.65 * pow(0.5 + 0.5 * sin(t * (2.2 + s * 2) + s * 20), 2)
            return .init(x: a.x + cos(angle) * (1.2 + seed("-orbit-x") * 1.6), y: a.y + sin(angle * 1.3) * (0.9 + seed("-orbit-y") * 1.2),
                z: 0.9 + (0.5 + 0.5 * sin(angle * 2 + s * 9)), radius: 0.14, opacity: blink, tint: .init(red: 0.78, green: 0.98, blue: 0.52, opacity: blink)) }
    }
    static func fireworkParticles(plotID id: String, plotOrigin p: CGPoint, sinceLaunch age: Double, reduceMotion still: Bool) -> [Spark] {
        if !still && age < 0 { return [] }
        if !still && age < 0.7 { return [.init(x: p.x, y: p.y, z: 0.3 + age / 0.7 * 8, radius: 0.22, opacity: 1 - age / 0.7 * 0.25, tint: .init(red: 1, green: 0.78, blue: 0.33, opacity: 1))] }
        let t = still ? 1.2 : age - 0.7, alpha = still ? 0.78 : max(0, 1 - t / 2.5), n = 12 + Int(unitSeed("\(id):firework-count") * 4.999)
        return (0..<n).map { i in
            func seed(_ tag: String) -> Double { unitSeed("\(id):spark-\(tag):\(i)") }
            let angle = Double(i) / Double(n) * .pi * 2 + seed("angle") * 0.35, d = (2.2 + seed("speed") * 1.8) * t, dy = sin(angle) * d
            return .init(x: p.x + cos(angle) * d, y: p.y + dy, z: 8.3 + dy - 0.85 * t * t, radius: 0.16, opacity: alpha, tint: .init(red: 1, green: 0.46 + seed("tint") * 0.4, blue: 0.20, opacity: alpha))
        }
    }
    static func searchlightAngle(plotID: String, date: Date) -> Angle {
        .radians(-0.85 + sin(positiveRemainder(date.timeIntervalSinceReferenceDate / 14 + unitSeed("\(plotID):searchlight"), 1) * .pi * 2) * 0.7) }
    enum ActivityKind: Int, CaseIterable, Sendable {
        case picnic, kite, dogWalk, ballGame, gardening
        var extent: CGRect { activities[rawValue].extent }
        var activity: CityAgentActivity { activities[rawValue].activity }
        var cast: [ActivitySeat] { activities[rawValue].cast }
        var includesPet: Bool { cast.contains { $0.role == .corgi } }
        func footprint(x: CGFloat, y: CGFloat) -> CGRect { extent.offsetBy(dx: x, dy: y) }
        func motion(plot: String, role: AgentArchetype) -> CityActivityCitizen.Motion {
            switch self {
            case .kite: .kite(phase: Double(cityStableByteHash("\(plot)-kite").magnitude % 7))
            case .dogWalk: .orbit(phase: Double(cityStableByteHash("\(plot)-dog") % 13), lead: role == .corgi ? CityRenderer.dogWalkLead : 0, spread: role == .corgi ? CityRenderer.dogWalkSpread : 1)
            default: .fixed
            }
        }
    }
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
    static let plazaActivityBlockers: Set<CityOccupancy.Tag> = [.road, .avenue, .parkingLot, .parkingDriveway, .building, .shop, .tree, .lamp, .lotCorner, .prop, .fixture, .parkedCar, .activity]
    static let meadowActivityBlockers = plazaActivityBlockers.subtracting([.lotCorner]).union([.river, .bridge, .plot, .woodland, .intersection, .campground, .campClearing, .terrain])
    static func activityScene(for plot: CityPlot, occupancy o: CityOccupancy, groundBounds: CGRect?) -> ActivityScene? {
        guard !plot.isCivic else { return nil }
        let k = activityKind(plotID: plot.id), e = k.extent, b = plot.footprint, gap = activityMargin, seed = unitSeed("\(plot.id)-activity-corner")
        func scene(_ x: CGFloat, _ y: CGFloat, _ slab: Bool = false) -> ActivityScene? {
            let rect = k.footprint(x: x, y: y)
            guard slab || groundBounds?.cityInset(3).contains(rect) != false, o.isClear(rect: rect.cityInset(slab ? -0.4 : -gap), blockedBy: slab ? plazaActivityBlockers : meadowActivityBlockers) else { return nil }
            return .init(kind: k, x: x, y: y, z: slab ? plotSlabHeight : 0) }
        for extra: CGFloat in [0, 3, 5, 7, 9] {
            let reach = gap + extra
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
                if let site = scene(a, b, true) { return site }
            }
        }
        return nil
    }
    enum KaijuState: Equatable, Sendable { case meadowLounge, heatPatrol, roarSalute, stormFlinch }
    struct KaijuPose: Equatable, Sendable { let x, y, heading, bob: CGFloat
        var step: CGFloat = 0.31, stride: CGFloat = 0.2, sway: CGFloat = 0, tailPhase: CGFloat = 1.1, roar: CGFloat = 0, liveliness: CGFloat = 1
        var state: KaijuState = .meadowLounge, dorsalCharge = 0.0, roarProgress: Double?, reasonText = "Lounging by the river", skyBeam: CGFloat = 0, glance = 0
        var target: CGPoint? }
    struct KaijuHabitat: Sendable {
        let corridor: RouteMetrics
        init(bounds b: CGRect, occupancy o: CityOccupancy) {
            let tags = meadowActivityBlockers.subtracting([.river, .lamp, .intersection, .parkedCar])
            let f = CityVoxelKaiju.worldBox(KaijuPose(x: 0, y: 0, heading: -1, bob: 0), still: true).footprint.cityInset(-0.25)
            let x0 = b.minX - f.minX, y0 = b.minY - f.minY, w = b.maxX - f.maxX - x0, h = b.maxY - f.maxY - y0
            guard w > 0, h > 0 else {
                corridor = .init([])
                return
            }
            let nx = Int(ceil(w / 2.5)) + 1, ny = Int(ceil(h / 2.5)) + 1, dx = w / CGFloat(nx - 1), dy = h / CGFloat(ny - 1)
            func point(_ i: Int) -> CityPair { (x0 + CGFloat(i % nx) * dx, y0 + CGFloat(i / nx) * dy) }
            var parent = [Int](repeating: -1, count: nx * ny), queue: [Int] = [], nearest: (cell: Int, score: CGFloat)?
            for obstacle in o.footprints where tags.contains(obstacle.tag) {
                let r = obstacle.rect, l = max(0, Int(ceil((r.minX - f.maxX - x0) / dx))), right = min(nx - 1, Int(floor((r.maxX - f.minX - x0) / dx)))
                let top = max(0, Int(ceil((r.minY - f.maxY - y0) / dy))), bottom = min(ny - 1, Int(floor((r.maxY - f.minY - y0) / dy)))
                if l <= right, top <= bottom { for j in top...bottom { for i in l...right { parent[j * nx + i] = -2 } } } }
            let river = o.polygons.filter { $0.tag == .river }
            for row in 0..<ny {
                let y = y0 + CGFloat(row) * dy, s = min(1, max(0, (y - 28) / 112)), overhang = max(0, 28 - y, y - 140)
                let bank = CityScape.riverPoint(s, lateral: CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)).x
                for i in row * nx..<(row + 1) * nx where parent[i] == -1 {
                    let x = point(i).0, d = x - bank
                    if !river.isEmpty && (d < 0 || river.contains { $0.intersects(rect: f.offsetBy(dx: x, dy: y)) }) { parent[i] = -2 } else {
                        let score = hypot(d, overhang)
                        if score < (nearest?.score ?? .infinity) { nearest = (i, score) }
                        if (0...16).contains(d), overhang == 0, !(0.30...0.70).contains(s) { queue.append(i) }
                    }
                }
            }
            if queue.isEmpty, let nearest { queue.append(nearest.cell) }
            for i in queue { parent[i] = i }
            var cursor = 0, path: CityLine = []
            while cursor < queue.count {
                let i = queue[cursor], x = i % nx
                cursor += 1
                for j in [x + 1 < nx ? i + 1 : i, i + nx, x > 0 ? i - 1 : i, i - nx] where parent.indices.contains(j) && parent[j] == -1 {
                    parent[j] = i
                    queue.append(j) }
            }
            var next = queue.last
            while let i = next {
                path.append(point(i))
                next = parent[i] == i ? nil : parent[i] }
            corridor = .init(path.reversed())
        }
        func distance(nearest p: CGPoint) -> CGFloat {
            var result: CGFloat = 0, best = CGFloat.infinity
            for s in corridor.segments {
                let v = s.tangent, x = p.x - s.startX, y = p.y - s.startY, t = min(1, max(0, (x * v.dx + y * v.dy) / (s.length * s.length)))
                let a = x - v.dx * t, b = y - v.dy * t, d = a * a + b * b
                if d < best { (best, result) = (d, s.prefixLength + t * s.length) } }
            return result
        }
    }
    struct KaijuLure: Equatable, Sendable {
        let anchor: CGPoint, reasonText: String
        static func hottest(in scape: CityScape, mood: ClusterMood, sustained: Set<String> = []) -> Self? {
            var score = -Double.infinity, best: Self?
            for plot in scape.plots where !plot.isCivic && plot.node.acceptsAllocations {
                guard let reading = mood.slotTelemetry(plotID: plot.id), reading.isDeviceReading else { continue }
                let temperature = reading.temperatureCelsius ?? 0, watts = reading.powerWattsPerDevice ?? 0
                let hot = temperature.isFinite && temperature >= CityWorldDirector.thermalTemperature
                guard hot || sustained.contains(plot.id) else { continue }
                let rank = hot ? 1000 + temperature : watts
                if rank > score {
                    let detail = hot ? "\(Int(temperature.rounded()))°C" : "\(Int(watts.rounded())) W sustained"
                    (score, best) = (rank, .init(anchor: plot.footprint.cityCenter, reasonText: "Thermal beast · \(plot.node.name) · \(detail)"))
                }
            }
            return best
        }
    }
    struct KaijuSalute: Equatable, Sendable { static let duration = 2.6
        let start: Date, reasonText: String }
    static func kaijuRoamer(date: Date, reduceMotion still: Bool, habitat: KaijuHabitat, patrolAnchor: CGFloat?, load: Double, charge: Double,
                            patrolReason: String?, salute: KaijuSalute?, flash: Double, travelCenter: CGFloat? = nil) -> KaijuPose {
        let now = date.timeIntervalSinceReferenceDate, patrol = patrolAnchor != nil || load >= 0.35, length = habitat.corridor.length, range = min(length / 2, 5)
        let progress = salute.flatMap { s -> Double? in let age = date.timeIntervalSince(s.start)
            return (0..<KaijuSalute.duration).contains(age) ? age / KaijuSalute.duration : nil }
        let state: KaijuState = flash > 0.04 ? .stormFlinch : progress != nil ? .roarSalute : patrol ? .heatPatrol : .meadowLounge
        let t = progress == nil ? now : salute?.start.timeIntervalSinceReferenceDate ?? now, center = travelCenter ?? patrolAnchor ?? (patrol ? length * 0.65 : range)
        let d = center + (still ? 0 : (2 * triangleWave(t / 64) - 1) * range), p = habitat.corridor.sampleTangent(distance: d).0
        let motion = !still && state != .stormFlinch && state != .roarSalute && range > 0, step = motion ? positiveRemainder(t / 2.6, 1) : 0
        let roar = progress.map { still ? 0.85 : min(1, $0 * 8, (1 - $0) * 5) } ?? 0, flinch = still ? 0 : min(1, flash)
        let reason = state == .stormFlinch ? "Startled by lightning" : state == .roarSalute ? salute?.reasonText ?? "Saluting the city" : patrol ? patrolReason ?? "Patrolling the meadow" : "Lounging by the river"
        return .init(x: p.x, y: p.y, heading: -1, bob: (motion ? 0.16 * sin(step * .pi * 2) : 0) - 0.62 * flinch,
            step: step, stride: motion && (0..<length).contains(d) ? range * (2.6 / 64) : 0, tailPhase: still ? 1.1 : now * .pi * 2 / 5.2,
            roar: state == .stormFlinch ? 0 : roar, liveliness: patrol ? 0.85 : 0.32, state: state, dorsalCharge: charge, roarProgress: state == .roarSalute ? progress : nil, reasonText: reason)
    }
    enum UFOBeamTint: UInt32, Sendable { case cyan = 0x59E8F6, marigold = 0xFFDB68, amber = 0xFFAC43, coral = 0xFF7970
        var rgb: UInt32 { rawValue }
        var pigment: RGB { RGB(r: Double((rgb >> 16) & 255), g: Double((rgb >> 8) & 255), b: Double(rgb & 255)) } }
    struct UFOEvent: Equatable, Sendable {
        let x, y, altitude, beam: CGFloat
        var tint: UFOBeamTint = .cyan, reasonText = "", visible = true
        var worldCenter: CGPoint { CGPoint(x: x, y: y) }
        var projectedCenter: CGPoint { IsoProjection.project(x, y, altitude) }
        var groundLight: CityPixelLight { let d = Float(CityVoxelStack.groundTexelsPerWorldUnit)
            return .init(position: SIMD3(Float(x), Float(y), 3.5) * d, color: tint.rgb, radius: (6 + 3 * Float(beam)) * d, intensity: 1.45 * Float(beam)) }
    }
    static func ufoEvent(date: Date, reduceMotion still: Bool, bounds: CGRect) -> UFOEvent {
        .init(x: bounds.midX, y: bounds.midY, altitude: 22.4, beam: 0, visible: false)
    }
    private static func triangleWave(_ value: Double) -> CGFloat { CGFloat(1 - abs(2 * positiveRemainder(value, 1) - 1)) }
    static func unitSeed(_ value: String) -> Double { let hash = value.utf8.reduce(UInt64(1_469_598_103_934_665_603)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return Double(hash % 1_000_000) / 1_000_000 }
    static func positiveRemainder(_ value: Double, _ modulus: Double) -> Double { let r = value.truncatingRemainder(dividingBy: modulus)
        return r >= 0 ? r : r + modulus }
}
struct CityWorldPolicy: Equatable, Sendable {
    static let rainTier: WeatherTier = .surge, highWind = 0.85
    let night: Double, wet, balloonsFlying: Bool, pedestrianHurryFactor, lawnLeisureOpacity, cafePatronOpacity, campfireIntensity, fairyGlow: Double
    let campersOutside, birdsActive, rowboatActive, vehicleHeadlightsOn, pedestrianUmbrellas, scaffoldWorkersActive, scaffoldWorkLampsOn: Bool
    let shootingStars, zombieHour, golemBirds: Bool
    var kitesFlying: Bool { balloonsFlying && lawnLeisureOpacity > 0 }
    init(night: Double, weatherTier tier: WeatherTier, storm: Bool, wind: Double) {
        let n = min(max(night, 0), 1), rain = storm || tier >= Self.rainTier, ease = Self.smoothstep, clear = !rain && tier <= .active, severe = storm || tier == .storm
        (self.night, wet, balloonsFlying, birdsActive, pedestrianUmbrellas) = (n, rain, !rain && wind <= Self.highWind, !rain && n < 0.45, rain)
        (campersOutside, rowboatActive, vehicleHeadlightsOn, scaffoldWorkersActive, scaffoldWorkLampsOn) = (!rain, !rain, n >= 0.25 || rain, !severe, n >= 0.25 || severe)
        (shootingStars, zombieHour, golemBirds) = (clear && n >= 0.75, n >= 0.6, clear && n < 0.6)
        (pedestrianHurryFactor, lawnLeisureOpacity) = (storm ? 1.6 : rain ? 1.35 : 1, rain ? 0 : 1 - ease(0.52, 0.72, n))
        (cafePatronOpacity, campfireIntensity) = rain ? (0, 0.22) : (1 - 0.75 * ease(0.75, 0.85, n), 0.55 + 0.45 * ease(0.2, 0.5, n))
        fairyGlow = ease(0.4, 0.75, n) * (rain ? 0.45 : 1)
    }
    init(sample: CityPalette.Sample, weatherTier: WeatherTier, storm: Bool, wind: Double) {
        self.init(night: sample.night, weatherTier: weatherTier, storm: storm, wind: wind) }
    func permitsScaffoldWork(brownout: Bool) -> Bool { scaffoldWorkersActive && !brownout }
    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t) }
}

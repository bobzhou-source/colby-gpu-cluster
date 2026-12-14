import Foundation
import SwiftUI


/// The immutable contract between event selection, movement and drawing.
/// Points are in ground units except for the projected lookout bearing.
struct CityWorldDirectives {
    let fantasy: CityFantasyFrame
    let kaiju: CityWorldDirector.KaijuPose
    let ufo: CityWorldDirector.UFOEvent
    let balloon: CityWorldDirector.Balloon
    let focalPoint: CGPoint?
    let focalGroundPoint: CGPoint?
    let panicSources: [CGPoint]
    let panicElapsed: TimeInterval?
    let celebrationPulse: Double
    let celebrationElapsed: TimeInterval?
    let ruinTiers: [String: RuinTier]
    var sites: [String: SiteLifecycle] { power.sites }
    let telemetry: CityTelemetryDirectives
    let power: CityBlockPower
    let hazards: CityPedestrianHazards
    let ufoNotice: CityUFOGroundNotice?
    let riverAvoidance: CityRiverAvoidance?
}

extension CityWorldDirector {
    /// Backdrop and overlay are separate canvases. Capture the sky once,
    /// before either draws, without advancing traffic or the crowd.
    struct Sky {
        let policy: CityWorldPolicy
        let signals: CityMythicSignals
        let omens: CitySkyOmens
        let stars: [CityFantasyFrame.ShootingStar]

        init(policy: CityWorldPolicy, signals: CityMythicSignals, date: Date,
             showcase: CityFantasyShowcase?, reduceMotion: Bool) {
            self.policy = policy
            self.signals = signals
            omens = CitySkyOmens(signals: signals, showcase: showcase)
            stars = CityWorldDirector.shootingStars(date: date, policy: policy, signals: signals,
                                                    showcase: showcase, reduceMotion: reduceMotion)
        }
    }

    /// A single sortie. Resolve interruptions from stamped facts rather than
    /// keeping a second UFO timer in the simulation. A later edge wins; on
    /// ties a lease takes precedence over a drain and a routine launch.
    private static func inspection(events: [StampedWorldEvent], plots: [CityPlot], date: Date,
                                   visitor: Date?, fallback: CGPoint, leases: CityLeaseLedger?) -> UFOInvestigation? {
        var chosen: UFOInvestigation?
        var best = -1
        if let visitor, (0..<UFOInvestigation.duration).contains(date.timeIntervalSince(visitor)) {
            chosen = .init(start: visitor, target: fallback, tint: .cyan, reasonText: "Investigating a visitor signal")
            best = 3
        }
        for stamped in events.reversed() {
            let age = date.timeIntervalSince(stamped.date)
            guard age >= 0 else { continue }
            if age >= UFOInvestigation.duration || (chosen.map { stamped.date < $0.start } ?? false) { break }
            let id: String?, reason: String, tint: UFOBeamTint, priority: Int
            switch stamped.event {
            case let .leaseExpiring(leaseID, plot, seconds) where age < Double(seconds):
                if let leases, leases.entries[leaseID]?.warning(at: date) == nil { continue }
                (id, reason, tint, priority) = (plot, "Scanning expiring lease", .amber, 2)
            case let .nodeStateChanged(plot, from, _, _) where stamped.event.isDrain && from != .drain:
                (id, reason, tint, priority) = (plot, "Scanning drained node", .coral, 1)
            case let .jobStarted(_, ids, _, own):
                (id, reason, tint, priority) = (ids.first, own ? "Scanning your job" : "Scanning a new job", own ? .marigold : .cyan, 0)
            default: continue
            }
            guard chosen?.start != stamped.date || priority > best else { continue }
            let plot = plots.first { $0.id == id }
            let center = plot.map { CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.d / 2) } ?? fallback
            chosen = .init(start: stamped.date, target: center, tint: tint,
                           reasonText: plot.map { "\(reason) · \($0.node.name)" } ?? reason)
            best = priority
        }
        return chosen
    }

    /// Pure frame reduction. The eased river transition is passed by value;
    /// the simulation keeps the returned continuation for the next tick.
    static func frame(sky: Sky, layout: CityFantasyLayout, plots: [CityPlot], bounds: CGRect,
                      date: Date, reduceMotion: Bool, showcase: CityFantasyShowcase?,
                      vitals: ClusterVitals, wind: Double, events: [StampedWorldEvent],
                      celebrations: [String: Date], kaiju pose: KaijuPose, roarAt: Date?,
                      visitor: Date?, burner: Date?, river: CityRiverAvoidance.Transition,
                      telemetry: CityTelemetryDirectives, sites: [String: SiteLifecycle] = [:], leases: CityLeaseLedger? = nil)
        -> (directives: CityWorldDirectives, river: CityRiverAvoidance.Transition) {
        let signals = sky.signals
        let mission = UFOMission(scanTarget: vitals.busiestAnchor,
                                 scanSite: signals.busiestHost,
                                 scanIntensity: vitals.busiestJobPressure,
                                 queueTarget: vitals.pendingJobs > 0 ? CityVehicleSystem.queueHead : nil,
                                 queueDepth: vitals.pendingJobs)
        let stop = inspection(events: events, plots: plots, date: date, visitor: visitor,
                              fallback: vitals.busiestAnchor ?? signals.firstFreeGPU ?? CityVehicleSystem.queueHead, leases: leases)
        let patrol = ufoEvent(date: date, reduceMotion: reduceMotion, bounds: bounds, mission: mission, investigation: stop)
        let fantasy = vignettes(layout: layout, date: date, sky: sky, showcase: showcase, reduceMotion: reduceMotion,
                                patrol: patrol, patrolBusy: stop != nil, kaiju: pose, plots: plots)
        let ufo = fantasy.alien?.ufo ?? patrol
        let notice = CityUFOGroundNotice(ufo: ufo)
        let power = CityBlockPower(circuits: signals.circuits, ruinTiers: signals.ruinTiers, events: events, date: date,
                                   notice: notice, reduceMotion: reduceMotion, sites: sites, repairPlots: signals.repairPlots)
        var transition = river
        let avoidance = transition.sample(fantasy.cthulhu, at: date, reduceMotion: reduceMotion)
        var hazards = CityPedestrianHazards()
        if let risen = fantasy.cthulhu, risen.stage == .risen { hazards.river = risen.site }
        if let king = fantasy.yellowKing {
            hazards.king = .init(center: CGPoint(x: king.x, y: king.y), radius: 6 + 2 * CGFloat(king.intensity))
        }
        hazards.blight = signals.ruinAprons

        var panic: [CGPoint] = []
        var elapsed: TimeInterval?
        func startle(_ point: CGPoint, age: TimeInterval) {
            guard !reduceMotion, (0..<panicDuration).contains(age) else { return }
            if age < (elapsed ?? .infinity) {
                elapsed = age
                panic.insert(point, at: 0)
            } else {
                panic.append(point)
            }
        }
        if let roarAt { startle(CGPoint(x: pose.x, y: pose.y), age: date.timeIntervalSince(roarAt)) }
        if let meteor = fantasy.meteor { startle(meteor.site, age: meteor.elapsed - meteorFallDuration) }
        if let site = hazards.river, let age = avoidance?.elapsed { startle(site, age: age) }
        if let notice {
            let age = fantasy.alien.map { $0.elapsed - 3 } ?? stop.map { date.timeIntervalSince($0.start) } ?? 1.5
            startle(notice.center, age: min(1.5, max(0, age)))
        }
        var firework: (point: CGPoint, age: TimeInterval)?
        if !celebrations.isEmpty {
            for plot in plots {
                guard let launch = celebrations[plot.id] else { continue }
                let age = date.timeIntervalSince(launch)
                guard (0..<panicDuration).contains(age) else { continue }
                let point = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
                startle(point, age: age)
                if age < 3.2, age < (firework?.age ?? .infinity) { firework = (point, age) }
            }
        }
        var celebration = 0.0
        var celebrationElapsed: TimeInterval?
        func celebrate(_ age: TimeInterval, strength: Double) {
            guard age >= 0, strength > 0,
                  strength > celebration || (strength == celebration && age < (celebrationElapsed ?? .infinity)) else { return }
            celebration = strength
            celebrationElapsed = age
        }
        for start in [signals.completed?.at, signals.ownMilestone] {
            guard let start else { continue }
            let age = date.timeIntervalSince(start)
            celebrate(age, strength: 1 - ease(window(age, 2, 8)))
        }
        if let firework { celebrate(firework.age, strength: 1) }
        if let dragon = fantasy.dragon { celebrate(dragon.elapsed, strength: dragon.opacity) }
        let balloon = Self.balloon(date: date, reduceMotion: reduceMotion, celebration: celebration, wind: wind, burnerSince: burner)
        let focus = lookout(fantasy: fantasy, ufo: ufo, scanning: stop != nil || notice != nil,
                            balloon: sky.policy.balloonsFlying ? balloon : nil, firework: firework)
        var kaiju = pose
        kaiju.skyBeam = fantasy.kaiju.skyBeam
        kaiju.dorsalCharge = max(kaiju.dorsalCharge, fantasy.kaiju.charge)
        if let reason = fantasy.kaiju.reasonText, kaiju.state == .meadowLounge || kaiju.state == .stormFlinch {
            kaiju.reasonText = reason
        }
        let cross = pose.heading < 0 ? pose.x - focus.x : focus.y - pose.y
        kaiju.glance = abs(cross) < 1 ? 0 : (cross > 0 ? 1 : -1)
        let directives = CityWorldDirectives(
            fantasy: fantasy, kaiju: kaiju, ufo: ufo, balloon: balloon,
            focalPoint: IsoProjection.project(focus.x, focus.y, focus.z), focalGroundPoint: CGPoint(x: focus.x, y: focus.y),
            panicSources: panic, panicElapsed: elapsed, celebrationPulse: celebration, celebrationElapsed: celebrationElapsed,
            ruinTiers: signals.ruinTiers, telemetry: telemetry, power: power,
            hazards: hazards, ufoNotice: notice, riverAvoidance: avoidance
        )
        return (directives, transition)
    }

    /// Brief transients outrank longer passes. An uneventful high patrol
    /// never monopolizes the lookout while the balloon is aloft.
    private static func lookout(fantasy: CityFantasyFrame, ufo: UFOEvent, scanning: Bool, balloon: Balloon?,
                                firework: (point: CGPoint, age: TimeInterval)?) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        if let meteor = fantasy.meteor, let fall = meteor.fall {
            return meteorPosition(site: meteor.site, fall: fall)
        }
        if let burst = firework { return (burst.point.x, burst.point.y, 0.3 + 8 * min(1, burst.age / 0.7)) }
        if fantasy.alien != nil || scanning { return (ufo.x, ufo.y, ufo.altitude) }
        if let dragon = fantasy.dragon, dragon.opacity > 0.02 { return (dragon.x, dragon.y, dragon.z) }
        if let abyss = fantasy.cthulhu, abyss.stage == .risen { return (abyss.site.x, abyss.site.y, 6) }
        if let balloon { return (balloon.x, balloon.y, balloon.z + balloon.bob) }
        return (ufo.x, ufo.y, ufo.altitude)
    }
}

// MARK: - Event signals and sky

/// Deterministic capture hooks for the render harness. Live scenes never set
/// one; each forces a single vignette to a readable phase.
enum CityFantasyShowcase: String, CaseIterable, Sendable {
    case alien
    case meteor
    case zombies
    case kaijuBeam = "kaiju-beam"
    case golemWard = "golem-ward"
    case dragon
    case cthulhu
    case yellowKing = "yellow-king"
    /// Cthulhu, the Yellow King, the golem ward and the kaiju's sky-breath together.
    case eldritch
}

/// Observation-scoped facts shared by weather, vignettes and utility circuits.
/// Event memory is applied separately, without reinterpreting live node state.
struct CityMythicSignals: Equatable, Sendable {
    enum FaultKind: String, Sendable, Equatable {
        case drained, down, maint, failedJob, lease
    }

    struct Fault: Equatable, Sendable {
        let kind: FaultKind
        /// The plot it concerns; nil for an unplaced lease.
        let plotID: String?
        /// Short hover phrase, e.g. "n8 drained", "job 96199 FAILED", "lease exp 8m".
        let label: String
        /// When it began, if an event dated it.
        var at: Date?
    }

    struct HotGPU: Equatable, Sendable {
        let plotID: String
        let node: String
        let celsius: Double
    }

    struct JobBeat: Equatable, Sendable {
        let jobID: String
        let user: String
        let gpus: Int
        let own: Bool
        let plotIDs: [String]
        let at: Date
    }

    /// Event memory the simulation keeps for the vignettes.
    static let memory: TimeInterval = 1_800

    var totalGPUs = 0
    var usedGPUs = 0
    var pendingGPU = 0
    var load = 0.0
    var tier: WeatherTier = .calm
    /// Mean fresh GPU utilization (0...1) over GPU nodes; nil without telemetry.
    var utilization: Double?
    /// Distinct running jobs owned by the viewer.
    var ownJobs = 0
    var hot: [HotGPU] = []
    var faults: [Fault] = []
    var ruinTiers: [String: RuinTier] = [:]
    var repairPlots = Set<String>()
    var ruinAprons: [CGRect] = []
    var circuits = CityBlockPower.Circuits()
    var busiestHost: String?
    var firstFreeGPU: CGPoint?
    var ownMilestone: Date?
    /// Most recent `jobStarted` / clean `jobCompleted` in memory.
    var started: JobBeat?
    var completed: JobBeat?
    /// Latest GPU `jobQueued`.
    var queuedAt: Date?
    /// Latest still-active expiring lease.
    var leaseMinutes: Int?
    var leaseAt: Date?

    var freeGPUs: Int { max(0, totalGPUs - usedGPUs) }
    var freeFraction: Double { totalGPUs > 0 ? Double(freeGPUs) / Double(totalGPUs) : 0 }
    var hottest: HotGPU? { hot.max { $0.celsius < $1.celsius } }

    /// Keep the route seeds on abandoned blocks even when a collapsed
    /// block is first in scheduler order. Kings use their own site lookup.
    var hauntedPlotIDs: [String] {
        let abandoned = ruinTiers.compactMap { $0.value == .abandoned ? $0.key : nil }.sorted()
        let collapsed = ruinTiers.compactMap { $0.value == .collapsed ? $0.key : nil }.sorted()
        return abandoned + collapsed
    }

    static func make(scape: CityScape, mood: ClusterMood, vitals: ClusterVitals, identity: ClusterIdentity,
                     events: [StampedWorldEvent], date: Date, sites: [String: SiteLifecycle]? = nil) -> CityMythicSignals {
        var out = CityMythicSignals(totalGPUs: vitals.totalGPUs, usedGPUs: vitals.usedGPUs, pendingGPU: mood.pendingGPU,
                                    load: mood.load, tier: mood.tier)
        var utilSum = 0.0, utilCount = 0
        var ownJobs = Set<String>()
        var faultedNodes: [String: (tier: RuinTier, index: Int)] = [:]
        for plot in scape.plots {
            let node = plot.node
            let tier = if let sites { sites[plot.id]?.health } else { RuinTier.tier(for: plot) }
            if plot.id == vitals.busiestPlotID { out.busiestHost = node.name }
            if let tier {
                out.ruinTiers[plot.id] = tier
                if tier.dark {
                    let apron = CityVoxelRuins.apron(of: plot)
                    out.ruinAprons.append(apron)
                    if !plot.isCivic { out.circuits.add(apron, tier: tier) }
                }
            }
            if !plot.isCivic, plot.mode == .vacant, tier == nil, out.firstFreeGPU == nil {
                out.firstFreeGPU = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
            }
            if !plot.isCivic {
                if let celsius = mood.slotTelemetry(plotID: plot.id)?.temperatureCelsius, celsius.isFinite,
                   celsius >= ClusterMood.hotTemperatureCelsius {
                    out.hot.append(HotGPU(plotID: plot.id, node: node.name, celsius: celsius))
                }
                if let mood = mood.nodesByPlotID[plot.id], let utilization = mood.utilization, utilization.isFinite {
                    utilSum += utilization
                    utilCount += 1
                }
                for job in node.jobs where job.state == "RUNNING" && identity.isOwn(job.user) { ownJobs.insert(job.id) }
            }
            guard let tier else { continue }
            let prior = faultedNodes[node.name]
            if let prior, prior.tier >= tier { continue }
            let fault = switch tier {
            case .collapsed: Fault(kind: .down, plotID: plot.id, label: "\(node.name) down")
            case .abandoned: Fault(kind: .drained, plotID: plot.id, label: "\(node.name) drained")
            case .quarantined: Fault(kind: .maint, plotID: plot.id, label: "\(node.name) quarantined")
            }
            if let prior {
                out.faults[prior.index] = fault
                faultedNodes[node.name] = (tier, prior.index)
            } else {
                faultedNodes[node.name] = (tier, out.faults.count)
                out.faults.append(fault)
            }
        }
        if utilCount > 0 { out.utilization = utilSum / Double(utilCount) }
        out.ownJobs = ownJobs.count
        return events.isEmpty ? out : out.applying(events: events, date: date)
    }

    /// Apply to the immutable, event-free observation. A changing event age
    /// does not require a new scan of all hosts or a telemetry reduction.
    func applying(events: [StampedWorldEvent], date: Date, leases: CityLeaseLedger? = nil) -> Self {
        var out = self
        // Newest first: select the latest edge of each kind.
        var failedJobs = Set<String>()
        for stamped in events.reversed() {
            let age = date.timeIntervalSince(stamped.date)
            guard age >= 0, age <= Self.memory else { continue }
            if out.ownMilestone == nil {
                switch stamped.event {
                case .jobStarted(_, _, _, true), .jobCompleted(_, _, true, true, _):
                    out.ownMilestone = stamped.date
                default: break
                }
            }
            switch stamped.event {
            case let .jobStarted(job, plotIDs, _, isOwn) where out.started == nil:
                out.started = JobBeat(jobID: job.id, user: job.user, gpus: max(1, job.requestedGPUCount ?? plotIDs.count),
                                      own: isOwn, plotIDs: plotIDs, at: stamped.date)
            case let .jobCompleted(job, plotIDs, confirmed, isOwn, _) where out.completed == nil && confirmed:
                out.completed = JobBeat(jobID: job.id, user: job.user, gpus: max(1, job.requestedGPUCount ?? plotIDs.count),
                                        own: isOwn, plotIDs: plotIDs, at: stamped.date)
            case let .jobFailedOrCancelled(job, plotIDs, state):
                guard CityBlockPower.isIncident(state), failedJobs.insert(job.id).inserted else { break }
                if age < CityBlockPower.repairDuration { out.repairPlots.formUnion(plotIDs) }
                guard age < CityWorldDirector.cropCircleLife else { break }
                out.faults.append(Fault(kind: .failedJob, plotID: plotIDs.first,
                                        label: "job \(job.id) \(state.uppercased())", at: stamped.date))
            case let .jobQueued(job) where out.queuedAt == nil && (job.requestedGPUCount ?? 0) > 0:
                out.queuedAt = stamped.date
            case let .leaseExpiring(leaseID, plotID, remaining) where out.leaseAt == nil:
                let left = if let leases { leases.entries[leaseID]?.warning(at: date)?.timeIntervalSince(date) ?? 0 }
                    else { Double(remaining) - age }
                guard left > 0 else { break }
                out.leaseAt = stamped.date
                out.leaseMinutes = max(1, Int((left / 60).rounded(.up)))
                out.faults.append(Fault(kind: .lease, plotID: plotID,
                                        label: "lease exp \(out.leaseMinutes!)m", at: stamped.date))
            default:
                break
            }
        }
        return out
    }
}

/// The live sky is drawn before the simulation ticks. Both layers must read
/// the same signals, including when a showcase isolates just one legend.
struct CitySkyOmens: Equatable, Sendable {
    let abyss: CityFantasyFrame.Cthulhu.Stage?
    let carcosa: Bool
    let doomsday: Bool

    init(frame: CityFantasyFrame) {
        abyss = frame.cthulhu?.stage
        carcosa = frame.yellowKing != nil
        doomsday = frame.doomsday
    }

    init(signals: CityMythicSignals, showcase: CityFantasyShowcase?) {
        if let showcase {
            abyss = showcase == .cthulhu || showcase == .eldritch ? .risen : nil
            carcosa = showcase == .yellowKing || showcase == .eldritch
            doomsday = showcase == .eldritch && signals.tier == .storm
            return
        }
        // A node may have several GPU profiles, each with its own plot.
        // Only the director's node-deduplicated faults count as separate losses.
        carcosa = signals.ruinTiers.values.contains(.collapsed)
        doomsday = carcosa && (signals.tier == .storm || signals.faults.count { $0.kind == .down } >= 2)
        if doomsday || signals.tier == .storm || signals.load >= 0.90 || signals.pendingGPU >= 6 || signals.hot.count >= 2 {
            abyss = .risen
        } else if signals.tier == .surge || signals.pendingGPU >= 3 || !signals.hot.isEmpty {
            abyss = .stirring
        } else {
            abyss = nil
        }
    }

    static let moons = [CGPoint(x: 0.147, y: 0.114), CGPoint(x: 0.201, y: 0.079)]
    static let blackStars = [CGPoint(x: 0.064, y: 0.12), CGPoint(x: 0.102, y: 0.066),
                             CGPoint(x: 0.222, y: 0.148), CGPoint(x: 0.266, y: 0.109),
                             CGPoint(x: 0.74, y: 0.067), CGPoint(x: 0.824, y: 0.136),
                             CGPoint(x: 0.868, y: 0.099), CGPoint(x: 0.942, y: 0.182)]

    func blackStarVisibility(night: Double) -> Double {
        doomsday ? 1 : (carcosa ? min(1, max(0, (night - 0.3) / 0.55)) : 0)
    }

    static func lightning(_ time: TimeInterval) -> Double {
        let phase = time.truncatingRemainder(dividingBy: 13.7)
        return max(0, 1 - abs(phase - 0.16) * 6, 0.57 - abs(phase - 0.48) * 4)
    }
}

// MARK: - Vignettes

/// What every fantasy vignette is doing this frame. Pure data: the
/// renderer only paints it, the simulation only reacts to it.
struct CityFantasyFrame: Sendable, Equatable {
    enum Emote: Sendable, Equatable { case question, alarm }

    struct Actor: Sendable, Equatable {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
        /// World heading in radians (0 = +X).
        var heading: CGFloat
        /// Walk/bob clock 0...1.
        var phase: Double
        var opacity: Double = 1
        var emote: Emote?
        var walking = false
    }

    struct AlienVisit: Sendable, Equatable {
        let landing: CityFantasySites.Landing
        let ufo: CityWorldDirector.UFOEvent
        /// 0...1 tractor beam strength.
        let beam: Double
        let scouts: [Actor]
        let elapsed: TimeInterval
        /// Why they came, e.g. "Alien scouts · lease exp 12m".
        var reasonText = ""
    }

    struct CropCircle: Sendable, Equatable {
        let center: CGPoint
        /// Pressed blades recover after the saucer leaves.
        let opacity: Double
    }

    struct Meteor: Sendable, Equatable {
        let site: CGPoint
        /// 0...1 while the fireball falls.
        let fall: Double?
        /// 0...1 time through the initial dust and spark burst.
        let impact: Double?
        /// 0...1 visibility of the crater and its surrounding blast scar.
        let crater: Double
        /// 1 white-hot, 0 cold glass.
        let heat: Double
        let reentrySmoke: Double
        let steam: Double
        let elapsed: TimeInterval
        /// A multi-GPU or own job lands a bigger fireball.
        var grand = false
        var reasonText = ""
    }

    struct ShootingStar: Sendable, Equatable {
        /// Normalised viewport coordinates.
        let start: CGPoint
        let end: CGPoint
        let progress: Double
    }

    struct Kaiju: Sendable, Equatable {
        var skyBeam: CGFloat = 0
        var charge: Double = 0
        /// Live GPU heat behind the charge; nil leaves the kaiju's own reason.
        var reasonText: String?
    }

    struct Golem: Sendable, Equatable {
        var runes: Double = 0
        var birds = 0
        var ward: Double = 0
        /// Center and radius of the golem's defended terrace in world units.
        var center: CGPoint = .zero
        var radius: CGFloat = 0
        var reasonText: String?
    }

    struct Cthulhu: Sendable, Equatable {
        enum Stage: Sendable, Equatable { case stirring, risen }
        let site: CGPoint
        let stage: Stage
        /// 0...1 how far the body has breached the surface.
        let rise: Double
        /// Animation clock in seconds (0 under reduce motion).
        let clock: Double
        let reasonText: String
        var monoliths: [CityAbyssMonolith] = []
    }

    struct YellowKing: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        /// Hover height of the hem above the ground.
        let z: CGFloat
        /// 0...1 with the number of live faults.
        let intensity: Double
        let clock: Double
        let reasonText: String
    }

    struct Dragon: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let heading: CGFloat
        let wing: Double
        let opacity: Double
        var elapsed: TimeInterval = 0
        var reasonText = ""
    }

    struct FairyRing: Sendable, Equatable {
        let center: CGPoint
        let glow: Double
        var reasonText = ""
    }

    var alien: AlienVisit?
    var cropCircle: CropCircle?
    var meteor: Meteor?
    var stars: [ShootingStar] = []
    var doomsday = false
    var kaiju = Kaiju()
    var golem = Golem()
    var dragon: Dragon?
    var fairy: FairyRing?
    var cthulhu: Cthulhu?
    var yellowKing: YellowKing?
    /// Shambler hover text, shared by the whole pack.
    var zombieReasonText = ""
    /// Walkers near these points hurry away with a "!".
    var startle: [CGPoint] = []
    var startleReason = ""
    /// Scholars walk over to study this crater while it smokes.
    var studySite: CGPoint?

    static let empty = CityFantasyFrame()

    /// Cthulhu, the Yellow King or shamblers: the cluster is in trouble.
    var hasEldritch: Bool { cthulhu != nil || yellowKing != nil || !zombieReasonText.isEmpty }

    /// True when nothing but the always-on quiet details (golem runes and
    /// birds, the fairy grove's insects) is showing.
    var isQuiet: Bool {
        alien == nil && cropCircle == nil && meteor == nil && stars.isEmpty && !hasEldritch && kaiju.skyBeam == 0
            && golem.ward == 0 && dragon == nil
    }

    /// Live hover text for a painted mythic entity; nil once it has gone.
    func reasonText(for kind: CityFantasyKind) -> String? {
        let text: String? = switch kind {
        case .cthulhu: cthulhu?.reasonText
        case .yellowKing: yellowKing?.reasonText
        case .meteor: meteor?.reasonText
        case .dragon: dragon?.reasonText
        case .alien: alien?.reasonText
        case .zombie: zombieReasonText.isEmpty ? nil : zombieReasonText
        case .fairyRing: fairy?.reasonText
        }
        return text?.isEmpty == false ? text : nil
    }
}

/// Mythic entities that carry hover/tap text.
enum CityFantasyKind: String, CaseIterable, Sendable {
    case cthulhu, yellowKing, meteor, dragon, alien, zombie, fairyRing
}

enum CityWorldDirector {
    static let panicDuration: TimeInterval = 7.5
    static let alienPeriod: TimeInterval = 300
    static let alienVisit: TimeInterval = 40
    fileprivate static let cropCircleLife: TimeInterval = 55
    static let meteorFallDuration: TimeInterval = 2.2
    static let meteorAcceleration = 1.35

    /// One trajectory for the lookout, light, painted trail and impact.
    static func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let u = CGFloat(pow(min(max(fall, 0), 1), meteorAcceleration))
        return (site.x - 31 * (1 - u), site.y + 16 * (1 - u), 42 * (1 - u))
    }

    static let meteorLife: TimeInterval = 190
    static let kaijuBeamPeriod: TimeInterval = 26
    static let dragonFlight: TimeInterval = 56
    /// Alien scouts are slightly shorter than the townspeople.
    static let scoutTexels = 22

    private static func hash(_ tag: String, _ cycle: Int) -> Double {
        CityWorldDirector.unitSeed("\(tag)#\(cycle)")
    }

    private static func ease(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func window(_ x: Double, _ a: Double, _ b: Double) -> Double {
        min(max((x - a) / (b - a), 0), 1)
    }

    /// Live cadences: each only runs while its cluster condition holds.
    static let pendingVisitPeriod: TimeInterval = 150
    static let headroomDragonPeriod: TimeInterval = 180
    static let completionStarBurst: TimeInterval = 8

    static func vignettes(
        layout: CityFantasyLayout,
        date: Date,
        sky: Sky,
        showcase: CityFantasyShowcase?,
        reduceMotion: Bool,
        patrol: CityWorldDirector.UFOEvent,
        patrolBusy: Bool = false,
        kaiju: CityWorldDirector.KaijuPose,
        plots: [CityPlot] = []
    ) -> CityFantasyFrame {
        var out = CityFantasyFrame()
        let signals = sky.signals
        let policy = sky.policy
        let now = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let sites = layout.sites
        let live = showcase == nil
        let eldritch = showcase == .eldritch
        func age(_ at: Date?) -> TimeInterval? {
            guard let at else { return nil }
            let seconds = date.timeIntervalSince(at)
            return seconds >= 0 ? seconds : nil
        }

        // Alien scouts: an expiring lease, queued GPU work, or night recon
        // over open GPUs. Only a full storm grounds the saucer, and a saucer
        // already investigating (a lease, a launch, a drain) is never recalled.
        if let meadow = sites.landing {
            var visit: (elapsed: TimeInterval, scouts: Int, reason: String, target: CGPoint, kind: CityFantasySites.InspectKind)?
            var pressed = 0.0
            func consider(_ elapsed: TimeInterval, _ scouts: Int, _ reason: @autoclosure () -> String,
                          target: CGPoint = CityVehicleSystem.queueHead, kind: CityFantasySites.InspectKind = .queue) {
                guard elapsed < cropCircleLife else { return }
                if elapsed < alienVisit {
                    guard visit == nil else { return }
                    visit = (elapsed, scouts, reason(), target, kind)
                }
                // No longer an active visit once the hull rejoins the patrol,
                // but the meadow can still show the mark it left behind.
                pressed = max(pressed, ease(window(elapsed, 5, 9))
                    * (1 - ease(window(elapsed, alienVisit + 2, cropCircleLife))))
            }

            let pending = signals.pendingGPU
            let queueText = pending > 0
                ? "Alien scouts · tracking \(pending) queued GPU \(pending == 1 ? "job" : "jobs")"
                : "Alien scouts · a job just queued"
            let reconText = "Alien scouts · scanning \(signals.freeGPUs) free \(signals.freeGPUs == 1 ? "GPU" : "GPUs")"
            if showcase == .alien {
                consider(18, 2, pending > 0 ? queueText : reconText,
                         target: signals.firstFreeGPU ?? CityVehicleSystem.queueHead,
                         kind: signals.firstFreeGPU == nil ? .queue : .freeGPU)
            } else if live, !reduceMotion, !patrolBusy, signals.tier < .storm, !policy.golemStormWard {
                // The patrol saucer answers the lease warning itself; scouts
                // land as a reminder every period while it is still expiring.
                for fault in signals.faults where fault.kind == .lease {
                    guard let elapsed = age(fault.at), elapsed >= alienPeriod,
                          let plot = plots.first(where: { $0.id == fault.plotID }) else { continue }
                    let target = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
                    consider(elapsed.truncatingRemainder(dividingBy: alienPeriod), 2, "Alien scouts · \(fault.label)",
                             target: target, kind: .lease)
                }
                if policy.meteorsAllowed, let crater = sites.crater, let elapsed = age(signals.started?.at),
                   elapsed >= UFOInvestigation.duration {
                    consider(elapsed - UFOInvestigation.duration, 2, "Alien scouts · studying a meteor crater",
                             target: crater, kind: .crater)
                }
                if let into = age(signals.queuedAt) {
                    consider(into, pending > 1 ? 2 : 1, queueText)
                }
                if pending > 0 {
                    consider(now.truncatingRemainder(dividingBy: pendingVisitPeriod), pending > 1 ? 2 : 1, queueText)
                }
                if signals.freeGPUs > 0, policy.alienVisitsAllowed {
                    consider(now.truncatingRemainder(dividingBy: alienPeriod), signals.freeGPUs >= 4 ? 2 : 1, reconText,
                             target: signals.firstFreeGPU ?? meadow.target, kind: .freeGPU)
                }
            }
            if pressed > 0 { out.cropCircle = .init(center: meadow.center, opacity: pressed) }
            if let visit {
                let dx = visit.target.x - meadow.center.x, dy = visit.target.y - meadow.center.y
                let reach = 1.05 / max(1, hypot(dx, dy))
                let inspect = CGPoint(x: meadow.center.x + dx * reach, y: meadow.center.y + dy * reach)
                let landing = CityFantasySites.Landing(center: meadow.center, target: visit.target,
                                                      kind: visit.kind, inspect: inspect)
                let active = alienFrame(landing: landing, elapsed: visit.elapsed, patrol: patrol, scouts: visit.scouts,
                                        reason: visit.reason)
                out.alien = active
                for scout in active.scouts where scout.opacity > 0.5 && scout.z < 0.1 {
                    out.startle.append(CGPoint(x: scout.x, y: scout.y))
                }
            }
        }

        // Shooting stars (drawn by the backdrop) and the launch meteor.
        out.stars = sky.stars
        if let site = sites.crater {
            var strike: (elapsed: TimeInterval, grand: Bool, reason: String)?
            if showcase == .meteor {
                // The crater has settled, but its steam and the entry trail are both still visible.
                strike = (7, true, signals.started.map(meteorText) ?? "Meteor · awaiting the next job launch")
            } else if live, policy.meteorsAllowed, let started = signals.started,
                      let elapsed = age(started.at), elapsed < meteorLife {
                strike = (elapsed, started.gpus >= 2 || started.own, meteorText(started))
            }
            if let strike {
                let (elapsed, grand, reason) = strike
                let landingTime = meteorFallDuration
                let burstEnd = landingTime + 2.4
                let fall = elapsed < landingTime ? elapsed / landingTime : nil
                let impact = elapsed >= landingTime && elapsed < burstEnd ? window(elapsed, landingTime, burstEnd) : nil
                let crater = elapsed < landingTime ? 0 : 1 - window(elapsed, 150, meteorLife)
                let heat = 1 - 0.85 * window(elapsed, 4, 150)
                let smoke = window(elapsed, 0, 0.35) * (1 - ease(window(elapsed, burstEnd, 12)))
                let steam = ease(window(elapsed, landingTime, 3.8)) * (1 - ease(window(elapsed, 38, 145)))
                out.meteor = .init(site: site, fall: fall, impact: impact, crater: crater, heat: heat,
                                   reentrySmoke: smoke, steam: steam, elapsed: elapsed, grand: grand, reasonText: reason)
                if elapsed > 6 && elapsed < 150 { out.studySite = site }
            }
        }

        // The director supplies the cause. Only the population owns bodies,
        // contacts and recovery, including during a showcase.
        if live && policy.zombieHour || showcase == .zombies {
            if let fault = signals.faults.first(where: { fault in
                guard let id = fault.plotID, let tier = signals.ruinTiers[id] else { return false }
                return (tier == .abandoned && fault.kind == .drained) || (tier == .collapsed && fault.kind == .down)
            }) {
                out.zombieReasonText = "Shamblers · \(fault.label)"
            } else if showcase == .zombies {
                out.zombieReasonText = "Shamblers · a drained node"
            }
        }

        // Kaiju: dorsal charge with GPU heat; sky-breath under heavy load.
        let heat = max(signals.load, signals.utilization ?? 0)
        let charge = ease(window(heat, 0.5, 0.78))
        let breath = heat >= 0.78 || signals.tier >= .surge
        if showcase == .kaijuBeam || eldritch {
            out.kaiju.skyBeam = 0.95
            out.kaiju.charge = 1
        } else if live, charge > 0 || breath, kaiju.state != .roarSalute {
            if reduceMotion {
                out.kaiju.charge = charge
            } else if breath {
                let into = now.truncatingRemainder(dividingBy: kaijuBeamPeriod)
                out.kaiju.charge = max(0.6 * charge, window(into, 0, 2) * (1 - window(into, 5.5, 7)))
                if into > 2, into < 5.5 { out.kaiju.skyBeam = CGFloat(sin((into - 2) / 3.5 * .pi)) }
            } else {
                out.kaiju.charge = charge * (0.7 + 0.3 * sin(now * 1.3))
            }
        }
        if out.kaiju.charge > 0 || out.kaiju.skyBeam > 0 {
            let gauge = signals.utilization.map { "GPU util \(Int(($0 * 100).rounded()))%" }
                ?? "\(signals.usedGPUs)/\(signals.totalGPUs) GPUs allocated"
            let own = signals.ownJobs > 0 ? " · \(signals.ownJobs) own \(signals.ownJobs == 1 ? "job" : "jobs")" : ""
            out.kaiju.reasonText = "Kaiju · \(breath || eldritch || showcase == .kaijuBeam ? "sky-breath" : "dorsal plates charging")"
                + " · \(gauge)\(own)"
        }

        // Cthulhu: rises from the lagoon as load, queue and heat climb.
        let omens = sky.omens
        out.doomsday = omens.doomsday
        if let stage = omens.abyss, let site = layout.abyss {
            out.cthulhu = .init(site: site, stage: stage, rise: stage == .risen ? 1 : 0.3, clock: now,
                                reasonText: cthulhuText(stage, signals), monoliths: layout.abyssMonoliths)
        }

        // Carcosa follows structural collapse, never an expired sensor.
        if omens.carcosa {
            let collapsed = signals.faults.filter { fault in
                fault.kind == .down && fault.plotID.flatMap { signals.ruinTiers[$0] } == .collapsed
            }
            let site = collapsed.lazy.compactMap { $0.plotID.flatMap { layout.kingSites[$0] } }.first ?? sites.omen
            if let site {
                let count = collapsed.count
                let labels = collapsed.prefix(2).map(\.label)
                var reason = labels.isEmpty ? "The Yellow King · watching the plaza"
                    : "The Yellow King · " + labels.joined(separator: " · ")
                if count > 2 { reason += " · +\(count - 2) more" }
                out.yellowKing = .init(x: site.x, y: site.y,
                                       z: 0.34 + (reduceMotion ? 0 : 0.1 * CGFloat(sin(now * 1.1))),
                                       intensity: count == 0 ? 0.8 : min(1, 0.45 + 0.2 * Double(count - 1)),
                                       clock: now, reasonText: reason)
                out.startle.append(site)
            }
        }

        // Moss Golem: wards against the eldritch and storms; calm runes and
        // songbirds only while the cluster is healthy.
        var threats: [String] = []
        if let cthulhu = out.cthulhu { threats.append(cthulhu.stage == .risen ? "risen Cthulhu" : "stirring Cthulhu") }
        if out.yellowKing != nil { threats.append("the Yellow King") }
        if !out.zombieReasonText.isEmpty { threats.append("shamblers") }
        if policy.golemStormWard { threats.append("the storm") }
        let ward = !threats.isEmpty || showcase == .golemWard
        let healthy = signals.faults.isEmpty && signals.tier <= .active && !policy.wet
        out.golem.ward = ward ? 1 : 0
        out.golem.center = layout.wardCenter
        out.golem.radius = layout.wardRadius
        out.golem.runes = healthy && !ward ? 1 : (showcase == .golemWard ? 0.6 : 0)
        out.golem.birds = healthy && policy.golemBirds && !ward ? 2 : 0
        if ward {
            out.golem.reasonText = threats.isEmpty ? "Moss Golem · warding the town"
                : "Moss Golem · warding against \(threats.joined(separator: ", "))"
        } else if out.golem.runes > 0 {
            out.golem.reasonText = "Moss Golem · calm runes · cluster healthy (0 faults)"
        }

        // Sky-Dragon: a clean completion, or a lap of healthy headroom.
        var flight: (into: TimeInterval, reason: String)?
        let headroomText = "Sky-Dragon · \(signals.freeGPUs)/\(signals.totalGPUs) GPUs free"
        if showcase == .dragon {
            flight = (dragonFlight * 0.807, signals.completed.map { "Sky-Dragon · job \($0.jobID) completed" } ?? headroomText)
        } else if live, !reduceMotion, policy.dragonGlide > 0 {
            if let into = age(signals.completed?.at), into < dragonFlight, let job = signals.completed {
                flight = (into, "Sky-Dragon · job \(job.jobID) completed")
            } else if signals.totalGPUs > 0, signals.freeFraction >= 0.25, signals.faults.isEmpty {
                let into = now.truncatingRemainder(dividingBy: headroomDragonPeriod)
                if into < dragonFlight { flight = (into, headroomText) }
            }
        }
        if let flight, layout.dragonPath.length > 0 {
            let u = flight.into / dragonFlight
            let (point, tangent) = layout.dragonPath.sampleTangent(distance: layout.dragonPath.length * u)
            let fade = window(u, 0, 0.08) * (1 - window(u, 0.92, 1))
            out.dragon = .init(x: point.x, y: point.y,
                               z: 26 + 1.6 * CGFloat(sin(flight.into * 0.7)),
                               heading: atan2(tangent.dy, tangent.dx),
                               wing: (flight.into * 0.85).truncatingRemainder(dividingBy: 1),
                               opacity: fade * (live ? policy.dragonGlide : 1), elapsed: flight.into, reasonText: flight.reason)
        }

        // Free headroom controls the size of the dancing swarm.
        if let ring = sites.fairyRing {
            let free = signals.freeGPUs
            let share = signals.totalGPUs > 0 ? ease(window(signals.freeFraction, 0, 0.5)) : 0
            out.fairy = .init(center: ring, glow: share * max(0.35, policy.fairyGlow),
                              reasonText: free > 0 ? "Fairy Ring · \(free) \(free == 1 ? "GPU" : "GPUs") free"
                                  : "Fairy Ring · dormant · every GPU busy")
        }

        if out.yellowKing != nil {
            out.startleReason = "Keeping clear of the Yellow King"
        } else if out.alien != nil {
            out.startleReason = "Spotted an alien scout"
        }
        return out
    }

    static func meteorText(_ job: CityMythicSignals.JobBeat) -> String {
        "Meteor · job \(job.jobID) launched (\(job.user))" + (job.gpus > 1 ? " · \(job.gpus) GPUs" : "")
    }

    static func cthulhuText(_ stage: CityFantasyFrame.Cthulhu.Stage, _ signals: CityMythicSignals) -> String {
        var parts: [String] = []
        let gpus = signals.totalGPUs > 0 ? "\(signals.usedGPUs)/\(signals.totalGPUs) GPUs" : nil
        let hot = signals.hottest.map { hottest in
            let n = signals.hot.count
            return "\(n) hot \(n == 1 ? "GPU" : "GPUs") (\(Int(hottest.celsius.rounded()))°C)"
        }
        let queued = signals.pendingGPU > 0 ? "\(signals.pendingGPU) queued" : nil
        if stage == .risen {
            parts = [gpus, queued, hot].compactMap { $0 }
        } else {
            parts = [hot, signals.pendingGPU >= 3 ? queued : nil].compactMap { $0 }
            if parts.isEmpty, let gpus { parts.append(gpus) }
        }
        if parts.isEmpty { parts.append(signals.tier == .storm ? "storm tide" : "the deep stirs") }
        return "Cthulhu \(stage == .risen ? "risen" : "stirring") · " + parts.joined(separator: " · ")
    }

    /// Pixel shooting stars for the backdrop: a burst when a job completes
    /// on a clear night, and a steady trickle while GPUs stand open. Pure in
    /// (date, policy, signals, showcase).
    static func shootingStars(date: Date, policy: CityWorldPolicy, signals: CityMythicSignals,
                              showcase: CityFantasyShowcase?, reduceMotion: Bool) -> [CityFantasyFrame.ShootingStar] {
        let staged = showcase == .meteor || showcase == .alien
        guard !reduceMotion || staged else { return [] }
        var stars: [CityFantasyFrame.ShootingStar] = []
        func star(slot: String, cycle: Int, progress: Double) {
            let seed = hash("star\(slot)", cycle)
            let sx = 0.12 + 0.76 * seed
            let sy = 0.04 + 0.16 * hash("stary\(slot)", cycle)
            let dir: CGFloat = seed < 0.5 ? 1 : -1
            let length = 0.10 + 0.08 * hash("starl\(slot)", cycle)
            stars.append(.init(start: CGPoint(x: sx, y: sy),
                               end: CGPoint(x: sx + Double(dir) * length, y: sy + length * 0.42),
                               progress: progress))
        }
        if showcase == nil, !policy.wet, policy.night >= 0.35, let job = signals.completed {
            let since = date.timeIntervalSince(job.at)
            if since >= 0, since < completionStarBurst {
                let cycle = Int(job.at.timeIntervalSinceReferenceDate)
                for k in 0..<3 {
                    let into = since - Double(k) * 0.7
                    if into >= 0, into < 1.1 { star(slot: "done\(k)", cycle: cycle, progress: into / 1.1) }
                }
            }
        }
        let open = signals.freeGPUs > 0
        guard staged || (showcase == nil && policy.shootingStars && open) else { return stars }
        let clock = staged ? 4.5 : date.timeIntervalSinceReferenceDate
        let slots = staged || signals.freeFraction >= 0.5 ? 2 : 1
        for (slot, period) in [11.0, 17.0].prefix(slots).enumerated() {
            let cycle = Int(floor(clock / period))
            let into = clock - Double(cycle) * period
            guard into < 1.1 else { continue }
            star(slot: "\(slot)", cycle: cycle, progress: into / 1.1)
        }
        return stars
    }

    static func alienFrame(landing: CityFantasySites.Landing, elapsed e: TimeInterval,
                           patrol: CityWorldDirector.UFOEvent, scouts count: Int,
                           reason: String) -> CityFantasyFrame.AlienVisit {
        let hoverZ: CGFloat = 13
        let approach = ease(window(e, 0, 5)) * (1 - ease(window(e, 35, 40)))
        let ufo = CityWorldDirector.UFOEvent(
            x: patrol.x + (landing.center.x - patrol.x) * approach,
            y: patrol.y + (landing.center.y - patrol.y) * approach,
            altitude: patrol.altitude + (hoverZ - patrol.altitude) * approach,
            beam: CGFloat(max(0.5 * window(e, 5, 6.2) * (1 - window(e, 33.5, 35)), patrol.beam * (1 - approach))),
            tint: .cyan,
            reasonText: reason
        )
        let beam = window(e, 5, 6.2) * (1 - window(e, 33.5, 35))
        let dx = landing.inspect.x - landing.center.x, dy = landing.inspect.y - landing.center.y
        let length = max(0.001, hypot(dx, dy))
        let side = CGVector(dx: -dy / length, dy: dx / length)
        var scouts: [CityFantasyFrame.Actor] = []
        for index in 0..<count {
            let lane: CGFloat = count == 1 ? 0 : (index == 0 ? -0.42 : 0.42)
            let down = window(e, 5.4 + Double(index), 7.4 + Double(index))
            let up = window(e, 31 + Double(index) * 0.6, 33 + Double(index) * 0.6)
            let out = ease(window(e, 8.5, 15))
            let back = ease(window(e, 25, 30.5))
            let travel = out * (1 - back)
            let walking = (e > 8.5 && e < 15) || (e > 25 && e < 30.5)
            let x = landing.center.x + dx * CGFloat(travel) + side.dx * lane
            let y = landing.center.y + dy * CGFloat(travel) + side.dy * lane
            let heading: CGFloat = e > 25 && e < 30.5 ? atan2(-dy, -dx) : atan2(dy, dx)
            let inspecting = e >= 15 && e < 25
            let emote: CityFantasyFrame.Emote? = inspecting && (index == 0 || e > 18) ? .question : nil
            let lift = CGFloat(1 - down) * 5 + CGFloat(up) * 5
            scouts.append(.init(x: x, y: y, z: lift, heading: heading,
                                phase: (e * 1.6 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1),
                                opacity: down * (1 - up), emote: emote, walking: walking))
        }
        return .init(landing: landing, ufo: ufo, beam: beam, scouts: scouts, elapsed: e, reasonText: reason)
    }

}

// MARK: - Street and river response

/// Temporary crowd rules layered over the checked, unchanged walk graph.
/// An edge may leave a hazard, but cannot take a walker farther into one.
struct CityPedestrianHazards: Equatable {
    enum Threat: Equatable {
        case lagoon, king, blight

        var reason: String {
            switch self {
            case .lagoon: return "Hurrying inland from the lagoon"
            case .king: return "Keeping clear of the Yellow King"
            case .blight: return "Avoiding the blighted sidewalk"
            }
        }
    }

    struct King: Equatable {
        let center: CGPoint
        let radius: CGFloat
    }

    var river: CGPoint?
    var king: King?
    var blight: [CGRect] = []

    var isEmpty: Bool { river == nil && king == nil && blight.isEmpty }

    func threat(at point: CGPoint) -> Threat? {
        if atWaterfront(point) { return .lagoon }
        if let king, squaredDistance(point, king.center) < king.radius * king.radius { return .king }
        if blight.contains(where: { $0.contains(point) }) { return .blight }
        return nil
    }

    func affects(_ point: CGPoint, threat: Threat) -> Bool {
        switch threat {
        case .lagoon: return atWaterfront(point)
        case .king: return king.map { squaredDistance(point, $0.center) < $0.radius * $0.radius } ?? false
        case .blight: return blight.contains { $0.contains(point) }
        }
    }

    func canTraverse(from a: CGPoint, to b: CGPoint) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0.000_000_001 else { return true }
        if let king {
            let x = a.x - king.center.x, y = a.y - king.center.y
            let dot = x * dx + y * dy
            let radius = king.radius * king.radius
            if x * x + y * y < radius {
                // Inside at onset: only the outward half-plane is legal.
                if dot < -0.000_001 { return false }
            } else {
                let t = min(1, max(0, -dot / length))
                if (x + t * dx) * (x + t * dx) + (y + t * dy) * (y + t * dy) < radius { return false }
            }
        }
        for rect in blight {
            if rect.contains(a) {
                // Move toward a nearest exit, not through the affected plot.
                let west = a.x - rect.minX, east = rect.maxX - a.x
                let north = a.y - rect.minY, south = rect.maxY - a.y
                let nearest = min(west, east, north, south) + 0.001
                if !(west <= nearest && dx < 0 || east <= nearest && dx > 0 ||
                     north <= nearest && dy < 0 || south <= nearest && dy > 0) { return false }
            } else if Self.intersects(rect, from: a, dx: dx, dy: dy) {
                return false
            }
        }
        if river != nil {
            if atWaterfront(a) {
                guard let bank = shoreDepth(a), let next = shoreDepth(b),
                      bank.side == next.side, next.depth >= bank.depth - 0.001 else { return false }
            } else if atWaterfront(b) || atWaterfront(CGPoint(x: a.x + dx / 2, y: a.y + dy / 2)) {
                return false
            }
        }
        return true
    }

    /// Refuge nodes (never crosswalks/bridges) are ranked by proximity and
    /// must be on the same dry bank, farther inland after a lagoon alarm.
    func isRefuge(_ point: CGPoint, from origin: CGPoint) -> Bool {
        guard threat(at: point) == nil else { return false }
        if atWaterfront(origin) {
            guard let start = shoreDepth(origin), let end = shoreDepth(point) else { return false }
            return start.side == end.side && end.depth >= start.depth + 1
        }
        return true
    }

    private func atWaterfront(_ point: CGPoint) -> Bool {
        guard let river, abs(point.x - river.x) < 24, abs(point.y - river.y) < 16,
              let bank = shoreDepth(point) else { return false }
        return (-0.15...5.5).contains(bank.depth)
    }

    private func shoreDepth(_ point: CGPoint) -> (side: CGFloat, depth: CGFloat)? {
        let s = (point.y - 28) / 112
        guard (0...1).contains(s) else { return nil }
        let lateral = point.x - CityScape.riverCenter(s).x
        let half = CityScape.riverHalfWidth(s)
        return lateral < 0 ? (-1, -lateral - half) : (1, lateral - half - CityScape.riverLagoonBulge(s))
    }

    private func squaredDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let x = a.x - b.x, y = a.y - b.y
        return x * x + y * y
    }

    private static func intersects(_ rect: CGRect, from a: CGPoint, dx: CGFloat, dy: CGFloat) -> Bool {
        var enter: CGFloat = 0, leave: CGFloat = 1
        func clip(_ start: CGFloat, _ delta: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Bool {
            if delta == 0 { return low < start && start < high }
            let u = (low - start) / delta, v = (high - start) / delta
            enter = max(enter, min(u, v))
            leave = min(leave, max(u, v))
            return enter < leave
        }
        return clip(a.x, dx, rect.minX, rect.maxX) && clip(a.y, dy, rect.minY, rect.maxY)
    }
}

/// A temporary bend in authored river routes. Flow station never changes:
/// traffic keeps its timetable, wakes follow the bent line, and the watercraft
/// sweep back to their usual lanes when the lagoon quiets down.
struct CityRiverAvoidance: Sendable, Equatable {
    let site: CGPoint
    let strength: CGFloat
    let elapsed: TimeInterval?
    var monolithFootprints: [CGRect] = []

    /// Ducks can turn back, unlike the ferry. Compress their drifting
    /// route into the upstream reach, away from the entire lagoon. A
    /// newly opened view of an ongoing event starts with the flock safe.
    func duckStation(_ station: CGFloat) -> CGFloat {
        let upstream = max(0, (site.y - 28 - 23) / 112)
        let retreat = elapsed != nil ? 1 : strength
        return station * (1 - retreat * (1 - upstream))
    }

    func position(_ point: CGPoint, bankClearance: CGFloat) -> CGPoint {
        let station = (point.y - 28) / 112
        guard (0...1).contains(station), abs(point.y - site.y) < 17 else { return point }
        let lateral = point.x - CityScape.riverCenter(station).x
        return position(station: station, lateral: lateral, bankClearance: bankClearance)
    }

    func position(station: CGFloat, lateral: CGFloat, bankClearance: CGFloat) -> CGPoint {
        let center = CityScape.riverCenter(station)
        let point = CGPoint(x: center.x + lateral, y: center.y)
        guard strength > 0, (0...1).contains(station), abs(point.y - site.y) < 17 else { return point }
        let distance = hypot(point.x - site.x, point.y - site.y)
        let falloff = min(1, max(0, (17 - distance) / 10))
        guard falloff > 0 else { return point }

        let threatStation = (site.y - 28) / 112
        let threatLateral = site.x - CityScape.riverCenter(threatStation).x
        // Steer in river space. Ease through zero if a baseline route
        // changes shoulders; the yaw sample must never jump between lanes.
        let steer = max(-1, min(1, (lateral - threatLateral) / 2))
        let westbound = steer <= 0
        let half = CityScape.riverHalfWidth(station)
        let lens = CityScape.riverIslandHalfLens(station)
        let island = CityScape.riverIslandLateral
        var shift = 4.8 * abs(steer) * strength * falloff * falloff * (3 - 2 * falloff)
        let limit: CGFloat
        if westbound {
            limit = lens > 0 && lateral > island + lens
                ? island + lens + bankClearance : -half + bankClearance
        } else {
            limit = lens > 0 && lateral < island - lens
                ? island - lens - bankClearance : half + CityScape.riverLagoonBulge(station) - bankClearance
        }
        // An already closer route (e.g. at the tip of the island lens)
        // stays on its own shoulder; the clamp never pushes it the wrong way.
        for footprint in monolithFootprints {
            let padded = footprint.insetBy(dx: -bankClearance, dy: -bankClearance)
            let yGap = max(0, padded.minY - point.y, point.y - padded.maxY)
            guard yGap < 1.5 else { continue }
            let weight = 1 - yGap / 1.5
            let room: CGFloat
            if westbound {
                guard point.x >= padded.minX else { continue }
                room = max(0, point.x - padded.maxX)
            } else {
                guard point.x <= padded.maxX else { continue }
                room = max(0, padded.minX - point.x)
            }
            shift = min(shift, shift + (room - shift) * weight)
        }
        let offset = westbound ? -min(shift, max(0, lateral - limit)) : min(shift, max(0, limit - lateral))
        return CGPoint(x: point.x + offset, y: point.y)
    }

    struct Transition {
        private var site: CGPoint?
        private var start: Date = .distantPast
        private var from: CGFloat = 0
        private var to: CGFloat = 0
        private var monolithFootprints: [CGRect] = []
        private static let duration = 1.4

        mutating func sample(_ event: CityFantasyFrame.Cthulhu?, at date: Date,
                             reduceMotion: Bool) -> CityRiverAvoidance? {
            let target: CGFloat = event.map { $0.stage == .risen ? 1 : 0.5 } ?? 0
            if let event, event.site != site || to == 0 {
                monolithFootprints = event.monoliths.map(\.footprint)
            }
            if let event, event.site != site {
                site = event.site
                start = date
                from = 0
                to = target
            } else if to != target || date < start {
                from = strength(at: date)
                to = target
                start = date
            }
            let value = reduceMotion ? to : strength(at: date)
            guard let site, to > 0 || value > 0 else { return nil }
            return CityRiverAvoidance(site: site, strength: value,
                                      elapsed: to > 0 ? (reduceMotion ? 0 : date.timeIntervalSince(start)) : nil,
                                      monolithFootprints: monolithFootprints)
        }

        private func strength(at date: Date) -> CGFloat {
            let t = CGFloat(min(1, max(0, date.timeIntervalSince(start) / Self.duration)))
            return from + (to - from) * t * t * (3 - 2 * t)
        }
    }
}

/// Only a saucer low enough and actively shining onto the town is noticed.
struct CityUFOGroundNotice: Sendable, Equatable {
    let center: CGPoint
    let radius: CGFloat

    init?(ufo: CityWorldDirector.UFOEvent) {
        guard ufo.altitude <= 18, ufo.beam >= 0.18 else { return nil }
        center = ufo.worldCenter
        radius = 8 + 4 * ufo.beam
    }

    func contains(_ point: CGPoint) -> Bool {
        let dx = point.x - center.x, dy = point.y - center.y
        return dx * dx + dy * dy <= radius * radius
    }
}

/// Workload incidents prompt local inspections; only the site and scheduler
/// govern power. A cancelled job is not evidence of a malfunction.
struct CityBlockPower {
    static let repairDuration: TimeInterval = 120

    static func isIncident(_ state: String) -> Bool {
        switch state.split(whereSeparator: { $0 == "+" || $0.isWhitespace }).first?.uppercased() {
        case "CANCELLED", "CANCELED", "PREEMPTED", "TIMEOUT", nil: false
        default: true
        }
    }

    struct Failure {
        let age: TimeInterval
        let still: Bool
        var arc: Bool { !still && (age < 0.24 || (0.46..<0.65).contains(age)) }
        var strength: Double { min(1, (18 - age) / 6) }
    }

    private(set) var sites: [String: SiteLifecycle] = [:]
    private(set) var repairPlots = Set<String>()

    struct Circuits: Equatable, Sendable {
        var deadBlocks: [CGRect] = []
        var collapsedBlocks: [CGRect] = []

        mutating func add(_ apron: CGRect, tier: RuinTier) {
            deadBlocks.append(apron)
            if tier == .collapsed { collapsedBlocks.append(apron) }
        }
    }

    private var failures: [String: Failure] = [:]
    private var circuits = Circuits()
    private var interference: CityUFOGroundNotice?
    private var tick = 0

    init() {}

    init(plots: [CityPlot], ruinTiers: [String: RuinTier], events: [StampedWorldEvent], date: Date,
         notice: CityUFOGroundNotice?, reduceMotion: Bool, sites: [String: SiteLifecycle] = [:],
         repairPlots: Set<String> = []) {
        var circuits = Circuits()
        for plot in plots where !plot.isCivic {
            if let tier = ruinTiers[plot.id], tier.dark { circuits.add(CityVoxelRuins.apron(of: plot), tier: tier) }
        }
        self.init(circuits: circuits, ruinTiers: ruinTiers, events: events, date: date,
                  notice: notice, reduceMotion: reduceMotion, sites: sites, repairPlots: repairPlots)
    }

    init(circuits: Circuits, ruinTiers: [String: RuinTier], events: [StampedWorldEvent], date: Date,
         notice: CityUFOGroundNotice?, reduceMotion: Bool, sites: [String: SiteLifecycle], repairPlots: Set<String>) {
        self.sites = sites
        self.circuits = circuits
        self.repairPlots = repairPlots.filter { sites[$0]?.abandonment.removesBuildings != true }
        for event in events.reversed() {
            guard case let .jobFailedOrCancelled(_, ids, state) = event.event else { continue }
            let age = date.timeIntervalSince(event.date)
            guard age >= 0, age < 18, Self.isIncident(state) else { continue }
            for id in ids where failures[id] == nil && ruinTiers[id] == nil && !stage(for: id).removesBuildings {
                failures[id] = Failure(age: age, still: reduceMotion)
            }
        }
        interference = notice
        tick = reduceMotion ? 0 : Int(date.timeIntervalSinceReferenceDate * 5)
    }

    func stage(for id: String) -> AbandonmentStage { sites[id]?.abandonment ?? .maintained }
    func brownout(_ id: String) -> Bool { stage(for: id) != .maintained || sites[id]?.health?.dark == true }
    func failure(_ id: String) -> Failure? { failures[id] }

    func lampFallen(_ point: CGPoint) -> Bool {
        circuits.collapsedBlocks.contains { $0.contains(point) }
    }

    func lampOut(_ point: CGPoint) -> Bool {
        if circuits.deadBlocks.contains(where: { $0.contains(point) }) { return true }
        guard interference?.contains(point) == true else { return false }
        let phase = tick &+ Int(point.x * 13 + point.y * 7)
        return (phase & 7) < 3 || (phase & 7) == 5
    }

    static func cooling(temperature: Double?, utilization: Double?) -> Bool {
        (temperature ?? 0) >= ClusterMood.hotTemperatureCelsius || (utilization ?? 0) >= 85
    }
}


/// Static ground the fantasy vignettes own. Resolved once with the rest of
/// placement, registered in `CityOccupancy` as `.activity`, so hills, the
/// nav graph and walkers yield to them, and audited like every prop.
struct CityFantasySites: Sendable, Equatable {
    enum InspectKind: String, Sendable, Equatable {
        case lease, crater, freeGPU, queue
    }

    struct Landing: Sendable, Equatable {
        /// Clear meadow under the hovering saucer.
        let center: CGPoint
        /// What the scouts came to look at.
        let target: CGPoint
        let kind: InspectKind
        /// Where the scouts stand while they scan the target.
        let inspect: CGPoint
    }

    static let fairyHalf: CGFloat = 1.25
    static let craterHalf: CGFloat = 1.7
    static let landingHalf: CGFloat = 1.6
    /// The Yellow King's fallback plaza omen site.
    static let omenHalf: CGFloat = CityFantasyLayout.kingHalf
    /// Every site keeps this much open meadow around its footprint.
    static let siteGap: CGFloat = 0.5

    var fairyRing: CGPoint?
    var crater: CGPoint?
    var landing: Landing?
    var omen: CGPoint?

    var footprints: [(name: String, rect: CGRect)] {
        [("fairy-ring", fairyRing, Self.fairyHalf), ("meteor-crater", crater, Self.craterHalf),
         ("alien-landing", landing?.center, Self.landingHalf), ("yellow-king-omen", omen, Self.omenHalf)]
            .compactMap { name, center, half in center.map { (name, Self.square($0, half)) } }
    }

    static func square(_ center: CGPoint, _ half: CGFloat) -> CGRect {
        CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2)
    }

    /// Picks the three sites on open meadow and registers them. Runs after
    /// every prop and parked car is placed, so nothing earlier moves.
    static func resolve(
        scape: CityScape,
        occupancy: inout CityOccupancy,
        groundBounds: CGRect,
        intactMeadow: (CGRect) -> Bool = { _ in true }
    ) -> CityFantasySites {
        var sites = CityFantasySites()
        let safe = groundBounds.insetBy(dx: 4, dy: 4)
        let plots = scape.plots
        let hub = plots.isEmpty
            ? CGPoint(x: groundBounds.midX, y: groundBounds.midY)
            : CGPoint(x: plots.map { $0.x + $0.w / 2 }.reduce(0, +) / CGFloat(plots.count),
                      y: plots.map { $0.y + $0.d / 2 }.reduce(0, +) / CGFloat(plots.count))
        func clear(_ point: CGPoint, _ half: CGFloat) -> Bool {
            let rect = square(point, half)
            guard safe.contains(rect), intactMeadow(rect) else { return false }
            return occupancy.isClear(rect: rect.insetBy(dx: -siteGap, dy: -siteGap),
                                     blockedBy: CityWorldDirector.meadowActivityBlockers)
        }
        func reserve(around center: CGPoint, radii: some Sequence<CGFloat>, steps: Int,
                     half: CGFloat, padding: CGFloat = 0, cameraFirst: Bool = false) -> CGPoint? {
            for radius in radii {
                let ring = Self.ring(around: center, radius: radius, steps: steps, cameraFirst: cameraFirst)
                if let point = ring.first(where: { clear($0, half + padding) }) {
                    occupancy.register(rect: square(point, half), tag: .activity)
                    return point
                }
            }
            return nil
        }

        // Fairy ring: a clearing just outside a woodland canopy, nearest
        // the town so it reads in the city frame.
        let woods = occupancy.footprints.filter { $0.tag == .woodland }
            .sorted { lhs, rhs in
                let l = hypot(lhs.rect.midX - hub.x, lhs.rect.midY - hub.y)
                let r = hypot(rhs.rect.midX - hub.x, rhs.rect.midY - hub.y)
                return l != r ? l < r : (lhs.rect.minX, lhs.rect.minY) < (rhs.rect.minX, rhs.rect.minY)
            }
        for wood in woods.prefix(400) {
            let reach = max(wood.rect.width, wood.rect.height) / 2 + fairyHalf + siteGap + 0.4
            let center = CGPoint(x: wood.rect.midX, y: wood.rect.midY)
            if let point = reserve(around: center, radii: [reach, reach + 1.2], steps: 8, half: fairyHalf) {
                sites.fairyRing = point
                break
            }
        }
        sites.landing = reserve(around: hub, radii: stride(from: CGFloat(12), through: 90, by: 3), steps: 16, half: landingHalf)
            .map { Landing(center: $0, target: CityVehicleSystem.queueHead, kind: .queue, inspect: $0) }
        sites.crater = reserve(around: hub, radii: stride(from: CGFloat(10), through: 110, by: 2.5),
                               steps: 20, half: craterHalf, padding: 0.6)
        sites.omen = reserve(around: hub, radii: stride(from: CGFloat(6), through: 90, by: 1.5),
                             steps: 24, half: omenHalf, padding: 0.4, cameraFirst: true)
        return sites
    }

    fileprivate static func ring(around center: CGPoint, radius: CGFloat, steps: Int, cameraFirst: Bool) -> [CGPoint] {
        let points = (0..<steps).map { i in
            let angle = CGFloat(i) / CGFloat(steps) * 2 * .pi
            return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
        return cameraFirst ? points.sorted { ($0.x + $0.y, $0.x) > ($1.x + $1.y, $1.x) } : points
    }
}

/// Per-layout precomputation for study spots, sanctuaries and legends.
struct CityFantasyLayout: Sendable {
    struct StudySpot: Sendable, Equatable {
        let node: Int
        let spot: CGPoint
    }

    let sites: CityFantasySites
    let studySpots: [StudySpot]
    var fairyStudySpots: [StudySpot] = []
    var cropStudySpots: [StudySpot] = []
    let dragonPath: CityWorldDirector.RouteMetrics
    let wardCenter: CGPoint
    /// Radius of the protected terrace, in world units.
    let wardRadius: CGFloat
    /// Drained, down or recently failed plots, in fault order.
    let hauntedPlotIDs: [String]
    /// Deep lagoon water where Cthulhu rises; nil if no clear water exists.
    let abyss: CGPoint?
    var abyssMonoliths: [CityAbyssMonolith] = []
    /// Where the Yellow King hovers beside each haunted plot.
    let kingSites: [String: CGPoint]
    /// The raised civic (CPU) district: its decks would hide a King on the
    /// ground between them, so he hovers outside it.
    let civicKeepOut: CGRect?

    static let lampKeepAway: CGFloat = 1.7
    static let shambleSpeed: CGFloat = 0.42
    /// Cthulhu's reach on the water (tentacle ring plus a tentacle) and the
    /// open water it keeps beyond it.
    static let abyssRadius: CGFloat = CityVoxelEldritch.tentacleRing + 0.45
    static let abyssGap: CGFloat = 0.6
    /// Half-width of the Yellow King's hovering footprint.
    static let kingHalf: CGFloat = 1.4

    @MainActor static func make(scape: CityScape, staticPaths: CitySceneStaticPaths, graph: CityNavGraph,
                                hauntedPlotIDs: [String], occupancy: CityOccupancy, roadCondition: CityRoadCondition?) -> CityFantasyLayout {
        let world = staticPaths.worldLayout
        func intact(_ rect: CGRect) -> Bool { world.surface(for: rect, condition: roadCondition) != nil }
        func meadow(_ point: CGPoint, half: CGFloat) -> Bool {
            world.surface(for: CityFantasySites.square(point, half), condition: roadCondition) == .dryMeadowAboveValley
        }
        var sites = staticPaths.placement.fantasy
        if let point = sites.fairyRing, !meadow(point, half: CityFantasySites.fairyHalf) { sites.fairyRing = nil }
        if let point = sites.crater, !meadow(point, half: CityFantasySites.craterHalf) { sites.crater = nil }
        if let landing = sites.landing, !meadow(landing.center, half: CityFantasySites.landingHalf) { sites.landing = nil }
        if let point = sites.omen, !meadow(point, half: CityFantasySites.omenHalf) { sites.omen = nil }
        let bounds = staticPaths.groundWorldBounds
        let civicPlots = scape.plots.filter(\.isCivic)
        let pivot = CityVoxelTitan.center(in: bounds, civicPlots: civicPlots)
        let titan = CityVoxelTitan.resting.worldBox(at: pivot).footprint
        let ward = CGPoint(x: titan.midX, y: titan.midY)
        let wardRadius = hypot(titan.width, titan.height) * 0.31 + 1.5

        func studySpots(around center: CGPoint?) -> [StudySpot] {
            guard let center else { return [] }
            var spots: [StudySpot] = []
            var used = Set<Int>()
            let clearances = CityNavGraph.blockers
            for i in 0..<16 {
                let a = CGFloat(i % 8) / 8 * 2 * .pi + 0.3
                let radius: CGFloat = i < 8 ? 2.35 : 3.3
                let spot = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
                guard meadow(spot, half: 0.3),
                      occupancy.isClear(point: (spot.x, spot.y), clearances: clearances),
                      let node = graph.nearestNode(to: spot, kinds: [.park, .sidewalk, .apron]),
                      !used.contains(node) else { continue }
                let n = graph.nodes[node]
                let start = CGPoint(x: n.x, y: n.y)
                guard hypot(n.x - spot.x, n.y - spot.y) < 14,
                      occupancy.isClear(segmentFrom: start, to: spot, clearances: clearances),
                      roadCondition?.closures.blocks(start, spot) != true else { continue }
                used.insert(node)
                spots.append(StudySpot(node: node, spot: spot))
                if spots.count == 3 { break }
            }
            return spots
        }

        // Sweep from the GPU district across the river to the open meadow.
        // Two northern peaks can belong to the same ridge, leaving the
        // entire shadow over unoccupied scenery.
        var district = CGRect.null
        for plot in scape.plots where !plot.isCivic {
            district = district.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let town = district.isNull ? CGPoint(x: bounds.midX, y: bounds.midY)
            : CGPoint(x: district.midX, y: district.midY)
        let meadow = sites.crater ?? CGPoint(x: bounds.maxX - 32, y: bounds.maxY - 35)
        let dragon = CityWorldDirector.RouteMetrics([
            (town.x - 46, town.y + 26), (town.x, town.y),
            (town.x + (meadow.x - town.x) * 0.52 + 10, town.y + (meadow.y - town.y) * 0.52 - 10),
            (meadow.x, meadow.y), (meadow.x + 38, meadow.y - 12),
        ])
        let abyss = abyssSite(occupancy: occupancy, ward: ward, wardRadius: wardRadius)
        let monoliths = abyss.map {
            monolithSites(around: $0, occupancy: occupancy, bounds: bounds, ward: ward, wardRadius: wardRadius)
        } ?? []
        let civic = civicPlots.reduce(CGRect.null) {
            $0.union(CGRect(x: $1.x, y: $1.y, width: $1.w, height: $1.d))
        }
        let keepOut = civic.isNull ? nil : civic.insetBy(dx: -2, dy: -2)
        var kings: [String: CGPoint] = [:]
        for id in hauntedPlotIDs where kings[id] == nil {
            guard let plot = scape.plots.first(where: { $0.id == id }) else { continue }
            if let site = kingSite(near: CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2),
                                   occupancy: occupancy, bounds: bounds, keepOut: keepOut, intact: intact) {
                kings[id] = site
            }
        }
        return CityFantasyLayout(sites: sites, studySpots: studySpots(around: sites.crater),
                                 fairyStudySpots: studySpots(around: sites.fairyRing),
                                 cropStudySpots: studySpots(around: sites.landing?.center),
                                 dragonPath: dragon, wardCenter: ward, wardRadius: wardRadius,
                                 hauntedPlotIDs: hauntedPlotIDs, abyss: abyss, abyssMonoliths: monoliths, kingSites: kings,
                                 civicKeepOut: keepOut)
    }

    // MARK: Eldritch sites (Wave 11)

    /// Every Cthulhu and Yellow King site problem, for the placement audit.
    @MainActor func eldritchViolations(occupancy: CityOccupancy, bounds: CGRect) -> [String] {
        var out: [String] = []
        if let abyss {
            out += Self.abyssViolations(abyss, occupancy: occupancy, ward: wardCenter, wardRadius: wardRadius)
            out += Self.monolithAudit(abyssMonoliths, abyss: abyss, occupancy: occupancy, bounds: bounds,
                                      ward: wardCenter, wardRadius: wardRadius)
        } else {
            out.append("cthulhu: no clear abyss site")
        }
        let safe = bounds.insetBy(dx: 3, dy: 3)
        for (id, site) in kingSites.sorted(by: { $0.key < $1.key }) {
            out += Self.kingViolations(site, occupancy: occupancy, bounds: safe, keepOut: civicKeepOut)
                .map { "\(id): \($0)" }
        }
        return out
    }

    /// Open meadow or plaza beside a faulted plot, nearest first and
    /// camera-side first, clear of every King blocker (other vignettes
    /// included). Plots deep in the civic district search farther out.
    static func kingSite(near center: CGPoint, occupancy: CityOccupancy, bounds: CGRect,
                         keepOut: CGRect?, intact: (CGRect) -> Bool = { _ in true }) -> CGPoint? {
        let safe = bounds.insetBy(dx: 3, dy: 3)
        for radius in stride(from: CGFloat(2.5), through: 40, by: 0.75) {
            for point in CityFantasySites.ring(around: center, radius: radius, steps: 24, cameraFirst: true) {
                let rect = CityFantasySites.square(point, kingHalf + CityFantasySites.siteGap)
                if intact(rect), kingViolations(point, occupancy: occupancy, bounds: safe, keepOut: keepOut).isEmpty {
                    return point
                }
            }
        }
        return nil
    }

    /// The King hovers over open meadow or a paved plaza: anything a plaza
    /// activity must clear, plus water, the bridge, woods, hills and camp.
    static let kingBlockers = CityWorldDirector.plazaActivityBlockers.union([
        .river, .bridge, .woodland, .terrain, .intersection, .campground, .campClearing,
    ])

    static func kingViolations(_ point: CGPoint, occupancy: CityOccupancy, bounds: CGRect,
                               keepOut: CGRect?) -> [String] {
        let rect = CityFantasySites.square(point, kingHalf + CityFantasySites.siteGap)
        var out: [String] = []
        if !bounds.contains(rect) { out.append("yellow-king leaves the ground plate") }
        if let keepOut, keepOut.intersects(rect) { out.append("yellow-king x civic district") }
        for footprint in occupancy.footprints
        where kingBlockers.contains(footprint.tag) && footprint.rect.intersects(rect) {
            out.append("yellow-king x \(footprint.tag)")
        }
        if occupancy.touchesWater(rect, margin: 0) { out.append("yellow-king x water") }
        return out
    }

    private static let riverWater = CityOccupancy.Polygon(
        points: CityScape.riverPolygon().map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)
    private static let riverIsland = CityOccupancy.Polygon(
        points: CityScape.riverIslandPolygon().map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)

    /// The actual rock can lean over its base. Reserve the full stack
    /// envelope, not just its stem, against the bevel, island and traffic.
    private static let monolithGap: CGFloat = 0.35
    private static let monolithBlockers = Set(CityOccupancy.Tag.allCases).subtracting([.river])
    private static let monolithOpenWater: CityOccupancy.Polygon = {
        let stations = CityScape.riverStations
        let west = stations.map { CGPoint(x: $0.x + $0.west, y: $0.y) }
        let east = stations.reversed().map { CGPoint(x: $0.x + $0.east - CityShoreline.bevelRun, y: $0.y) }
        return .init(points: west + east, tag: .river)
    }()

    private static let monolithSearchOffsets: [(station: CGFloat, lateral: CGFloat)] = {
        var offsets: [(station: CGFloat, lateral: CGFloat, score: Int)] = []
        for along in -9...9 {
            for across in -5...2 {
                offsets.append((CGFloat(along) * 0.004, CGFloat(across) * 0.7, along * along + across * across * 3))
            }
        }
        offsets.sort { ($0.score, $0.station, $0.lateral) < ($1.score, $1.station, $1.lateral) }
        return offsets.map { ($0.station, $0.lateral) }
    }()

    /// Stagger the silhouettes along the lagoon, off the face and arms.
    /// These are event-only occupants: use the same scene registry and keep
    /// their mutual reservations out of the calm city's terrain/nav graph.
    @MainActor static func monolithSites(around abyss: CGPoint, occupancy: CityOccupancy, bounds: CGRect,
                                        ward: CGPoint, wardRadius: CGFloat) -> [CityAbyssMonolith] {
        let origin = riverCoordinates(abyss)
        let motifs: [(station: CGFloat, inset: CGFloat, bank: CGFloat)] = [
            (-0.055, 4.1, 1), (0.055, 4.8, 1), (-0.105, 3.7, -1), (0.105, 4.3, 1),
        ]
        var result: [CityAbyssMonolith] = []
        result.reserveCapacity(motifs.count)
        for (variant, motif) in motifs.enumerated() {
            search: for side in [motif.bank, -motif.bank] {
                for offset in monolithSearchOffsets {
                    let s = origin.s + motif.station + offset.station
                    guard (0.60...0.98).contains(s) else { continue }
                    let bulge = side > 0 ? CityScape.riverLagoonBulge(s) : 0
                    let lateral = side * (CityScape.riverHalfWidth(s) + bulge - motif.inset + offset.lateral)
                    let p = CityScape.riverPoint(s, lateral: lateral)
                    let rock = CityAbyssMonolith(variant: variant, center: CGPoint(x: p.x, y: p.y))
                    let pad = rock.footprint.insetBy(dx: -monolithGap, dy: -monolithGap)
                    guard !result.contains(where: { $0.footprint.intersects(pad) }),
                          monolithViolations(rock, abyss: abyss, occupancy: occupancy, bounds: bounds,
                                             ward: ward, wardRadius: wardRadius, forPlacement: true).isEmpty else { continue }
                    result.append(rock)
                    break search
                }
            }
        }
        return result
    }

    @MainActor static func monolithAudit(_ rocks: [CityAbyssMonolith], abyss: CGPoint, occupancy: CityOccupancy,
                                        bounds: CGRect, ward: CGPoint, wardRadius: CGFloat) -> [String] {
        var out: [String] = []
        if !(3...5).contains(rocks.count) { out.append("rlyeh: expected 3–5 clear monoliths, found \(rocks.count)") }
        for (i, rock) in rocks.enumerated() {
            let pad = rock.footprint.insetBy(dx: -monolithGap, dy: -monolithGap)
            if rocks[..<i].contains(where: { $0.footprint.intersects(pad) }) {
                out.append("rlyeh[\(i)] x monolith")
            }
            out += monolithViolations(rock, abyss: abyss, occupancy: occupancy, bounds: bounds,
                                      ward: ward, wardRadius: wardRadius).map { "rlyeh[\(i)] \($0)" }
        }
        return out
    }

    /// Tests the entire envelope, including the tilted top. All four corners
    /// must be in the channel and no concave bank edge may cut the rect.
    private static func monolithIsInWater(_ rect: CGRect) -> Bool {
        let polygon = monolithOpenWater
        guard polygon.contains(CGPoint(x: rect.minX, y: rect.minY)),
              polygon.contains(CGPoint(x: rect.minX, y: rect.maxY)),
              polygon.contains(CGPoint(x: rect.maxX, y: rect.minY)),
              polygon.contains(CGPoint(x: rect.maxX, y: rect.maxY)) else { return false }
        for i in polygon.points.indices {
            let a = polygon.points[i], b = polygon.points[(i + 1) % polygon.points.count]
            if citySegmentIntersects(a, b, rect) { return false }
        }
        return true
    }

    @MainActor static func monolithViolations(_ rock: CityAbyssMonolith, abyss: CGPoint, occupancy: CityOccupancy,
                                             bounds: CGRect, ward: CGPoint, wardRadius: CGFloat,
                                             forPlacement: Bool = false) -> [String] {
        var out: [String] = []
        let rect = rock.footprint.insetBy(dx: -monolithGap, dy: -monolithGap)
        func distance(_ p: CGPoint) -> CGFloat {
            hypot(max(rect.minX - p.x, 0, p.x - rect.maxX), max(rect.minY - p.y, 0, p.y - rect.maxY))
        }
        if !bounds.contains(rect) { out.append("leaves the ground plate") }
        if !monolithIsInWater(rect) { out.append("x shore") }
        let sand = CityShoreline.islandSandStep
        if riverIsland.intersects(rect: rect.insetBy(dx: -sand, dy: -sand)) { out.append("x island") }
        if CityBridge.natureClearance.intersects(rect) { out.append("x bridge") }
        if distance(abyss) < abyssRadius + abyssGap { out.append("x cthulhu") }
        if distance(ward) < wardRadius + 2 { out.append("x golem") }
        if distance(CityVoxelWaterfront.pivot) < CityShoreline.ferryDockClearance { out.append("x port") }
        let rowboat = CityScale.Watercraft.rowboat
        if distance(CityRenderer.rowboatWorldAnchor) < CityRenderer.rowboatLoopRadius + hypot(rowboat.length, rowboat.width) / 2 {
            out.append("x rowboat")
        }
        if forPlacement, !out.isEmpty { return out }
        let ferry = CityScale.Watercraft.ferry
        if monolithCrossesLane(rect, clearance: hypot(ferry.length, ferry.width) / 2, route: CityVehicleSystem.ferryPath) {
            out.append("x ferry")
        }
        for duck in 0..<CityRenderer.riverDuckCount {
            if monolithCrossesLane(rect, clearance: 0.45, route: { s in
                let point = CityScape.riverPoint(s, lateral: CityRenderer.riverDuckLateral(duck, s: s))
                return CGPoint(x: point.x, y: point.y)
            }) {
                out.append("x duck lane")
                break
            }
        }
        if CityShoreline.features.contains(where: {
            distance(CGPoint(x: $0.x, y: $0.y)) < $0.radius
        }) { out.append("x shoreline prop") }
        if forPlacement, !out.isEmpty { return out }
        if !occupancy.isClear(rect: rect, blockedBy: monolithBlockers) { out.append("x occupancy") }
        return out
    }

    private static func monolithCrossesLane(_ rect: CGRect, clearance: CGFloat,
                                           route: (CGFloat) -> CGPoint) -> Bool {
        let pad = rect.insetBy(dx: -clearance, dy: -clearance)
        // Routes follow river y; inspect only the stretch alongside the rock.
        let first = max(0, (pad.minY - 29) / 112), last = min(1, (pad.maxY - 27) / 112)
        guard last >= first else { return false }
        let steps = max(1, Int(ceil((last - first) / 0.003)))
        var a = route(first)
        for i in 1...steps {
            let b = route(first + (last - first) * CGFloat(i) / CGFloat(steps))
            if citySegmentIntersects(a, b, pad) { return true }
            a = b
        }
        return false
    }
    /// True when no river duck's lane comes within Cthulhu's reach of
    /// `point` anywhere along the stretch of river it spans.
    @MainActor private static func clearOfDucks(_ point: CGPoint) -> Bool {
        let s = riverCoordinates(point).s
        let reach = abyssRadius + 0.3
        for station in stride(from: s - 0.06, through: s + 0.06, by: 0.004) where (0...1).contains(station) {
            for duck in 0..<CityRenderer.riverDuckCount {
                let p = CityScape.riverPoint(station, lateral: CityRenderer.riverDuckLateral(duck, s: station))
                if hypot(p.x - point.x, p.y - point.y) < reach { return false }
            }
        }
        return true
    }

    /// River flow parameter and pure-x lateral offset of a world point.
    static func riverCoordinates(_ p: CGPoint) -> (s: CGFloat, lateral: CGFloat) {
        let s = (p.y - 28) / 112
        return (s, p.x - CityScape.riverCenter(s).x)
    }

    /// Lagoon water clear of banks, the island, the bridge, the ferry run,
    /// duck lanes, the rowboat's loop, the port and the golem's ward. Picks
    /// the candidate with the widest open water around it.
    @MainActor static func abyssSite(occupancy: CityOccupancy, ward: CGPoint, wardRadius: CGFloat) -> CGPoint? {
        let r = abyssRadius + abyssGap
        var candidates: [(point: CGPoint, margin: CGFloat)] = []
        for step in 0...120 {
            let s = 0.35 + CGFloat(step) * 0.005
            let half = CityScape.riverHalfWidth(s)
            let east = half + CityScape.riverLagoonBulge(s)
            // The channel runs diagonally: perpendicular widths are lateral / sqrt 2.
            for lateral in stride(from: CGFloat(4), through: east, by: 0.25) {
                let margin = min((east - lateral) / 2.squareRoot(), (half + lateral) / 2.squareRoot()) - r
                guard margin >= 0 else { continue }
                let p = CityScape.riverPoint(s, lateral: lateral)
                let point = CGPoint(x: p.x, y: p.y)
                let boat = CityRenderer.rowboatWorldAnchor, port = CityVoxelWaterfront.pivot
                guard hypot(boat.x - p.x, boat.y - p.y) >= abyssRadius + CityRenderer.rowboatLoopRadius + 1.4,
                      hypot(port.x - p.x, port.y - p.y) >= abyssRadius + 6,
                      hypot(ward.x - p.x, ward.y - p.y) >= wardRadius + abyssRadius + 2,
                      clearOfDucks(point) else { continue }
                candidates.append((point, margin))
            }
        }
        candidates.sort { $0.margin != $1.margin ? $0.margin > $1.margin : ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x) }
        return candidates.first {
            abyssViolations($0.point, occupancy: occupancy, ward: ward, wardRadius: wardRadius).isEmpty
        }?.point
    }

    /// Every reason `point` cannot host Cthulhu; empty when clear. Shared by
    /// site selection, the placement audit and tests.
    @MainActor static func abyssViolations(_ point: CGPoint, occupancy: CityOccupancy, ward: CGPoint,
                                           wardRadius: CGFloat) -> [String] {
        var out: [String] = []
        let r = abyssRadius + abyssGap
        let ring = (0..<24).map { i -> CGPoint in
            let a = CGFloat(i) / 24 * 2 * .pi
            return CGPoint(x: point.x + cos(a) * r, y: point.y + sin(a) * r)
        } + [point]
        if !ring.allSatisfy(riverWater.contains) { out.append("cthulhu x shore") }
        if ring.contains(where: riverIsland.contains) { out.append("cthulhu x island") }
        if ring.contains(where: { CityRiverLife.isNearBridge(x: $0.x, y: $0.y) }) { out.append("cthulhu x bridge") }
        var blockers = CityWorldDirector.meadowActivityBlockers
        blockers.remove(.river)
        if !occupancy.isClear(rect: CityFantasySites.square(point, r), blockedBy: blockers) {
            out.append("cthulhu x occupancy")
        }
        let ferryClear = abyssRadius + 1.5
        if stride(from: CGFloat(0.06), through: 0.94, by: 0.004).contains(where: { station in
            let f = CityVehicleSystem.ferryPath(station)
            return hypot(f.x - point.x, f.y - point.y) < ferryClear
        }) {
            out.append("cthulhu x ferry")
        }
        if !clearOfDucks(point) { out.append("cthulhu x duck lane") }
        let boat = CityRenderer.rowboatWorldAnchor
        if hypot(boat.x - point.x, boat.y - point.y) < abyssRadius + CityRenderer.rowboatLoopRadius + 1.4 {
            out.append("cthulhu x rowboat")
        }
        let port = CityVoxelWaterfront.pivot
        if hypot(port.x - point.x, port.y - point.y) < abyssRadius + 6 { out.append("cthulhu x port") }
        if hypot(ward.x - point.x, ward.y - point.y) < wardRadius + abyssRadius + 2 { out.append("cthulhu x golem") }
        return out
    }

}


/// Deterministic, world-space city life models. Every animated result is derived from its
/// input date and stable byte-hash seed; renderers project these coordinates with IsoProjection.
extension CityWorldDirector {
    struct Tint: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
        let opacity: Double

        var color: Color { Color(red: red, green: green, blue: blue).opacity(opacity) }
    }

    struct Puff: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let radius: CGFloat
        let opacity: Double
    }

    /// Immutable polyline data prepared once and sampled repeatedly by animation frames.
    struct RouteMetrics: Equatable, Sendable {
        struct Segment: Equatable, Sendable {
            let startX: CGFloat
            let startY: CGFloat
            let endX: CGFloat
            let endY: CGFloat
            let length: CGFloat
            /// Distance from the route origin to this segment's start.
            let prefixLength: CGFloat

            var tangent: CGVector { CGVector(dx: endX - startX, dy: endY - startY) }
        }

        let segments: [Segment]
        let length: CGFloat
        private let fallback: CGPoint

        init(_ points: [(CGFloat, CGFloat)]) {
            fallback = points.first.map { CGPoint(x: $0.0, y: $0.1) } ?? .zero
            var builtSegments: [Segment] = []
            builtSegments.reserveCapacity(max(0, points.count - 1))
            var accumulatedLength: CGFloat = 0

            for index in points.indices.dropLast() {
                let start = points[index]
                let end = points[points.index(after: index)]
                let segmentLength = hypot(end.0 - start.0, end.1 - start.1)
                guard segmentLength > 0 else { continue }
                builtSegments.append(.init(startX: start.0, startY: start.1, endX: end.0, endY: end.1,
                                           length: segmentLength, prefixLength: accumulatedLength))
                accumulatedLength += segmentLength
            }

            segments = builtSegments
            length = accumulatedLength
        }

        func sample(distance: CGFloat) -> (x: CGFloat, y: CGFloat) {
            let (point, _) = sampleTangent(distance: distance)
            return (point.x, point.y)
        }

        func sample(progress: CGFloat) -> (x: CGFloat, y: CGFloat, alongX: Bool) {
            let (point, tangent) = sampleTangent(distance: length * progress)
            return (point.x, point.y, abs(tangent.dx) >= abs(tangent.dy))
        }

        func sampleTangent(distance: CGFloat) -> (CGPoint, CGVector) {
            let clamped = min(max(0, distance), length)
            guard let segment = segment(containing: clamped) else { return (fallback, CGVector(dx: 1, dy: 0)) }
            let t = (clamped - segment.prefixLength) / segment.length
            let direction = segment.tangent
            return (CGPoint(x: segment.startX + direction.dx * t, y: segment.startY + direction.dy * t), direction)
        }

        func segmentEndpoints(progress: CGFloat) -> (start: (x: CGFloat, y: CGFloat), end: (x: CGFloat, y: CGFloat))? {
            segment(containing: length * min(max(0, progress), 1)).map { (($0.startX, $0.startY), ($0.endX, $0.endY)) }
        }

        private func segment(containing distance: CGFloat) -> Segment? {
            var lower = 0
            var upper = segments.count
            while lower < upper {
                let midpoint = lower + (upper - lower) / 2
                if segments[midpoint].prefixLength + segments[midpoint].length < distance {
                    lower = midpoint + 1
                } else {
                    upper = midpoint
                }
            }
            return lower < segments.count ? segments[lower] : segments.last
        }
    }

    struct Bird: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let flapPhase: Double

        func origin(in bounds: CGRect) -> CGPoint {
            CGPoint(x: bounds.minX + (x + 20) / 200 * bounds.width,
                    y: bounds.minY + (y - 6) / 48 * bounds.height)
        }
    }

    struct Balloon: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let bob: CGFloat
        let tint: Tint
        /// 0..1 festival state: at 1 the balloon tows a pennant string.
        let celebration: Double
        var wind: Double = 0
        var sway: CGFloat = 0
        var burner: Double = 0
        var burnerProgress: Double?
    }

    struct Spark: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let radius: CGFloat
        let opacity: Double
        let tint: Tint
    }

    /// City band and closer: returns 2–4 rising puffs from a lit plot's tallest roof.
    /// `plotOrigin` is the plot's world x/y, so every returned coordinate is world-space.
    /// Province omits smoke; city renders it; street inherits the city layer.
    static func smokePuffs(plotID: String, plotOrigin: CGPoint, building: BuildingSpec, load: Double, date: Date, reduceMotion: Bool) -> [Puff] {
        let fill = min(1, max(0, load))
        let count = 2 + Int((fill * 2.999).rounded(.down))
        let baseX = plotOrigin.x + building.ox + building.bw / 2
        let baseY = plotOrigin.y + building.oy + building.bd / 2
        let seconds = date.timeIntervalSinceReferenceDate
        return (0..<count).map { index in
            let seed = unitSeed("\(plotID):smoke:\(index)")
            let cycle = reduceMotion ? positiveRemainder(seed + 0.31, 1) : positiveRemainder(seconds * (0.18 + fill * 0.24) + seed, 1)
            let rise = CGFloat(cycle * (2.1 + fill * 2.4))
            return Puff(x: baseX + CGFloat(seed - 0.5) * 0.7, y: baseY + CGFloat(seed * 0.7 - 0.35), z: building.h + rise, radius: 0.35 + CGFloat(cycle) * 0.85, opacity: max(0, (1 - cycle) * (0.34 + fill * 0.46)))
        }
    }

    /// City and street: red aviation-light opacity for towers at least 8 world units high.
    static func antennaBlink(plotID: String, date: Date) -> Double {
        let phase = positiveRemainder(date.timeIntervalSinceReferenceDate / 2.4 + unitSeed("\(plotID):blink"), 1)
        return 0.15 + 0.85 * pow(max(0, sin(phase * .pi * 2)), 3)
    }

    /// All bands: returns a five-bird flock crossing the world sky diagonally. Renderers draw
    /// sky life in their dynamic layer, so province, city, and street all retain the flock.
    static func birds(date: Date, reduceMotion: Bool, active: Bool = true) -> [Bird] {
        guard active else { return [] }
        let seconds = date.timeIntervalSinceReferenceDate
        let progress = reduceMotion ? 0.35 : positiveRemainder(seconds / 45, 1)
        let leaderX = CGFloat(-20 + 200 * progress)
        let leaderY = CGFloat(30 + 24 * sin(progress * .pi * 2 * 0.5))
        let flapBase = reduceMotion ? 0 : seconds * 6
        var flock = [Bird(x: leaderX, y: leaderY, z: 15, flapPhase: flapBase)]

        for index in 1...2 {
            let distance = CGFloat(index)
            let flapPhase = reduceMotion ? 0 : flapBase + Double(index)
            flock.append(Bird(x: leaderX - 2.2 * distance, y: leaderY + 1.6 * distance, z: 15 - 0.3 * distance, flapPhase: flapPhase))
            flock.append(Bird(x: leaderX - 2.2 * distance, y: leaderY - 1.6 * distance, z: 15 - 0.3 * distance, flapPhase: flapPhase))
        }
        return flock
    }

    /// All bands: returns a warm hot-air balloon crossing the world sky. Renderers draw it in
    /// their dynamic layer, applying `bob` to `z`, so province, city, and street all retain it.
    /// Wind and burner affect motion, never the festival pennants.
    static func balloon(date: Date, reduceMotion: Bool, celebration: Double = 0,
                        wind: Double = 0, burnerSince: Date? = nil) -> Balloon {
        let seconds = date.timeIntervalSinceReferenceDate
        let gust = min(1, max(0, wind))
        // Wind changes the instantaneous drift without multiplying a weather
        // change by the epoch clock and teleporting the balloon on ingress.
        let clock = seconds / 70
        let base = positiveRemainder(clock, 1)
        let drift = base + 0.5 * gust * sin(base * 2 * .pi) / (2 * .pi)
        let progress = reduceMotion ? 0.4 : drift
        let loop = reduceMotion ? 0 : Int(floor(clock))
        let elapsed = burnerSince.map { date.timeIntervalSince($0) }
        let burst = elapsed.flatMap { (0..<3.2).contains($0) ? $0 / 3.2 : nil }
        let climb = burst.map { pow(sin($0 * .pi), 0.75) } ?? 0
        let burner = burst.map { min(1, (1 - $0) * 2.4) } ?? 0
        let sway = reduceMotion ? 0 : CGFloat(sin(seconds * (0.63 + gust * 0.4)) * gust)
        let tint = loop.isMultiple(of: 2)
            ? Tint(red: 1, green: 0.58, blue: 0.24, opacity: 0.92)
            : Tint(red: 0.96, green: 0.34, blue: 0.28, opacity: 0.92)
        return Balloon(
            x: CGFloat(-10 + 180 * progress),
            y: CGFloat(110 - 60 * progress),
            z: 20 + (reduceMotion ? 0 : 5.5 * climb),
            bob: reduceMotion ? 0 : CGFloat(2 * sin(progress * .pi * 6)) + sway * 0.8,
            tint: tint,
            celebration: min(1, max(0, celebration)),
            wind: gust, sway: sway, burner: burner, burnerProgress: burst
        )
    }

    /// City band and closer: warm sparks drifting over a fully idle plot at
    /// night - unused capacity twinkles instead of lighting windows. Each
    /// firefly rides a slow Lissajous around the anchor and pulses on its
    /// own deterministic clock.
    static func fireflies(
        plotID: String,
        anchor: (x: CGFloat, y: CGFloat),
        count: Int,
        date: Date,
        reduceMotion: Bool
    ) -> [Spark] {
        let seconds = date.timeIntervalSinceReferenceDate
        return (0..<max(0, count)).map { index in
            let seed = unitSeed("\(plotID):firefly:\(index)")
            let orbitX = 1.2 + unitSeed("\(plotID):firefly-orbit-x:\(index)") * 1.6
            let orbitY = 0.9 + unitSeed("\(plotID):firefly-orbit-y:\(index)") * 1.2
            let speed = 0.35 + seed * 0.4
            let phase = reduceMotion ? seed : positiveRemainder(seconds * speed + seed * 7, 1)
            let angle = phase * .pi * 2
            let blink = reduceMotion
                ? 0.7
                : 0.35 + 0.65 * pow(0.5 + 0.5 * sin(seconds * (2.2 + seed * 2) + seed * 20), 2)
            return Spark(
                x: anchor.x + CGFloat(cos(angle) * orbitX),
                y: anchor.y + CGFloat(sin(angle * 1.3) * orbitY),
                z: 0.9 + CGFloat(0.5 + 0.5 * sin(angle * 2 + seed * 9)),
                radius: 0.14,
                opacity: blink,
                tint: Tint(red: 0.78, green: 0.98, blue: 0.52, opacity: blink)
            )
        }
    }

    /// City band and closer: produces a rocket then a 12–16-spark burst after a plot is freed.
    /// `plotOrigin` is the world x/y launch site beneath the burst. Province omits fireworks; street inherits them. Reduced motion returns one static peak burst.
    static func fireworkParticles(plotID: String, plotOrigin: CGPoint, sinceLaunch: TimeInterval, reduceMotion: Bool) -> [Spark] {
        let launchSite = (x: plotOrigin.x, y: plotOrigin.y)
        if reduceMotion { return sparks(plotID: plotID, origin: launchSite, elapsed: 1.2, opacity: 0.78) }
        guard sinceLaunch >= 0 else { return [] }
        if sinceLaunch < 0.7 {
            let progress = CGFloat(sinceLaunch / 0.7)
            return [Spark(x: launchSite.x, y: launchSite.y, z: 0.3 + progress * 8, radius: 0.22, opacity: max(0, 1 - Double(progress) * 0.25), tint: Tint(red: 1, green: 0.78, blue: 0.33, opacity: 1))]
        }
        return sparks(plotID: plotID, origin: launchSite, elapsed: sinceLaunch - 0.7, opacity: max(0, 1 - (sinceLaunch - 0.7) / 2.5))
    }

    /// City band and closer: returns a slow sweep angle for an h200 plot's searchlight. Province omits it; street inherits it. The caller gates this to h200.
    static func searchlightAngle(plotID: String, date: Date) -> Angle {
        let phase = positiveRemainder(date.timeIntervalSinceReferenceDate / 14 + unitSeed("\(plotID):searchlight"), 1)
        return .radians(-0.85 + sin(phase * .pi * 2) * 0.7)
    }

    private static func sparks(plotID: String, origin: (x: CGFloat, y: CGFloat), elapsed: TimeInterval, opacity: Double) -> [Spark] {
        let count = 12 + Int(unitSeed("\(plotID):firework-count") * 4.999)
        return (0..<count).map { index in
            let angle = (Double(index) / Double(count)) * .pi * 2 + unitSeed("\(plotID):spark-angle:\(index)") * 0.35
            let time = CGFloat(elapsed)
            let distance = CGFloat(2.2 + unitSeed("\(plotID):spark-speed:\(index)") * 1.8) * time
            return Spark(x: origin.x + cos(angle) * distance, y: origin.y + sin(angle) * distance, z: 8.3 + sin(angle) * distance - 0.85 * time * time, radius: 0.16, opacity: opacity, tint: Tint(red: 1, green: 0.46 + unitSeed("\(plotID):spark-tint:\(index)") * 0.4, blue: 0.20, opacity: opacity))
        }
    }

    enum ActivityKind: CaseIterable, Equatable, Sendable {
        case picnic, kite, dogWalk, ballGame, gardening

        /// Ground extent the scene covers, relative to its anchor, in world
        /// units: every seated/standing actor's half-width, the blanket, the
        /// corgi, the dog-walk orbit, the ball players and the garden bed.
        /// Airborne pieces (kite, ball) are not ground clutter and stay out of it.
        var extent: CGRect {
            switch self {
            case .picnic:
                // Voxel blanket ±0.69 × ±0.56; sitters at (±0.44, ∓0.44) plus
                // their 0.2 seat radius; the corgi lounges at (+0.25, +0.85).
                CGRect(x: -0.85, y: -0.75, width: 1.7, height: 1.95)
            case .kite:
                // Only the flyer touches the ground; the kite itself is airborne.
                CGRect(x: -0.45, y: -0.45, width: 0.9, height: 0.9)
            case .dogWalk:
                // Walker orbits ±0.9 × ±0.6; the corgi trots a 1.1× wider loop
                // (±0.99 × ±0.66) plus half its body length.
                CGRect(x: -1.25, y: -0.92, width: 2.5, height: 1.84)
            case .ballGame:
                // Players at ±1.25 plus their shoulder radius.
                CGRect(x: -1.5, y: -0.4, width: 3.0, height: 0.8)
            case .gardening:
                // Gardener at the anchor, timber bed centred at (+0.6, 0) and the
                // watering can at (+0.2, +0.35).
                CGRect(x: -0.35, y: -0.35, width: 1.4, height: 0.8)
            }
        }

        func footprint(x: CGFloat, y: CGFloat) -> CGRect {
            extent.offsetBy(dx: x, dy: y)
        }
    }

    struct ActivityScene: Equatable, Sendable {
        let kind: ActivityKind
        /// World-space anchor: open meadow beside the plot when there is
        /// room, otherwise well inside the plaza slab.
        let x: CGFloat
        let y: CGFloat
        /// Ground elevation under the anchor: 0 on the meadow, the slab
        /// top on a plaza.
        var z: CGFloat = 0

        /// World rect the scene's actors and props occupy on the ground.
        var footprint: CGRect { kind.footprint(x: x, y: y) }
    }

    /// Height of a GPU plot's stone slab; plaza-top props draw here.
    static let plotSlabHeight = CityScale.plotSlabHeight
    /// Extra gap between an activity and roads, sidewalks and plot curbs.
    static let activityMargin: CGFloat = 1.0
    /// The plot rim along the street-facing (y + d) edge is the curb lane
    /// parked cars use; plaza activities stay this far inside it.
    static let plotCurbLaneDepth: CGFloat = 1.6

    static func activityKind(plotID: String) -> ActivityKind {
        let seed = unitSeed("\(plotID)-activity")
        let kinds = ActivityKind.allCases
        return kinds[min(kinds.count - 1, Int(seed * Double(kinds.count)))]
    }

    /// Footprints an activity must clear when it sits on the open meadow.
    static let meadowActivityBlockers: Set<CityOccupancy.Tag> = [
        .road, .avenue, .river, .bridge, .plot, .building, .shop, .tree, .woodland, .parkingLot, .parkingDriveway,
        .lamp, .intersection, .campground, .campClearing, .terrain, .prop, .fixture, .parkedCar, .activity,
    ]

    /// Footprints an activity must clear when it falls back onto its plaza.
    static let plazaActivityBlockers: Set<CityOccupancy.Tag> = [
        .road, .avenue, .parkingLot, .parkingDriveway,
        .building, .shop, .tree, .lamp, .lotCorner, .prop, .fixture, .parkedCar, .activity,
    ]

    /// Deterministic leisure vignette for a plot, resolved against the
    /// placement registry. The kind hashes from the plot id. The scene
    /// prefers open meadow just outside the plot's camera-facing edges (so
    /// picnics, kites and dog walks sit on grass, not stone), then any other
    /// meadow edge, then a plaza spot whose whole extent stays inside the
    /// curb and clear of every building, tree and the curb parking lane.
    /// Returns nil when nothing fits.
    static func activityScene(
        for plot: CityPlot,
        occupancy: CityOccupancy,
        groundBounds: CGRect?
    ) -> ActivityScene? {
        guard !plot.isCivic else { return nil }
        let kind = activityKind(plotID: plot.id)
        let extent = kind.extent
        let plotRect = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        let gap = activityMargin
        let rotation = Int(unitSeed("\(plot.id)-activity-corner") * 3)
        func along(_ count: Int) -> [CGFloat] {
            let fractions: [CGFloat] = [0.3, 0.55, 0.8]
            return (0..<count).map { fractions[(rotation + $0) % fractions.count] }
        }
        // Meadow candidates `reach` beyond the plot edge, camera-facing edges
        // first (+y, +x), then the far edges, each sampled at three
        // hash-rotated stations.
        func meadow(reach: CGFloat) -> [(CGFloat, CGFloat)] {
            var points: [(CGFloat, CGFloat)] = []
            for fraction in along(3) {
                points.append((plot.x + plot.w * fraction, plotRect.maxY + reach - extent.minY))
            }
            for fraction in along(3) {
                points.append((plotRect.maxX + reach - extent.minX, plot.y + plot.d * fraction))
            }
            for fraction in along(3) {
                points.append((plot.x + plot.w * fraction, plotRect.minY - reach - extent.maxY))
            }
            for fraction in along(3) {
                points.append((plotRect.minX - reach - extent.maxX, plot.y + plot.d * fraction))
            }
            return points
        }
        let safeGround = groundBounds?.insetBy(dx: 3, dy: 3)
        func firstMeadow(_ candidates: [(CGFloat, CGFloat)]) -> ActivityScene? {
            for (cx, cy) in candidates {
                let rect = kind.footprint(x: cx, y: cy)
                if let safeGround, !safeGround.contains(rect) { continue }
                guard occupancy.isClear(rect: rect.insetBy(dx: -gap, dy: -gap), blockedBy: meadowActivityBlockers) else { continue }
                return ActivityScene(kind: kind, x: cx, y: cy, z: 0)
            }
            return nil
        }
        if let scene = firstMeadow(meadow(reach: gap)) { return scene }
        // Plaza fallback: the whole extent inside the curb stroke, off the
        // street-facing curb lane, clear of buildings and trees.
        let inner = CGRect(
            x: plotRect.minX + gap,
            y: plotRect.minY + gap,
            width: plotRect.width - gap - gap,
            height: plotRect.height - gap - plotCurbLaneDepth
        )
        // Last resort when the street grid hugs the plot and the plaza is
        // full: the open ground across the street.
        let acrossTheStreet = [CGFloat(3), 5, 7, 9].flatMap { meadow(reach: gap + $0) }
        guard inner.width >= extent.width, inner.height >= extent.height else { return firstMeadow(acrossTheStreet) }
        let minX = inner.minX - extent.minX, maxX = inner.maxX - extent.maxX
        let minY = inner.minY - extent.minY, maxY = inner.maxY - extent.maxY
        let plaza: [(CGFloat, CGFloat)] = [
            (minX, maxY), (maxX, maxY), ((minX + maxX) / 2, maxY),
            (maxX, (minY + maxY) / 2), (minX, (minY + maxY) / 2),
            (minX, minY), (maxX, minY), ((minX + maxX) / 2, minY),
        ]
        let start = Int(unitSeed("\(plot.id)-activity-corner") * Double(plaza.count))
        for offset in 0..<plaza.count {
            let (cx, cy) = plaza[(start + offset) % plaza.count]
            let rect = kind.footprint(x: cx, y: cy)
            guard occupancy.isClear(rect: rect.insetBy(dx: -0.4, dy: -0.4), blockedBy: plazaActivityBlockers) else { continue }
            return ActivityScene(kind: kind, x: cx, y: cy, z: plotSlabHeight)
        }
        return firstMeadow(acrossTheStreet)
    }

    struct KaijuPose: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let heading: CGFloat
        let bob: CGFloat
        /// Walk-cycle phase 0...1; the two feet alternate lifts off this.
        var step: CGFloat = 0.31
        /// Foot fore-aft half-excursion in world units. Derived from the
        /// patrol speed (travelRate * walkPeriod / 4) so a stance foot's
        /// linear backtrack cancels the body's ground speed exactly and
        /// planted feet never slide.
        var stride: CGFloat = 0.2
        /// Lateral carriage sway; the rig subtracts it from the feet so
        /// planted toes keep the patrol lane while the body rolls.
        var sway: CGFloat = 0
        /// Tail-wag clock in radians; the rig phase-shifts it per segment
        /// so the tail ripples instead of swinging as one stick.
        var tailPhase: CGFloat = 1.1
        /// Roar envelope 0...1: jaw drop, head rear, dorsal glow, breath.
        var roar: CGFloat = 0
        /// Cluster-derived liveliness 0...1; scales every motion amplitude.
        var liveliness: CGFloat = 1
        var state: KaijuState = .meadowLounge
        var dorsalCharge: Double = 0
        var roarProgress: Double?
        var reasonText = "Lounging by the river"
        /// Skyward atomic beam envelope under heavy GPU load, 0...1.
        var skyBeam: CGFloat = 0
        /// Head turn in sixteenth-turns toward the ferry or the saucer.
        var glance = 0

        /// Jaw lower-z drop while roaring.
        var jawDrop: CGFloat { roar * 0.62 }
        /// Head/neck/snout lift while roaring.
        var headRear: CGFloat { roar * 0.95 }
    }

    enum KaijuState: Equatable, Sendable {
        case meadowLounge, heatPatrol, roarSalute, stormFlinch
    }

    struct KaijuHabitat: Sendable {
        let corridor: RouteMetrics

        init(bounds: CGRect, occupancy: CityOccupancy) {
            let blockedTags: Set<CityOccupancy.Tag> = [
                .plot, .building, .shop, .bridge, .campground, .terrain, .tree, .woodland,
                .road, .avenue, .parkingLot, .parkingDriveway, .prop, .fixture, .activity, .campClearing,
            ]
            let footprint = CityVoxelKaiju.worldBox(KaijuPose(x: 0, y: 0, heading: -1, bob: 0), still: true).footprint
                .insetBy(dx: -0.25, dy: -0.25)
            let west = bounds.minX - footprint.minX
            let east = bounds.maxX - footprint.maxX
            let north = bounds.minY - footprint.minY
            let south = bounds.maxY - footprint.maxY
            guard east > west, south > north else {
                corridor = RouteMetrics([])
                return
            }
            // Search the eastern meadow from several bank approaches, not
            // from a single offset that a grove or campground could sever.
            let width = Int(ceil((east - west) / 2.5)) + 1
            let height = Int(ceil((south - north) / 2.5)) + 1
            let dx = (east - west) / CGFloat(width - 1)
            let dy = (south - north) / CGFloat(height - 1)
            func point(_ cell: Int) -> (CGFloat, CGFloat) {
                (west + CGFloat(cell % width) * dx, north + CGFloat(cell / width) * dy)
            }
            let unvisited = -1, blocked = -2
            var parents = [Int](repeating: unvisited, count: width * height)
            for obstacle in occupancy.footprints where blockedTags.contains(obstacle.tag) {
                let box = obstacle.rect
                let left = max(0, Int(ceil((box.minX - footprint.maxX - west) / dx)))
                let right = min(width - 1, Int(floor((box.maxX - footprint.minX - west) / dx)))
                let top = max(0, Int(ceil((box.minY - footprint.maxY - north) / dy)))
                let bottom = min(height - 1, Int(floor((box.maxY - footprint.minY - north) / dy)))
                if left > right || top > bottom { continue }
                for row in top...bottom {
                    for cell in (row * width + left)...(row * width + right) { parents[cell] = blocked }
                }
            }

            let river = occupancy.polygons.filter { $0.tag == .river }
            var frontier: [Int] = []
            var nearestBank: (cell: Int, score: CGFloat)?
            for row in 0..<height {
                let y = north + CGFloat(row) * dy
                let s = min(1, max(0, (y - 28) / 112))
                let bankX = CityScape.riverPoint(s, lateral: CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)).x
                for column in 0..<width {
                    let cell = row * width + column
                    guard parents[cell] == unvisited else { continue }
                    let x = west + CGFloat(column) * dx
                    let lateral = x - bankX
                    guard (river.isEmpty || lateral >= 0), !river.contains(where: {
                        $0.intersects(rect: footprint.offsetBy(dx: x, dy: y))
                    }) else {
                        parents[cell] = blocked
                        continue
                    }
                    let overhang = max(0, 28 - y, y - 140)
                    let score = hypot(lateral, overhang)
                    if score < (nearestBank?.score ?? .infinity) { nearestBank = (cell, score) }
                    if (0...16).contains(lateral), overhang == 0, !(0.30...0.70).contains(s) {
                        parents[cell] = cell
                        frontier.append(cell)
                    }
                }
            }
            if frontier.isEmpty, let nearestBank {
                parents[nearestBank.cell] = nearestBank.cell
                frontier.append(nearestBank.cell)
            }

            // Each orthogonal step is shorter than the footprint on either
            // axis, so the two checked endpoint rectangles cover its whole
            // swept rectangle. No animation-frame collision work is needed.
            var head = 0
            while head < frontier.count {
                let cell = frontier[head]
                let x = cell % width, y = cell / width
                func visit(_ next: Int) {
                    guard parents[next] == unvisited else { return }
                    parents[next] = cell
                    frontier.append(next)
                }
                if x + 1 < width { visit(cell + 1) }
                if y + 1 < height { visit(cell + width) }
                if x > 0 { visit(cell - 1) }
                if y > 0 { visit(cell - width) }
                head += 1
            }
            var route: [(CGFloat, CGFloat)] = []
            if var cell = frontier.last {
                route.append(point(cell))
                while parents[cell] != cell {
                    cell = parents[cell]
                    route.append(point(cell))
                }
            }
            route.reverse()
            corridor = RouteMetrics(route)
        }

        func distance(nearest target: CGPoint) -> CGFloat {
            var result: CGFloat = 0
            var best = CGFloat.infinity
            for segment in corridor.segments {
                let dx = segment.endX - segment.startX, dy = segment.endY - segment.startY
                let tx = target.x - segment.startX, ty = target.y - segment.startY
                let t = min(1, max(0, (tx * dx + ty * dy) / (segment.length * segment.length)))
                let x = tx - dx * t, y = ty - dy * t
                let distance = x * x + y * y
                if distance < best {
                    best = distance
                    result = segment.prefixLength + t * segment.length
                }
            }
            return result
        }
    }

    struct KaijuLure: Equatable, Sendable {
        let anchor: CGPoint
        let dorsalCharge: Double
        let reasonText: String

        static func hottest(in scape: CityScape, mood: ClusterMood, vitals: ClusterVitals) -> Self? {
            var best: (plot: CityPlot, temperature: Double?, utilization: Double?, power: Double?, score: Double)?
            for plot in scape.plots where !plot.isCivic {
                guard let node = mood.nodesByPlotID[plot.id], !node.isDrained else { continue }
                let temperature = node.temperatureCelsius
                let utilization = node.slotUtilizationFraction
                let power = node.powerWattsPerDevice
                let hot = (temperature ?? 0) >= 72, busy = (utilization ?? 0) >= 0.80
                guard hot || busy || plot.id == vitals.busiestPlotID else { continue }
                let score = hot ? 2 + (temperature ?? 0) / 100 : busy ? 1 + (utilization ?? 0) : 0
                if score > (best?.score ?? -.infinity) {
                    best = (plot, temperature, utilization, power, score)
                }
            }
            guard let best else { return nil }
            let plot = best.plot
            var reason = "Drawn to \(plot.node.name)"
            if let temperature = best.temperature { reason += " · \(Int(temperature.rounded()))°C" }
            if let utilization = best.utilization { reason += " · \(Int((utilization * 100).rounded()))% GPU" }
            let utilization = best.utilization ?? mood.nodesByPlotID[plot.id]?.load ?? mood.load
            let charge = min(1, max(0, best.power.map { 0.65 * utilization + 0.35 * min(1, $0 / 400) } ?? utilization))
            return Self(anchor: CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2),
                        dorsalCharge: charge, reasonText: reason)
        }
    }

    struct KaijuSalute: Equatable, Sendable {
        static let duration: TimeInterval = 2.6
        let start: Date
        let reasonText: String
    }

    static func kaijuRoamer(date: Date, reduceMotion: Bool, habitat: KaijuHabitat,
                            patrolAnchor: CGFloat?, load: Double, charge: Double,
                            patrolReason: String?, salute: KaijuSalute?, flash: Double,
                            travelCenter: CGFloat? = nil) -> KaijuPose {
        let seconds = date.timeIntervalSinceReferenceDate
        let patrol = patrolAnchor != nil || load >= 0.35
        let roarProgress = salute.flatMap {
            let elapsed = date.timeIntervalSince($0.start)
            return (0..<KaijuSalute.duration).contains(elapsed) ? elapsed / KaijuSalute.duration : nil
        }
        let state: KaijuState = flash > 0.04 ? .stormFlinch
            : roarProgress != nil ? .roarSalute : patrol ? .heatPatrol : .meadowLounge
        let length = habitat.corridor.length
        let range = min(length / 2, 5)
        let center = travelCenter ?? patrolAnchor ?? (patrol ? length * 0.65 : range)
        let period = 64.0
        let gaitDate = roarProgress == nil ? date : salute?.start ?? date
        let gaitTime = gaitDate.timeIntervalSinceReferenceDate
        let phase = positiveRemainder(gaitTime / period, 1)
        let offset = reduceMotion ? 0 : (2 * triangleWave(phase) - 1) * range
        let distance = center + offset
        let point = habitat.corridor.sample(distance: distance)
        let motion = !reduceMotion && state != .stormFlinch && state != .roarSalute && range > 0
        let walkPeriod = 2.6
        let step = motion ? CGFloat(positiveRemainder(gaitTime / walkPeriod, 1)) : 0
        let flinch = reduceMotion ? 0 : CGFloat(min(1, flash))
        let roar = roarProgress.map { reduceMotion ? 0.85 : min(1, $0 * 8, (1 - $0) * 5) } ?? 0
        let reason = switch state {
        case .meadowLounge: "Lounging by the river"
        case .heatPatrol: patrolReason ?? "Patrolling the meadow"
        case .roarSalute: salute?.reasonText ?? "Saluting the city"
        case .stormFlinch: "Startled by lightning"
        }
        return KaijuPose(
            x: point.x, y: point.y, heading: -1,
            bob: (motion ? 0.16 * sin(step * .pi * 2) : 0) - 0.62 * flinch,
            step: step, stride: motion && (0..<length).contains(distance) ? range * CGFloat(walkPeriod / period) : 0,
            sway: 0, tailPhase: reduceMotion ? 1.1 : CGFloat(seconds * .pi * 2 / 5.2),
            roar: state == .stormFlinch ? 0 : CGFloat(roar), liveliness: patrol ? 0.85 : 0.32,
            state: state, dorsalCharge: charge, roarProgress: state == .roarSalute ? roarProgress : nil,
            reasonText: reason
        )
    }

    /// What the saucer should look at this cycle, derived from cluster data.
    /// All fields optional: a fully idle cluster leaves the UFO on patrol.
    struct UFOMission: Equatable, Sendable {
        /// World-space center of the busiest lit plot (most jobs, then load).
        var scanTarget: CGPoint?
        var scanSite: String?
        /// Scheduler job pressure at the scan target; drives beam strength while hovering.
        var scanIntensity: Double = 0
        /// World-space anchor of the pending-job queue.
        var queueTarget: CGPoint?
        var queueDepth: Int = 0
    }

    enum UFOBeamTint: Equatable, Sendable {
        case cyan, marigold, amber, coral

        var rgb: UInt32 {
            switch self {
            case .cyan: 0x59E8F6
            case .marigold: 0xFFDB68
            case .amber: 0xFFAC43
            case .coral: 0xFF7970
            }
        }

        var pigment: RGB {
            RGB(r: Double((rgb >> 16) & 255), g: Double((rgb >> 8) & 255), b: Double(rgb & 255))
        }
    }

    struct UFOInvestigation: Equatable, Sendable {
        static let duration: TimeInterval = 15
        let start: Date
        let target: CGPoint
        let tint: UFOBeamTint
        let reasonText: String
    }

    struct UFOEvent: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let altitude: CGFloat
        let beam: CGFloat
        var tint: UFOBeamTint = .cyan
        var reasonText = "Patrolling the river"

        var worldCenter: CGPoint { CGPoint(x: x, y: y) }
        var projectedCenter: CGPoint { IsoProjection.project(x, y, altitude) }

        var groundLight: CityPixelLight {
            let density = Float(CityVoxelStack.groundTexelsPerWorldUnit)
            // The wide lower cone catches both ground and elevated roofs.
            return CityPixelLight(position: SIMD3(Float(x), Float(y), 3.5) * density,
                                  color: tint.rgb, radius: (6 + 3 * Float(beam)) * density,
                                  intensity: 1.45 * Float(beam))
        }
    }

    /// The 90-second patrol can detour to the busiest plot or pending queue.
    /// New scheduler events interrupt it for a dedicated inspection.
    static func ufoEvent(date: Date, reduceMotion: Bool, bounds: CGRect, mission: UFOMission? = nil,
                         investigation: UFOInvestigation? = nil) -> UFOEvent {
        let patrol = ufoPatrol(date: date, reduceMotion: reduceMotion, bounds: bounds, mission: mission)
        guard let investigation else { return patrol }
        let elapsed = date.timeIntervalSince(investigation.start)
        guard (0..<UFOInvestigation.duration).contains(elapsed) else { return patrol }
        let approach = min(1, elapsed / 2.6)
        let depart = max(0, min(1, (elapsed - 11) / (UFOInvestigation.duration - 11)))
        func smooth(_ value: Double) -> Double { value * value * (3 - 2 * value) }
        let toward = reduceMotion ? 1 : smooth(approach) * (1 - smooth(depart))
        let target = investigation.target
        return UFOEvent(
            x: patrol.x + (target.x - patrol.x) * toward,
            y: patrol.y + (target.y - patrol.y) * toward,
            altitude: patrol.altitude + (15.8 - patrol.altitude) * toward,
            beam: patrol.beam + (0.94 - patrol.beam) * toward,
            tint: investigation.tint, reasonText: investigation.reasonText
        )
    }

    private static func ufoPatrol(date: Date, reduceMotion: Bool, bounds: CGRect, mission: UFOMission?) -> UFOEvent {
        let seconds = date.timeIntervalSinceReferenceDate
        let sortieLength: Double = 90
        let phase = reduceMotion ? 0.58 : positiveRemainder(seconds / sortieLength, 1)
        let sweep = 0.5 - 0.5 * cos(phase * .pi * 2)
        let radius = CityVoxelAerial.ufoFootprintRadius
        let safe = bounds.insetBy(dx: radius, dy: radius)
        // The quiet flight lane also anchors sortie departures and returns.
        let patrol = (
            x: safe.minX + safe.width * (0.799 + 0.03 * sweep),
            y: safe.minY + safe.height * 0.446
        )
        guard let mission, mission.scanTarget != nil || mission.queueTarget != nil else {
            return UFOEvent(
                x: patrol.x,
                y: patrol.y,
                altitude: 22.4 + CGFloat(sin(phase * .pi * 2)) * 1.5,
                beam: reduceMotion
                    ? 0.42
                    : 0.34 + 0.28 * triangleWave(phase * 2)
            )
        }

        let loop = reduceMotion ? 0 : Int(floor(seconds / sortieLength))
        let sortie = reduceMotion ? 0.5 : phase
        // Alternate between scanning the busiest plot and inspecting the queue.
        let visitQueue = mission.queueDepth > 0
            && mission.queueTarget != nil
            && (mission.scanTarget == nil || loop % 2 == 1)
        let destination = visitQueue ? mission.queueTarget! : mission.scanTarget
        guard let target = destination else {
            // Work exists only in the other category this loop; hold the lane.
            return UFOEvent(x: patrol.x, y: patrol.y, altitude: 22.4, beam: 0.2)
        }
        let beamStrength = visitQueue
            ? min(1, 0.3 + 0.12 * Double(mission.queueDepth))
            : 0.35 + 0.65 * min(1, max(0, mission.scanIntensity))

        // Sortie envelope: approach (0..0.3), hover (0.3..0.75), depart (0.75..1).
        let approach = min(1, CGFloat(sortie / 0.3))
        let depart = sortie > 0.75 ? CGFloat((sortie - 0.75) / 0.25) : 0
        let easedApproach = approach * approach * (3 - 2 * approach)
        let easedDepart = depart * depart * (3 - 2 * depart)
        let toward = easedApproach * (1 - easedDepart)
        // Slow inspection drift while hovering.
        let hover = min(1, max(0, (CGFloat(sortie) - 0.3) / 0.12)) * (1 - easedDepart)
        let driftAngle = seconds * 0.9
        let drift = (
            x: cos(driftAngle) * 1.1 * hover,
            y: sin(driftAngle) * 0.8 * hover
        )
        let x = patrol.x + (target.x + drift.x - patrol.x) * toward
        let y = patrol.y + (target.y + drift.y - patrol.y) * toward
        let altitude = 22.4 - 5.6 * hover + CGFloat(sin(seconds * 1.7)) * 0.5 * hover
        let pulse = reduceMotion ? 0.5 : 0.5 + 0.5 * sin(seconds * 2.3)
        let beam = 0.15 + (beamStrength - 0.15) * hover * (0.75 + 0.25 * pulse)
        let reason: String
        if toward < 0.25 {
            reason = "Patrolling the river"
        } else if visitQueue {
            reason = "Surveying the queue · \(mission.queueDepth) pending"
        } else {
            reason = mission.scanSite.map { "Scanning busy district · \($0)" } ?? "Scanning the busiest district"
        }
        return UFOEvent(x: x, y: y, altitude: altitude, beam: beam, reasonText: reason)
    }

    private static func triangleWave(_ value: Double) -> CGFloat { CGFloat(1 - abs(2 * positiveRemainder(value, 1) - 1)) }

    static func unitSeed(_ value: String) -> Double {
        let hash = value.utf8.reduce(UInt64(1_469_598_103_934_665_603)) { partial, byte in (partial ^ UInt64(byte)) &* 1_099_511_628_211 }
        return Double(hash % 1_000_000) / 1_000_000
    }

    static func positiveRemainder(_ value: Double, _ modulus: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: modulus)
        return remainder >= 0 ? remainder : remainder + modulus
    }
}


/// One pure, deterministic per-frame answer to "what is the world doing right now?"
/// Renderers and simulations read this instead of scattering weather/night checks.
struct CityWorldPolicy: Equatable, Sendable {
    /// `WeatherTier` has no dedicated rain case; `.surge` and above render rain.
    static let rainTier: WeatherTier = .surge
    static let highWind = 0.85

    let night: Double
    let wet: Bool
    let lawnLeisureOpacity: Double
    let kitesFlying: Bool
    let cafePatronOpacity: Double
    let campfireIntensity: Double
    let campersOutside: Bool
    let balloonsFlying: Bool
    let birdsActive: Bool
    let rowboatActive: Bool
    let vehicleHeadlightsOn: Bool
    let pedestrianUmbrellas: Bool
    let pedestrianHurryFactor: Double
    let scaffoldWorkersActive: Bool
    let scaffoldWorkLampsOn: Bool
    // MARK: Fantasy gates (Wave 8). A calm, clear day keeps every one of
    // these off except the golem's quiet runes, birds and the fairy ring's
    // daytime mushrooms.
    /// Clear twilight or night: the UFO may land a scout party.
    let alienVisitsAllowed: Bool
    /// Clear starry night: shooting stars and the occasional meteor.
    let shootingStars: Bool
    let meteorsAllowed: Bool
    /// The population and the director agree on first light.
    var zombieHour: Bool { night >= 0.6 }
    /// 0...1 glide envelope over golden hour, dusk and dawn.
    let dragonGlide: Double
    /// 0...1 firefly/bioluminescent glow on the woodland fairy ring.
    let fairyGlow: Double
    let golemRunes: Bool
    let golemBirds: Bool
    /// Storm ward; the director also raises it during a shambler surge.
    let golemStormWard: Bool
    /// High GPU load (surge and above): the kaiju may fire skyward.
    let kaijuSkyBeam: Bool

    init(night: Double, weatherTier: WeatherTier, storm: Bool, wind: Double, dayFraction: Double? = nil) {
        let n = min(max(night, 0), 1)
        let wet = storm || weatherTier >= Self.rainTier
        self.night = n
        self.wet = wet

        let fade = Self.smoothstep(0.52, 0.72, n)
        lawnLeisureOpacity = wet ? 0 : 1 - fade
        kitesFlying = lawnLeisureOpacity > 0 && wind <= Self.highWind

        if wet {
            cafePatronOpacity = 0
        } else if n > 0.85 {
            cafePatronOpacity = 0.25
        } else {
            cafePatronOpacity = 1 - 0.75 * Self.smoothstep(0.75, 0.85, n)
        }

        if wet {
            campfireIntensity = 0.22
        } else {
            campfireIntensity = 0.55 + 0.45 * Self.smoothstep(0.2, 0.5, n)
        }
        campersOutside = !wet
        balloonsFlying = !wet && wind <= Self.highWind
        birdsActive = !wet && n < 0.45
        rowboatActive = !wet
        vehicleHeadlightsOn = n >= 0.25 || wet
        pedestrianUmbrellas = wet
        pedestrianHurryFactor = storm ? 1.6 : (wet ? 1.35 : 1.0)
        let severeWeather = storm || weatherTier == .storm
        scaffoldWorkersActive = !severeWeather
        scaffoldWorkLampsOn = n >= 0.25 || severeWeather

        let clear = !wet && weatherTier <= .active
        alienVisitsAllowed = clear && n >= 0.55
        shootingStars = clear && n >= 0.75
        meteorsAllowed = clear && n >= 0.85
        if let t = dayFraction.map({ $0 - $0.rounded(.down) }) {
            let dusk = Self.smoothstep(0.70, 0.74, t) * (1 - Self.smoothstep(0.84, 0.87, t))
            let dawn = Self.smoothstep(0.21, 0.24, t) * (1 - Self.smoothstep(0.30, 0.33, t))
            dragonGlide = (wet || wind > Self.highWind) ? 0 : max(dusk, dawn)
        } else {
            dragonGlide = 0
        }
        fairyGlow = Self.smoothstep(0.4, 0.75, n) * (wet ? 0.45 : 1)
        golemRunes = clear
        golemBirds = clear && n < 0.6
        golemStormWard = storm || weatherTier == .storm
        kaijuSkyBeam = weatherTier >= .surge
    }

    init(sample: CityPalette.Sample, weatherTier: WeatherTier, storm: Bool, wind: Double) {
        self.init(night: sample.night, weatherTier: weatherTier, storm: storm, wind: wind, dayFraction: sample.t)
    }

    func permitsScaffoldWork(brownout: Bool) -> Bool {
        scaffoldWorkersActive && !brownout
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}


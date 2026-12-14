import CoreGraphics
import Foundation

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
                                   visitor: Date?, fallback: CGPoint) -> UFOInvestigation? {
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
            case let .leaseExpiring(_, plot, seconds) where age < Double(seconds):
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
                      telemetry: CityTelemetryDirectives, sites: [String: SiteLifecycle] = [:])
        -> (directives: CityWorldDirectives, river: CityRiverAvoidance.Transition) {
        let signals = sky.signals
        let mission = UFOMission(scanTarget: vitals.busiestAnchor,
                                 scanSite: signals.busiestHost,
                                 scanIntensity: vitals.busiestJobPressure,
                                 queueTarget: vitals.pendingJobs > 0 ? CityVehicleSystem.queueHead : nil,
                                 queueDepth: vitals.pendingJobs)
        let stop = inspection(events: events, plots: plots, date: date, visitor: visitor,
                              fallback: vitals.busiestAnchor ?? signals.firstFreeGPU ?? CityVehicleSystem.queueHead)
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
                     events: [StampedWorldEvent], date: Date) -> CityMythicSignals {
        var out = CityMythicSignals(totalGPUs: vitals.totalGPUs, usedGPUs: vitals.usedGPUs, pendingGPU: mood.pendingGPU,
                                    load: mood.load, tier: mood.tier)
        var utilSum = 0.0, utilCount = 0
        var ownJobs = Set<String>()
        var faultedNodes: [String: (tier: RuinTier, index: Int)] = [:]
        for plot in scape.plots {
            let node = plot.node
            let tier = RuinTier.tier(for: plot)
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
    func applying(events: [StampedWorldEvent], date: Date) -> Self {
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
            case let .leaseExpiring(_, plotID, remaining) where out.leaseAt == nil:
                let left = Double(remaining) - age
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
        if let flight, layout.dragonPath.count >= 2 {
            let u = flight.into / dragonFlight
            let (point, tangent) = along(layout.dragonPath, fraction: u)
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

    static func along(_ path: [CGPoint], fraction: Double) -> (CGPoint, CGVector) {
        var lengths: [CGFloat] = []
        for (a, b) in zip(path, path.dropFirst()) { lengths.append(hypot(b.x - a.x, b.y - a.y)) }
        let total = lengths.reduce(0, +)
        var remaining = CGFloat(min(max(fraction, 0), 1)) * total
        for (index, length) in lengths.enumerated() {
            let a = path[index], b = path[index + 1]
            if remaining <= length || index == lengths.count - 1 {
                let u = length > 0 ? min(1, remaining / length) : 0
                return (CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u),
                        CGVector(dx: b.x - a.x, dy: b.y - a.y))
            }
            remaining -= length
        }
        return (path.last ?? .zero, CGVector(dx: 1, dy: 0))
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


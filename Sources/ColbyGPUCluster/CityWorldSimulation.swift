import CoreGraphics
import Foundation
import Observation

/// The city ingests scheduler and telemetry changes here; a renderer sees
/// only an immutable snapshot sampled at its animation clock.
@MainActor @Observable
final class CityWorldSimulation {
    /// One in-flight construction animation: a plot rising from its settled
    /// stage toward a higher job-progress target.
    struct DensityTransition: Equatable {
        let fromStage: Int
        let toStage: Int
        let start: Date
    }

    static let densityTransitionDuration: TimeInterval = 1.15

    /// A mature plot (campus era or older) whose job just completed: its
    /// visible era and density step down over `eraWindDownDuration` instead
    /// of vanishing in one reconcile, while the festival lights fade out.
    struct EraWindDown: Equatable {
        let fromEra: CityRuntimeEra
        let fromStage: Int
        let start: Date

        func progress(at date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(start) / CityWorldSimulation.eraWindDownDuration))
        }

        /// The stepped era shown at `date`, never below the live target.
        func era(at date: Date, target: CityRuntimeEra) -> CityRuntimeEra {
            let held = Int((Double(fromEra.rawValue) * (1 - progress(at: date))).rounded(.up))
            return max(target, CityRuntimeEra(rawValue: held) ?? .idle)
        }

        func stage(at date: Date) -> Int {
            Int((Double(fromStage) * (1 - progress(at: date))).rounded(.up))
        }
    }

    nonisolated static let eraWindDownDuration: TimeInterval = 45

    /// Plots whose node recently finished a job: plot id -> launch date for
    /// the celebratory firework. Entries expire after the burst plays out.
    private(set) var celebrationsByPlot: [String: Date] = [:]
    private(set) var gentlePuffsByPlot: [String: Date] = [:]
    private(set) var hazardSighsByPlot: [String: Date] = [:]

    static let exitPuffDuration: TimeInterval = 1.45
    private static let recentEventCapacity = 32
    private static let recentEventLifetime: TimeInterval = 30
    @ObservationIgnored private(set) var recentEvents: [StampedWorldEvent] = []
    /// Longer memory of the edges the mythic vignettes answer to (launches,
    /// completions, failures, node states, leases, queueing).
    private static let mythicEventCapacity = 48
    @ObservationIgnored private(set) var mythicEvents: [StampedWorldEvent] = []
    @ObservationIgnored private(set) var eventSerial = 0
    private(set) var nextLeaseBoundary: Date?

    /// Interactive click/tap reaction timers (never included in CityBaseRenderKey).
    private(set) var kaijuRoarUntil: Date?
    private(set) var titanWinkUntil: Date?
    private var ufoInvestigationRequestedAt: Date?
    private var balloonBurnerStartedAt: Date?
    @ObservationIgnored private var kaijuSalute: CityWhimsy.KaijuSalute?
    @ObservationIgnored private var lastKaijuRipple: Date?
    @ObservationIgnored private var lastCreatureEventSerial = 0
    @ObservationIgnored private var ufoInvestigation: CityWhimsy.UFOInvestigation?
    @ObservationIgnored private var lastUFOClick: Date?
    @ObservationIgnored private var kaijuHabitat: (id: UUID, model: CityWhimsy.KaijuHabitat)?
    @ObservationIgnored private var kaijuLure: CityWhimsy.KaijuLure?
    @ObservationIgnored private var kaijuTravel: (anchor: CGPoint?, patrolling: Bool, from: CGFloat, to: CGFloat, start: Date)?
    @ObservationIgnored private var titanWatchPoint: CGPoint?

    /// Settled per-plot density stage: what the retained base renders.
    private(set) var settledStages: [String: Int] = [:]
    /// Active construction animations keyed by plot id.
    private(set) var densityTransitions: [String: DensityTransition] = [:]
    /// Runtime era of every plot (civic islands included) at the last reconcile.
    private(set) var settledEras: [String: CityRuntimeEra] = [:]
    /// Mature plots stepping down after a completed job, keyed by plot id.
    private(set) var windDownByPlot: [String: EraWindDown] = [:]

    @ObservationIgnored private var seenJobIDsByPlot: [String: Set<String>] = [:]
    @ObservationIgnored private(set) var previousObservation: WorldObservation?
    @ObservationIgnored private var observationDate: Date?
    @ObservationIgnored private var moodInputs: MoodInputs?
    @ObservationIgnored private var civicPlotIDs: [String] = []
    @ObservationIgnored private var agentHotPlotIDs: [String] = []
    @ObservationIgnored private var agentOwnJobIDs: [String: String] = [:]
    @ObservationIgnored private var agentOwnRunningPlots: [String] = []
    @ObservationIgnored private var agentPendingJobs: [PendingJob] = []
    @ObservationIgnored private var agentOwnQueuedJob: PendingJob?
    @ObservationIgnored private(set) var vehicles = CityVehicleSystem()
    @ObservationIgnored private var riverAvoidance = CityRiverAvoidance.Transition()

    private(set) var vitals = ClusterVitals()
    private(set) var mood = ClusterMood.calm
    @ObservationIgnored private var cloudDriftAnchor: (date: Date, distance: Double)?

    func cloudTravel(at date: Date) -> Double {
        guard let anchor = cloudDriftAnchor else { return 0 }
        return anchor.distance + max(0, date.timeIntervalSince(anchor.date)) * CityWeatherFX.cloudDriftSpeed(wind: mood.wind)
    }
    private(set) var cpuPending: [PendingJob] = []
    private(set) var campground = CityCampgroundQueue.empty

    private struct MoodInputs: Equatable {
        let identity: ClusterIdentity
        let fresh: Bool
    }

    /// The walking crowd, rebuilt only when the scape's layout changes.
    /// Advancing it per frame must not invalidate observers.
    @ObservationIgnored private var agentCache: (key: UUID, system: CityAgentSystem)?
    /// Fantasy routes, study spots and eldritch sites, rebuilt with the
    /// crowd's layout or when the haunted set changes.
    @ObservationIgnored private var fantasyCache: (key: UUID, haunted: [String], layout: CityFantasyLayout)?

    func fantasyLayout(scape: CityScape, staticPaths: CitySceneStaticPaths, haunted: [String]) -> CityFantasyLayout {
        let key = staticPaths.agentLayoutID
        if let fantasyCache, fantasyCache.key == key, fantasyCache.haunted == haunted {
            return fantasyCache.layout
        }
        let graph = agentSystem(scape: scape, staticPaths: staticPaths).navGraph
        let layout = CityFantasyLayout.make(scape: scape, staticPaths: staticPaths, graph: graph, hauntedPlotIDs: haunted)
        fantasyCache = (key, haunted, layout)
        return layout
    }

    /// Builds the nav graph and crowd without touching the director cache.
    /// Safe to call from a detached task; the live path installs the result.
    nonisolated static func makeAgentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityAgentSystem {
        let graph = CityNavGraph(
            scape: scape,
            occupancy: staticPaths.occupancy,
            groundBounds: staticPaths.groundWorldBounds,
            campgrounds: staticPaths.campgrounds
        )
        return CityAgentSystem(scape: scape, graph: graph, placement: staticPaths.placement,
                               campgrounds: staticPaths.campgrounds.map(\.center))
    }

    /// Installs a crowd built off the main actor so the next `agentSystem`
    /// lookup is a cache hit.
    func installAgentSystem(_ system: CityAgentSystem, for staticPaths: CitySceneStaticPaths) {
        agentCache = (staticPaths.agentLayoutID, system)
    }

    /// The crowd for this layout. Building the nav graph is the only
    /// expensive step, so it runs once per plot arrangement. Harness and
    /// tests still call this synchronously; the live scene installs first.
    func agentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityAgentSystem {
        let key = staticPaths.agentLayoutID
        if let agentCache, agentCache.key == key {
            return agentCache.system
        }
        let system = Self.makeAgentSystem(scape: scape, staticPaths: staticPaths)
        agentCache = (key, system)
        return system
    }

    // MARK: - Director events (live overlay only; never in CityBaseRenderKey)

    /// A drain or recovery ring expanding from a plot.
    struct StatusRing: Equatable {
        let start: Date
        /// true: the node was drained (amber); false: it recovered (emerald).
        let drained: Bool
    }

    /// A burst of leaves shaken from a clicked tree, in world coordinates.
    struct LeafBurst: Equatable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let bloomingCherry: Bool
        let start: Date
    }

    static let arrivalDuration: TimeInterval = 2.4
    static let statusRingDuration: TimeInterval = 2.4
    static let plotPulseDuration: TimeInterval = 1.6
    static let leafBurstDuration: TimeInterval = 1.4
    static let carHonkDuration: TimeInterval = 1.2

    /// Plots where a job just started: dust and a flare at the pad.
    private(set) var arrivalsByPlot: [String: Date] = [:]
    private(set) var statusRingsByPlot: [String: StatusRing] = [:]
    /// Clicked buildings: a load pulse and a cheer from nearby walkers.
    private(set) var plotPulseByPlot: [String: Date] = [:]
    private(set) var leafBursts: [LeafBurst] = []
    /// Clicked cars by their live item id: headlight flash and a horn note.
    private(set) var carHonks: [String: Date] = [:]
    private(set) var ferryHorn: Date?
    private(set) var campfireStokes: [Int: Date] = [:]

    func triggerFerryHorn(at date: Date = Date()) {
        if ferryHorn != date { ferryHorn = date }
    }

    func triggerCampfireStoke(index: Int, at date: Date = Date()) {
        guard index >= 0, campfireStokes[index] != date else { return }
        campfireStokes = campfireStokes.filter { date.timeIntervalSince($0.value) < CityCampgroundState.stokeDuration }
        campfireStokes[index] = date
    }

    func triggerPlotPulse(plotID: String, at date: Date = Date()) {
        if plotPulseByPlot[plotID] != date { plotPulseByPlot[plotID] = date }
    }

    func triggerLeafBurst(x: CGFloat, y: CGFloat, z: CGFloat, bloomingCherry: Bool = false, at date: Date = Date()) {
        let burst = LeafBurst(x: x, y: y, z: z, bloomingCherry: bloomingCherry, start: date)
        guard leafBursts.last != burst else { return }
        var next = leafBursts.filter { date.timeIntervalSince($0.start) < Self.leafBurstDuration }
        if next.count == 8 { next.removeFirst() }
        next.append(burst)
        leafBursts = next
    }

    func triggerCarHonk(carID: String, at date: Date = Date()) {
        if carHonks[carID] != date { carHonks[carID] = date }
    }

    /// 0...1 progress of a timed event, nil once it has played out.
    static func eventProgress(since start: Date?, duration: TimeInterval, at date: Date) -> Double? {
        guard let start else { return nil }
        let elapsed = date.timeIntervalSince(start)
        guard elapsed >= 0, elapsed < duration else { return nil }
        return elapsed / duration
    }

    func triggerKaijuRoar(at date: Date = Date()) {
        saluteKaiju(at: date, reason: "Saluting a visitor")
    }

    private func saluteKaiju(at date: Date, reason: String) {
        guard kaijuSalute.map({ $0.start < date }) ?? true else { return }
        kaijuSalute = .init(start: date, reasonText: reason)
        kaijuRoarUntil = date.addingTimeInterval(CityWhimsy.KaijuSalute.duration)
    }

    func triggerUFOInvestigate(at date: Date = Date()) {
        if ufoInvestigationRequestedAt != date { ufoInvestigationRequestedAt = date }
    }

    func triggerBalloonBurner(at date: Date = Date()) {
        if balloonBurnerStartedAt != date { balloonBurnerStartedAt = date }
    }

    func triggerTitanWink(at date: Date = Date()) {
        let until = date.addingTimeInterval(3.5)
        if titanWinkUntil != until { titanWinkUntil = until }
    }

    func triggerCorgiJoy(plotID: String, at date: Date = Date()) {
        agentCache?.system.reactToActivityCorgi(plotID: plotID, at: date)
    }

    /// Standalone render harnesses can synthesize an observation from their scape.
    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool,
                   identity: ClusterIdentity = ClusterIdentity(), telemetry: GPUTelemetrySnapshot = .empty,
                   pending: [PendingJob] = [], cpuPending: [PendingJob] = []) {
        var snapshot = ClusterSnapshot(generatedAt: date, nodes: [], pending: pending, cpuPending: cpuPending)
        var seen = Set<String>()
        for plot in scape.plots where seen.insert(plot.node.name).inserted {
            if plot.isCivic { snapshot.cpuNodes.append(plot.node) } else { snapshot.nodes.append(plot.node) }
        }
        reconcile(scape: scape, date: date, reduceMotion: reduceMotion, identity: identity,
                  observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
    }

    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool,
                   identity: ClusterIdentity = ClusterIdentity(), observation next: WorldObservation) {
        pruneRecentEvents(at: date)
        let previous = previousObservation
        let inputs = MoodInputs(identity: identity, fresh: next.telemetry.freshness(at: date) == .fresh)
        let leaseBoundaryReached = nextLeaseBoundary.map { $0 <= date } ?? false
        if let previous, moodInputs == inputs, !leaseBoundaryReached, next.hasSameContent(as: previous) {
            if next.snapshot.generatedAt != previous.snapshot.generatedAt { previousObservation = next }
            return
        }

        let snapshot = next.snapshot
        let nodesChanged = previous?.snapshot.nodes != snapshot.nodes || previous?.snapshot.cpuNodes != snapshot.cpuNodes
        let queuesChanged = previous?.snapshot.pending != snapshot.pending || previous?.snapshot.cpuPending != snapshot.cpuPending
        if nodesChanged || moodInputs?.identity != identity {
            agentOwnJobIDs.removeAll(keepingCapacity: true)
            for plot in scape.plots where !plot.isCivic {
                agentOwnJobIDs[plot.id] = plot.node.jobs.first { $0.state == "RUNNING" && identity.isOwn($0.user) }?.id
            }
            agentOwnRunningPlots = agentOwnJobIDs.keys.sorted()
        }
        if queuesChanged || moodInputs?.identity != identity {
            let pending = snapshot.gpuPending
            let ownQueued = pending.first { identity.isOwn($0.user) }
            agentOwnQueuedJob = ownQueued
            agentPendingJobs = Array(pending.lazy.filter { $0.id != ownQueued?.id }.prefix(8))
        }
        if nodesChanged || queuesChanged {
            let gpuPending = snapshot.gpuPending
            let nextVitals = ClusterVitals.build(scape: scape, pendingCount: gpuPending.count)
            if vitals != nextVitals { vitals = nextVitals }
            let nextCPUPending = snapshot.allCPUPending
            if cpuPending != nextCPUPending { cpuPending = nextCPUPending }
            if queuesChanged {
                let nextCampground = CityCampgroundQueue(gpu: gpuPending, cpu: nextCPUPending)
                if campground != nextCampground { campground = nextCampground }
            }
            if nodesChanged { civicPlotIDs = scape.plots.filter(\.isCivic).map(\.id) }
            if nodesChanged { reconcileTitan(snapshot: snapshot, scape: scape, date: date) }
        }

        let previousTier = mood.tier
        if nodesChanged || queuesChanged || previous?.telemetry != next.telemetry || moodInputs != inputs {
            let nextMood = ClusterMood.build(scape: scape, identity: identity, telemetry: next.telemetry,
                                             pendingGPU: vitals.pendingJobs, pendingCPU: cpuPending.count,
                                             now: date, vitals: vitals)
            if cloudDriftAnchor == nil || mood.wind != nextMood.wind {
                cloudDriftAnchor = (date, cloudTravel(at: date))
            }
            if mood != nextMood {
                mood = nextMood
                agentHotPlotIDs = nextMood.hotPlotIDs
                kaijuLure = CityWhimsy.KaijuLure.hottest(in: scape, mood: mood, vitals: vitals)
            }
        }
        let events = ClusterWorldEvent.diff(previous: previous, current: next, previousTier: previousTier,
                                            currentTier: mood.tier, identity: identity, at: date, previousAt: observationDate)
        let queuedOrigins = vehicles.promoteQueuedCars(for: events, scape: scape, at: date, reduceMotion: reduceMotion)
        if queuesChanged, previous?.snapshot.gpuPending != snapshot.gpuPending {
            vehicles.setQueue(snapshot.gpuPending, at: date, reduceMotion: reduceMotion)
        }
        var endedJobs: [String: Set<String>] = [:]
        var completedPlots: Set<String> = []
        for event in events {
            switch event {
            case let .jobCompleted(job, plots, _, _, _):
                for id in plots { endedJobs[id, default: []].insert(job.id) }
                completedPlots.formUnion(plots)
            case let .jobFailedOrCancelled(job, plots, _):
                for id in plots { endedJobs[id, default: []].insert(job.id) }
            default:
                break
            }
        }
        if nodesChanged || !queuedOrigins.isEmpty || !endedJobs.isEmpty {
            reconcilePlots(scape: scape, at: date, reduceMotion: reduceMotion, hasReconciled: previous != nil,
                           queuedOrigins: queuedOrigins, endedJobs: endedJobs, completedPlots: completedPlots)
        }
        if !events.isEmpty || nodesChanged { apply(events, scape: scape, date: date) }
        consumeCreatureEvents(scape: scape, at: date)
        let boundary = ClusterWorldEvent.nextLeaseBoundary(in: next, after: date)
        if nextLeaseBoundary != boundary { nextLeaseBoundary = boundary }
        previousObservation = next
        observationDate = date
        moodInputs = inputs
    }

    private func reconcilePlots(scape: CityScape, at date: Date, reduceMotion: Bool, hasReconciled: Bool,
                                queuedOrigins: [String: [String: CityVehicle]], endedJobs: [String: Set<String>],
                                completedPlots: Set<String>) {
        vehicles.settle(at: date, reduceMotion: reduceMotion)
        let slots = Set(scape.plots.map(\.id))
        for id in Set(seenJobIDsByPlot.keys).subtracting(slots) {
            seenJobIDsByPlot[id] = nil
            vehicles.removePlot(id)
        }
        reconcileDensity(scape: scape, slots: slots, date: date, hasReconciled: hasReconciled,
                         completedPlots: reduceMotion ? [] : completedPlots)
        for plot in scape.plots {
            let id = plot.id
            let current = Set(plot.node.jobs.lazy.filter(CityVehicleSystem.occupiesCurb).map(\.id))
            let previous = seenJobIDsByPlot[id] ?? []
            seenJobIDsByPlot[id] = current
            vehicles.reconcile(plot: plot, scape: scape, previous: previous, current: current,
                               queuedOrigins: queuedOrigins[id] ?? [:], endedJobs: endedJobs[id] ?? [],
                               date: date, animate: hasReconciled && !reduceMotion)
        }
    }

    private func apply(_ events: [ClusterWorldEvent], scape: CityScape, date: Date) {
        let slots = Set(scape.plots.lazy.filter { $0.mode != .unknown }.map(\.id))
        func live(_ times: [String: Date], duration: TimeInterval) -> [String: Date] {
            times.filter { slots.contains($0.key) && date.timeIntervalSince($0.value) < duration }
        }
        var celebrations = live(celebrationsByPlot, duration: 3.5)
        var puffs = live(gentlePuffsByPlot, duration: Self.exitPuffDuration)
        var sighs = live(hazardSighsByPlot, duration: Self.exitPuffDuration)
        var arrivals = live(arrivalsByPlot, duration: Self.arrivalDuration)
        var rings = statusRingsByPlot.filter {
            slots.contains($0.key) && date.timeIntervalSince($0.value.start) < Self.statusRingDuration
        }
        let pulses = live(plotPulseByPlot, duration: Self.plotPulseDuration)
        let leaves = leafBursts.filter { date.timeIntervalSince($0.start) < Self.leafBurstDuration }
        let honks = carHonks.filter { date.timeIntervalSince($0.value) < Self.carHonkDuration }
        if let kaijuRoarUntil, date >= kaijuRoarUntil { self.kaijuRoarUntil = nil }
        if let titanWinkUntil, date >= titanWinkUntil { self.titanWinkUntil = nil }

        if !events.isEmpty {
            let pending = events.suffix(Self.recentEventCapacity)
            let overflow = recentEvents.count + pending.count - Self.recentEventCapacity
            if overflow > 0 { recentEvents.removeFirst(overflow) }
            recentEvents.append(contentsOf: pending.lazy.map { StampedWorldEvent(event: $0, date: date) })
            eventSerial += events.count
            for event in events {
                switch event {
                case .jobStarted, .jobCompleted, .jobFailedOrCancelled, .nodeStateChanged, .leaseExpiring, .jobQueued:
                    mythicEvents.append(StampedWorldEvent(event: event, date: date))
                case .nodeThermalHot, .weatherTierChanged:
                    break
                }
            }
            if mythicEvents.count > Self.mythicEventCapacity {
                mythicEvents.removeFirst(mythicEvents.count - Self.mythicEventCapacity)
            }
        }
        for event in events {
            switch event {
            case let .jobStarted(_, ids, _, _):
                for id in ids where slots.contains(id) { arrivals[id] = date }
            case let .jobCompleted(_, ids, _, _, celebrate):
                for id in ids where slots.contains(id) {
                    if celebrate { celebrations[id] = date } else { puffs[id] = date }
                }
            case let .jobFailedOrCancelled(_, ids, _):
                for id in ids where slots.contains(id) { sighs[id] = date }
            case let .nodeStateChanged(id, from, to, _):
                if slots.contains(id), event.isRecovery || (from != .drain && to == .drain) {
                    rings[id] = StatusRing(start: date, drained: to == .drain)
                }
            default:
                break
            }
        }
        if celebrationsByPlot != celebrations { celebrationsByPlot = celebrations }
        if gentlePuffsByPlot != puffs { gentlePuffsByPlot = puffs }
        if hazardSighsByPlot != sighs { hazardSighsByPlot = sighs }
        if arrivalsByPlot != arrivals { arrivalsByPlot = arrivals }
        if statusRingsByPlot != rings { statusRingsByPlot = rings }
        if plotPulseByPlot != pulses { plotPulseByPlot = pulses }
        if leafBursts != leaves { leafBursts = leaves }
        if carHonks != honks { carHonks = honks }
    }

    private func pruneRecentEvents(at date: Date) {
        if let oldest = mythicEvents.first, date.timeIntervalSince(oldest.date) > CityMythicSignals.memory {
            mythicEvents.removeAll { date.timeIntervalSince($0.date) > CityMythicSignals.memory }
        }
        guard let oldest = recentEvents.first, date.timeIntervalSince(oldest.date) > Self.recentEventLifetime else { return }
        recentEvents.removeAll { date.timeIntervalSince($0.date) > Self.recentEventLifetime }
    }

    // MARK: - Titan wake

    /// CPU allocation drives the pose, with GPU activity lending extra energy.
    private(set) var titanWakeTarget: Double = 0
    @ObservationIgnored private var titanLoad: Double = 0
    @ObservationIgnored private var titanReason = "Resting over the Works Quarter"
    @ObservationIgnored private var titanWakeFrom: Double = 0
    @ObservationIgnored private var titanWakeStart: Date = .distantPast
    static let titanWakeEase: TimeInterval = 1.6

    /// Displayed wake at `date`: a smoothstep ease from the value captured
    /// when the target last changed, so allocation flips read as stirring.
    func titanWake(at date: Date) -> Double {
        let progress = min(1, max(0, date.timeIntervalSince(titanWakeStart) / Self.titanWakeEase))
        let eased = progress * progress * (3 - 2 * progress)
        return titanWakeFrom + (titanWakeTarget - titanWakeFrom) * eased
    }

    static func titanWakeTarget(cpuFraction: Double?, gpuFraction: Double) -> Double {
        let gpu = min(1, max(0, gpuFraction))
        guard let cpuFraction else {
            // With no CPU capacity feed, use known GPU activity only.
            let fallback = max(0, (gpu - 0.5) * 2)
            return fallback * fallback * (3 - 2 * fallback)
        }
        let cpu = min(1, max(0, cpuFraction))
        guard cpu > 0.15 else { return 0 }
        if cpu <= 0.45 {
            let stir = (cpu - 0.15) / 0.30
            return 0.5 * (stir + gpu * 0.18 * stir * (1 - stir))
        }
        let rise = (cpu - 0.45) / 0.55
        return 0.5 + 0.5 * (rise + gpu * 0.18 * rise * (1 - rise))
    }

    private func reconcileTitan(snapshot: ClusterSnapshot, scape: CityScape, date: Date) {
        let gpu = vitals.allocationFraction
        let totals = snapshot.cpuCoreTotals.flatMap { $0.total > 0 ? $0 : nil }
        let cpu = totals.map { min(1, max(0, Double($0.allocated) / Double($0.total))) }
        titanLoad = cpu.map { $0 + (1 - $0) * gpu * 0.15 } ?? gpu
        titanReason = totals.map { "Guarding \($0.allocated)/\($0.total) CPU cores" }
            ?? (gpu > 0.5 ? "Watching the GPU district" : "Resting over the Works Quarter")
        var busiest: (point: CGPoint, fraction: Double, cores: Int)?
        for plot in scape.plots where plot.isCivic {
            guard let cpu = plot.node.cpu, let fraction = CivicActivity.fraction(for: cpu), fraction > 0 else { continue }
            let cores = cpu.allocated ?? 0
            if busiest == nil || fraction > busiest!.fraction || (fraction == busiest!.fraction && cores > busiest!.cores) {
                busiest = (CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2), fraction, cores)
            }
        }
        titanWatchPoint = busiest?.point
        let target = Self.titanWakeTarget(cpuFraction: cpu, gpuFraction: gpu)
        guard target != titanWakeTarget else { return }
        titanWakeFrom = titanWake(at: date)
        titanWakeTarget = target
        titanWakeStart = date
    }

    /// Advances per-plot density toward job-derived targets. First reconcile
    /// adopts targets silently; later rises start a construction animation
    /// that the settled base picks up once the transition expires, and drops
    /// (job finished or vanished) settle immediately - the city calmly thins
    /// out rather than playing a demolition. A completed job on a mature
    /// plot instead starts a 45 s era wind-down that holds the old era and
    /// stage and steps them down.
    private func reconcileDensity(scape: CityScape, slots: Set<String>, date: Date, hasReconciled: Bool,
                                  completedPlots: Set<String>) {
        var stages = settledStages.filter { slots.contains($0.key) }
        var transitions = densityTransitions.filter { slots.contains($0.key) }
        var eras: [String: CityRuntimeEra] = [:]
        eras.reserveCapacity(scape.plots.count)
        var windDowns = windDownByPlot.filter {
            slots.contains($0.key) && date.timeIntervalSince($0.value.start) < Self.eraWindDownDuration
        }
        for plot in scape.plots {
            let plotID = plot.id
            let era = CityRuntimeEra(node: plot.node)
            eras[plotID] = era
            guard hasReconciled else { continue }
            let previous = settledEras[plotID] ?? .idle
            let shown = windDowns[plotID]?.era(at: date, target: previous) ?? previous
            if completedPlots.contains(plotID), shown >= .campus, era < shown {
                let stage = transitions[plotID].map {
                    date.timeIntervalSince($0.start) >= Self.densityTransitionDuration ? $0.toStage : $0.fromStage
                } ?? stages[plotID] ?? 0
                let heldStage = windDowns[plotID]?.stage(at: date) ?? 0
                windDowns[plotID] = EraWindDown(fromEra: shown, fromStage: max(stage, heldStage), start: date)
            } else if let windDown = windDowns[plotID], era >= windDown.era(at: date, target: era), era > .idle {
                // New work outgrew the fading era: the plot is live again.
                windDowns[plotID] = nil
            }
        }
        if settledEras != eras { settledEras = eras }
        if windDownByPlot != windDowns { windDownByPlot = windDowns }
        for plot in scape.plots where !plot.isCivic {
            let plotID = plot.id
            let target = CityDensity.stage(for: plot.node)
            guard hasReconciled else {
                stages[plotID] = target
                continue
            }
            if let transition = transitions[plotID] {
                if date.timeIntervalSince(transition.start) >= Self.densityTransitionDuration {
                    stages[plotID] = transition.toStage
                    transitions[plotID] = nil
                } else if target < transition.toStage {
                    // Target fell mid-rise: cancel and settle down at once.
                    transitions[plotID] = nil
                    stages[plotID] = target
                    continue
                } else if target > transition.toStage {
                    transitions[plotID] = DensityTransition(
                        fromStage: transition.fromStage,
                        toStage: target,
                        start: transition.start
                    )
                    continue
                } else {
                    continue
                }
            }
            let settled = stages[plotID] ?? 0
            if target > settled {
                transitions[plotID] = DensityTransition(fromStage: settled, toStage: target, start: date)
            } else if target < settled {
                stages[plotID] = target
            } else if stages[plotID] == nil {
                stages[plotID] = target
            }
        }
        if settledStages != stages { settledStages = stages }
        if densityTransitions != transitions { densityTransitions = transitions }
    }

    /// Settled stages with any expired transitions folded in at `date`, so
    /// per-frame consumers see the finished stage even between reconciles.
    func effectiveStages(at date: Date) -> [String: Int] {
        guard !densityTransitions.isEmpty || !windDownByPlot.isEmpty else { return settledStages }
        var stages = settledStages
        for (plotID, transition) in densityTransitions
        where date.timeIntervalSince(transition.start) >= Self.densityTransitionDuration {
            stages[plotID] = transition.toStage
        }
        for (plotID, windDown) in windDownByPlot where stages[plotID] != nil {
            stages[plotID] = max(stages[plotID] ?? 0, windDown.stage(at: date))
        }
        return stages
    }

    /// Visible runtime era per plot at `date`, with wind-downs stepping down.
    func effectiveEras(at date: Date) -> [String: CityRuntimeEra] {
        guard !windDownByPlot.isEmpty else { return settledEras }
        var eras = settledEras
        for (plotID, windDown) in windDownByPlot {
            eras[plotID] = windDown.era(at: date, target: settledEras[plotID] ?? .idle)
        }
        return eras
    }

    /// Courtyard festival string-light strength per plot at `date`: full on
    /// citadel plots, fading to zero across a citadel's wind-down.
    func festivalLights(at date: Date) -> [String: Double] {
        var lights: [String: Double] = [:]
        for (plotID, era) in settledEras where era == .citadel { lights[plotID] = 1 }
        for (plotID, windDown) in windDownByPlot where windDown.fromEra == .citadel && lights[plotID] == nil {
            let fade = 1 - windDown.progress(at: date)
            if fade > 0 { lights[plotID] = fade }
        }
        return lights
    }

    /// Transitions still animating at `date`.
    func activeDensityTransitions(at date: Date) -> [String: DensityTransition] {
        densityTransitions.filter { date.timeIntervalSince($0.value.start) < Self.densityTransitionDuration }
    }

    private func consumeCreatureEvents(scape: CityScape, at date: Date) {
        let count = eventSerial - lastCreatureEventSerial
        guard count > 0 else { return }
        lastCreatureEventSerial = eventSerial
        var inspection: (value: CityWhimsy.UFOInvestigation, priority: Int)?
        for stamped in recentEvents.suffix(count) {
            guard stamped.date <= date else { continue }
            func inspect(_ id: String?, tint: CityWhimsy.UFOBeamTint, reason: String, priority: Int) {
                let plot = id.flatMap { id in scape.plots.first { $0.id == id } }
                let target = plot.map { CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.d / 2) }
                    ?? vitals.busiestAnchor ?? CityVehicleSystem.queueHead
                let label = plot.map { "\(reason) · \($0.node.name)" } ?? reason
                if let previous = inspection, previous.value.start == stamped.date, previous.priority >= priority { return }
                inspection = (.init(start: stamped.date, target: target, tint: tint, reasonText: label), priority)
            }
            switch stamped.event {
            case let .jobStarted(job, plots, _, own):
                inspect(plots.first, tint: own ? .marigold : .cyan,
                        reason: own ? "Scanning your job" : "Scanning a new job", priority: 0)
                let gpuCount = job.requestedGPUCount ?? scape.plots.lazy.filter {
                    !$0.isCivic && plots.contains($0.id) && ($0.mode == .lit || $0.mode == .half)
                }.prefix(2).count
                if gpuCount >= 2 {
                    saluteKaiju(at: stamped.date, reason: "Saluting job \(job.id)")
                }
            case let .jobCompleted(job, _, _, own, _) where own:
                saluteKaiju(at: stamped.date, reason: "Saluting your completed job · \(job.id)")
            case let .leaseExpiring(_, plot, _):
                inspect(plot, tint: .amber, reason: "Scanning expiring lease", priority: 2)
            case let .nodeStateChanged(plot, from, _, _) where stamped.event.isDrain && from != .drain:
                inspect(plot, tint: .coral, reason: "Scanning drained node", priority: 1)
            case .weatherTierChanged(_, .storm):
                saluteKaiju(at: stamped.date, reason: "Answering the storm")
            default:
                break
            }
        }
        if let inspection { ufoInvestigation = inspection.value }
    }

    private func kaijuPose(staticPaths: CitySceneStaticPaths, mood: ClusterMood, lure: CityWhimsy.KaijuLure?,
                           changedAt: Date, at date: Date, reduceMotion: Bool, flash: Double) -> CityWhimsy.KaijuPose {
        let habitat: CityWhimsy.KaijuHabitat
        if let cached = kaijuHabitat, cached.id == staticPaths.agentLayoutID {
            habitat = cached.model
        } else {
            habitat = .init(bounds: staticPaths.groundWorldBounds, occupancy: staticPaths.occupancy)
            kaijuHabitat = (staticPaths.agentLayoutID, habitat)
            kaijuTravel = nil
        }
        let length = habitat.corridor.length
        let patrol = lure != nil || mood.load >= 0.35
        let anchor = lure?.anchor
        func sampleTravel(from: CGFloat, to: CGFloat, start: Date, at time: Date) -> CGFloat {
            guard from != to, !reduceMotion else { return to }
            let duration = max(1, abs(to - from) / 4)
            let t = min(1, max(0, time.timeIntervalSince(start) / duration))
            return from + (to - from) * t * t * (3 - 2 * t)
        }
        let distance: CGFloat
        if let route = kaijuTravel, route.anchor == anchor, route.patrolling == patrol {
            distance = sampleTravel(from: route.from, to: route.to, start: route.start, at: date)
        } else {
            let target = anchor.map { habitat.distance(nearest: $0) }
                ?? (patrol ? length * 0.65 : min(length / 2, 5))
            let start = max(kaijuTravel?.start ?? changedAt, changedAt)
            let from = kaijuTravel.map { sampleTravel(from: $0.from, to: $0.to, start: $0.start, at: start) } ?? target
            kaijuTravel = (anchor, patrol, from, target, start)
            distance = sampleTravel(from: from, to: target, start: start, at: date)
        }
        return CityWhimsy.kaijuRoamer(date: date, reduceMotion: reduceMotion, habitat: habitat,
                                     patrolAnchor: patrol ? distance : nil, load: mood.load,
                                     charge: lure?.dorsalCharge ?? mood.load,
                                     patrolReason: lure?.reasonText, salute: kaijuSalute, flash: flash,
                                     travelCenter: distance)
    }

    private func rippleKaijuRoar(_ kaiju: CityWhimsy.KaijuPose, agents: CityAgentSystem,
                                 scape: CityScape, staticPaths: CitySceneStaticPaths, at date: Date) {
        guard kaiju.state == .roarSalute, let start = kaijuSalute?.start, lastKaijuRipple != start else { return }
        lastKaijuRipple = start
        agents.react(near: CGPoint(x: kaiju.x, y: kaiju.y), radius: 32, kind: .cheer, at: date)
        var shaken = 0
        func shake(_ tree: Tree, z: CGFloat) {
            guard shaken < 5, hypot(tree.x - kaiju.x, tree.y - kaiju.y) < 28 else { return }
            triggerLeafBurst(x: tree.x, y: tree.y, z: z + CityVoxelTree.model(for: tree).height(tree) * 0.7,
                             bloomingCherry: CityRenderer.treeSpecies(for: tree).blooming, at: date)
            shaken += 1
        }
        for tree in staticPaths.forest where shaken < 5 { shake(tree, z: 0) }
        shake(staticPaths.giantTree, z: 0)
        if shaken < 5 {
            for plot in scape.plots where !plot.isCivic {
                for tree in plot.trees where tree.revealStage == 0 { shake(tree, z: CityWhimsy.plotSlabHeight) }
                if shaken == 5 { break }
            }
        }
    }

    func frame(scape: CityScape, staticPaths: CitySceneStaticPaths, date: Date,
               band: ZoomBand, reduceMotion: Bool, construction: [String: DensityTransition] = [:],
               moodOverride: ClusterMood? = nil, lightningFlashOverride: Double? = nil,
               sample: CityPalette.Sample? = nil, fantasyShowcase: CityFantasyShowcase? = nil) -> CityFrameState {
        pruneRecentEvents(at: date)
        let mood = moodOverride ?? self.mood
        let paletteSample = sample ?? CityPalette.frame(date: date, demo: false).sample
        let policy = CityWorldPolicy(sample: paletteSample,
                                     weatherTier: mood.tier, storm: mood.tier == .storm, wind: mood.wind)
        let bounds = staticPaths.groundWorldBounds
        let flash = reduceMotion ? 0 : lightningFlashOverride ?? CityWeatherFX.lightningFlash(
            time: date.timeIntervalSinceReferenceDate, tier: mood.tier, reduceMotion: false
        )
        let lure = moodOverride == nil ? kaijuLure : CityWhimsy.KaijuLure.hottest(in: scape, mood: mood, vitals: vitals)
        var kaiju = kaijuPose(staticPaths: staticPaths, mood: mood, lure: lure,
                              changedAt: moodOverride == nil ? observationDate ?? date : date,
                              at: date, reduceMotion: reduceMotion, flash: flash)
        var mission = ufoMission
        mission.scanSite = vitals.busiestPlotID.flatMap { mood.nodesByPlotID[$0]?.nodeName }
        if let requested = ufoInvestigationRequestedAt, requested <= date, requested != lastUFOClick {
            lastUFOClick = requested
            if date.timeIntervalSince(requested) < CityWhimsy.UFOInvestigation.duration,
               ufoInvestigation.map({ $0.start <= requested }) ?? true {
                let target = vitals.busiestAnchor ?? CityWhimsy.ufoEvent(
                    date: requested, reduceMotion: reduceMotion, bounds: bounds, mission: mission,
                    investigation: ufoInvestigation
                ).worldCenter
                ufoInvestigation = .init(start: requested, target: target,
                                         tint: .cyan, reasonText: "Investigating a visitor signal")
            }
        }
        var ufo = CityWhimsy.ufoEvent(date: date, reduceMotion: reduceMotion, bounds: bounds, mission: mission,
                                     investigation: ufoInvestigation)
        let wake = reduceMotion ? titanWakeTarget : titanWake(at: date)
        let balloon = CityWhimsy.balloon(date: date, reduceMotion: reduceMotion, celebration: mood.load,
                                         wind: mood.wind, burnerSince: balloonBurnerStartedAt)
        let agents = agentSystem(scape: scape, staticPaths: staticPaths)
        let riverTempo = 1 + 1.2 * vitals.allocationFraction
        let ferry = vehicles.sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo)
        let telemetry = previousObservation?.telemetry ?? .empty
        let signals = mythicSignals(scape: scape, date: date, mood: mood)
        let fantasyLayout = fantasyLayout(scape: scape, staticPaths: staticPaths, haunted: signals.hauntedPlotIDs)
        let fantasy = CityFantasyDirector.frame(
            layout: fantasyLayout, date: date, dayFraction: paletteSample.t, policy: policy, signals: signals,
            showcase: fantasyShowcase, reduceMotion: reduceMotion, patrol: ufo,
            patrolBusy: ufoInvestigation.map {
                date >= $0.start && date.timeIntervalSince($0.start) < CityWhimsy.UFOInvestigation.duration
            } ?? false,
            kaiju: kaiju,
            ferry: ferry.worldPosition
        )
        if let visit = fantasy.alien { ufo = visit.ufo }
        let riverEffect = riverAvoidance.sample(fantasy.cthulhu, at: date, reduceMotion: reduceMotion)
        let ufoNotice = CityUFOGroundNotice(ufo: ufo)
        let vehicleFrame = vehicles.frame(scape: scape, placement: staticPaths.placement, date: date,
                                          reduceMotion: reduceMotion, drawsQueue: band != .province,
                                          drawsCommute: band != .province, riverTempo: riverTempo,
                                          walkers: agents.frames.map { CGPoint(x: $0.x, y: $0.y) },
                                          ufoNotice: ufoNotice, ferry: CityVehicleSystem.divertFerry(ferry, around: riverEffect))
        let celebrations = plotPulseByPlot.isEmpty ? celebrationsByPlot
            : celebrationsByPlot.merging(plotPulseByPlot) { max($0, $1) }
        var hazards = CityPedestrianHazards()
        if let cthulhu = fantasy.cthulhu, cthulhu.stage == .risen { hazards.river = cthulhu.site }
        if let king = fantasy.yellowKing {
            let center = CGPoint(x: king.x, y: king.y)
            hazards.king = .init(center: center, radius: 6 + 2 * CGFloat(king.intensity))
            for plot in scape.plots where !plot.isCivic && mood.drainedPlotIDs.contains(plot.id) {
                let rect = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
                if rect.insetBy(dx: -20, dy: -20).contains(center) {
                    hazards.blight.append(rect.insetBy(dx: -2, dy: -2))
                }
            }
        }
        agents.advance(to: date, drivers: CityAgentDrivers(
            pedestrianUmbrellas: policy.pedestrianUmbrellas, pedestrianHurryFactor: policy.pedestrianHurryFactor,
            pendingGPU: vitals.pendingJobs, pendingCPU: cpuPending.count,
            ownJobPlotIDs: moodOverride?.ownJobPlotIDs ?? agentOwnRunningPlots, activePlotIDs: mood.activePlotIDs,
            drainedPlotIDs: mood.drainedPlotIDs, hoistPlotIDs: construction.keys.sorted(),
            civicPlotIDs: civicPlotIDs, celebrations: celebrations, arrivals: arrivalsByPlot,
            hotPlotIDs: moodOverride?.hotPlotIDs ?? agentHotPlotIDs, ownJobIDsByPlot: agentOwnJobIDs,
            pendingJobs: agentPendingJobs, ownQueuedJob: agentOwnQueuedJob,
            events: recentEvents, eventSerial: eventSerial,
            recentDropoffs: vehicleFrame.recentDropoffs, reduceMotion: reduceMotion,
            runningJobs: scape.runningJobs.count
        ), hazards: hazards, ufoNotice: ufoNotice)
        rippleKaijuRoar(kaiju, agents: agents, scape: scape, staticPaths: staticPaths, at: date)
        kaiju.skyBeam = fantasy.kaiju.skyBeam
        kaiju.dorsalCharge = max(kaiju.dorsalCharge, fantasy.kaiju.charge)
        kaiju.glance = fantasy.kaiju.glance
        // A heat patrol or salute already names its live cause; the sky-beam
        // text explains an otherwise idle or flinching kaiju.
        if let reason = fantasy.kaiju.reasonText, kaiju.state == .meadowLounge || kaiju.state == .stormFlinch {
            kaiju.reasonText = reason
        }
        for threat in fantasy.startle where threat != hazards.king?.center {
            agents.startle(awayFrom: threat, radius: 4.5, reason: fantasy.startleReason, at: date)
        }
        if let site = fantasy.studySite, !fantasyLayout.studySpots.isEmpty {
            agents.gather(at: site, spots: fantasyLayout.studySpots, radius: 170,
                          reason: "Studying the meteor crater", at: date)
        }
        let lastFirework = celebrationsByPlot.values.max()
        let birdScatterAt = kaijuSalute.map { max($0.start, lastFirework ?? $0.start) } ?? lastFirework
        let travel = moodOverride == nil ? cloudTravel(at: date)
            : date.timeIntervalSinceReferenceDate * CityWeatherFX.cloudDriftSpeed(wind: mood.wind)
        return CityFrameState(
            vitals: vitals, mood: mood, policy: policy, cloudTravel: reduceMotion ? 0 : travel,
            identity: moodInputs?.identity ?? ClusterIdentity(),
            telemetry: telemetry,
            agents: agents.frames,
            vehicles: vehicleFrame, campground: campground, campfireStokes: campfireStokes, ferryHorn: ferryHorn,
            cpuPending: cpuPending, construction: construction, corgiLeapingPlotIDs: agents.corgiLeapingPlotIDs(at: date),
            titanWake: wake, titanLoad: titanLoad,
            titanReasonText: fantasy.golem.ward > 0 ? fantasy.golem.reasonText ?? titanReason : titanReason,
            titanWatchPoint: titanWatchPoint,
            kaiju: kaiju, ufo: ufo, balloon: balloon, birdScatterAt: birdScatterAt,
            titanWinkUntil: titanWinkUntil,
            celebrationsByPlot: celebrationsByPlot, gentlePuffsByPlot: gentlePuffsByPlot, hazardSighsByPlot: hazardSighsByPlot,
            recentEvents: recentEvents, eventSerial: eventSerial,
            arrivalsByPlot: arrivalsByPlot, statusRingsByPlot: statusRingsByPlot,
            plotPulseByPlot: plotPulseByPlot, leafBursts: leafBursts, carHonks: carHonks,
            lightningFlashOverride: lightningFlashOverride,
            runtimeEras: effectiveEras(at: date),
            festivalLights: festivalLights(at: date),
            fantasy: fantasy,
            riverAvoidance: riverEffect
        )
    }

    /// The live cluster facts the fantasy vignettes (and backdrop shooting
    /// stars) answer to at `date`.
    func mythicSignals(scape: CityScape, date: Date, mood override: ClusterMood? = nil) -> CityMythicSignals {
        let telemetry = previousObservation?.telemetry ?? .empty
        return CityMythicSignals.make(
            scape: scape, mood: override ?? mood, vitals: vitals, identity: moodInputs?.identity ?? ClusterIdentity(),
            telemetryStale: telemetry.freshness(at: date) == .stale, events: mythicEvents, date: date
        )
    }

    private var ufoMission: CityWhimsy.UFOMission {
        var mission = CityWhimsy.UFOMission()
        mission.scanTarget = vitals.busiestAnchor
        mission.scanIntensity = vitals.busiestJobPressure
        if vitals.pendingJobs > 0 {
            mission.queueTarget = CityVehicleSystem.queueHead
            mission.queueDepth = vitals.pendingJobs
        }
        return mission
    }
}

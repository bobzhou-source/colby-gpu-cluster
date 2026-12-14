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

    nonisolated static let densityTransitionDuration: TimeInterval = 1.15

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
    @ObservationIgnored private var kaijuSalute: CityWorldDirector.KaijuSalute?
    @ObservationIgnored private var lastKaijuRipple: Date?
    @ObservationIgnored private var lastCreatureEventSerial = 0
    @ObservationIgnored private var kaijuLayoutID: UUID?
    @ObservationIgnored private var kaijuLure: CityWorldDirector.KaijuLure?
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
    @ObservationIgnored private var previousAllocations: AllocationLedger?
    @ObservationIgnored private var stallEvidence = CityStallEvidence()
    @ObservationIgnored private var siteLedger: SiteLifecycleLedger
    @ObservationIgnored private(set) var sites: [String: SiteLifecycle] = [:]
    @ObservationIgnored private var roadStages: [String: AbandonmentStage] = [:]
    @ObservationIgnored private var roadStageRevision = 0
    @ObservationIgnored private var roadCache: (layout: UUID, revision: Int,
                                                stages: [AbandonmentStage], condition: CityRoadCondition?)?
    @ObservationIgnored private(set) var crewLedger = CrewLedger()
    @ObservationIgnored private var plansByPlot: [String: [BuildingPlan]] = [:]
    @ObservationIgnored private var buildingPlans: [BuildingID: BuildingPlan] = [:]
    @ObservationIgnored private var planStages: [String: Int] = [:]
    @ObservationIgnored private var crewTelemetryFreshness: GPUTelemetryFreshness?
    private struct PlanInput: Equatable {
        let bounds: CGRect
        let buildings: [BuildingSpec]
        let district: CityDistrict
        let civic: CivicArchetype?
        let observatory: Bool
        let clocktower: Bool
        let state: CalmCityStyle.BuildingState
        let worksite: Bool
        let stage: Int
        let ruin: RuinTier?
        let reclaimed: Bool

        init(_ plot: CityPlot, stage: Int, ruin: RuinTier?, reclaimed: Bool) {
            bounds = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            buildings = plot.buildings
            district = CityAtlasLayout.kind(for: plot.node)
            civic = plot.isCivic ? plot.civicArchetype : nil
            observatory = plot.isOODCivic
            clocktower = plot.isDebugCivic
            state = CalmCityStyle.buildingState(for: plot)
            worksite = plot.node.jobs.contains { $0.state == "CONFIGURING" || $0.state == "STARTING" }
            self.stage = stage
            self.ruin = ruin
            self.reclaimed = reclaimed
        }
    }
    @ObservationIgnored private var planInputs: [String: PlanInput] = [:]
    @ObservationIgnored private var reclaimedPlots = Set<String>()
    @ObservationIgnored private var festivalPlots: [String: Double] = [:]
    @ObservationIgnored private var dependencies = Set<String>()
    @ObservationIgnored private var sitePoses: [String: SitePose] = [:]
    @ObservationIgnored private var observedSignals = CityMythicSignals()
    @ObservationIgnored private var cafePlots = Set<String>()
    @ObservationIgnored private var activityPlots: [CityPlot] = []
    @ObservationIgnored private var crewPending: [PendingJob] = []
    @ObservationIgnored private var clusterID: String?

    init(defaults: UserDefaults? = nil, durations: SiteLifecycle.Durations = .standard) {
        siteLedger = SiteLifecycleLedger(defaults: defaults, durations: durations)
    }

    func interruptObservations() {
        siteLedger.interrupt()
        stallEvidence = CityStallEvidence()
        telemetryCache = nil
    }
    @ObservationIgnored private var telemetryCache: (freshness: GPUTelemetryFreshness, directives: CityTelemetryDirectives)?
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
    @ObservationIgnored private var agentCache: (key: UUID, closures: UUID, system: CityAgentSystem)?

    func roadCondition(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityRoadCondition? {
        let layout = staticPaths.agentLayoutID
        if let roadCache, roadCache.layout == layout, roadCache.revision == roadStageRevision { return roadCache.condition }
        let frontages = staticPaths.roadFrontages
        let stages = roadStages.isEmpty ? [] : frontages.stages(roadStages)
        let lamps = roadStages.isEmpty ? [:] : frontages.lampStages(roadStages, roads: stages)
        let previous = roadCache.flatMap { $0.layout == layout ? $0 : nil }
        let sameLamps = (previous?.condition?.lamps ?? [:]) == lamps
        let condition = previous?.stages == stages && sameLamps ? previous?.condition
            : staticPaths.roadCondition(scape: scape, stages: stages, lamps: lamps, reusing: previous?.condition?.closures)
        roadCache = (layout, roadStageRevision, stages, condition)
        return condition
    }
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
    nonisolated static func makeAgentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths,
                                           closures: CityRoadClosures = .empty) -> CityAgentSystem {
        let graph = CityNavGraph(
            scape: scape,
            occupancy: staticPaths.occupancy,
            groundBounds: staticPaths.groundWorldBounds,
            campgrounds: staticPaths.campgrounds, roadClosures: closures
        )
        return CityAgentSystem(scape: scape, graph: graph, placement: staticPaths.placement,
                               campgrounds: staticPaths.campgrounds.map(\.center))
    }

    /// Installs a crowd built off the main actor so the next `agentSystem`
    /// lookup is a cache hit.
    func installAgentSystem(_ system: CityAgentSystem, for staticPaths: CitySceneStaticPaths) {
        agentCache = (staticPaths.agentLayoutID, CityRoadClosures.empty.id, system)
    }

    /// The crowd is retained until the plot arrangement or the set of
    /// dissolved streets changes. The live scene prebuilds new layouts.
    func agentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityAgentSystem {
        let key = staticPaths.agentLayoutID
        let closures = roadCondition(scape: scape, staticPaths: staticPaths)?.closures ?? .empty
        if let agentCache, agentCache.key == key, agentCache.closures == closures.id {
            return agentCache.system
        }
        let system = Self.makeAgentSystem(scape: scape, staticPaths: staticPaths, closures: closures)
        agentCache = (key, closures.id, system)
        fantasyCache = nil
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
        kaijuRoarUntil = date.addingTimeInterval(CityWorldDirector.KaijuSalute.duration)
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

    func telemetryDirectives(scape: CityScape, telemetry: GPUTelemetrySnapshot, date: Date) -> CityTelemetryDirectives {
        let freshness = telemetry.freshness(at: date)
        if let cached = telemetryCache, cached.freshness == freshness,
           cached.directives.nextLeaseExpiry.map({ date < $0 }) != false {
            return cached.directives
        }
        let directives = CityTelemetryDirectives.make(
            scape: scape, mood: mood, telemetry: telemetry, date: date, observation: previousObservation,
            identity: moodInputs?.identity ?? ClusterIdentity(), stalledPlotIDs: stallEvidence.stalledPlotIDs
        )
        telemetryCache = (freshness, directives)
        return directives
    }

    /// Standalone render harnesses can synthesize an observation from their scape.
    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool,
                   identity: ClusterIdentity = ClusterIdentity(), telemetry: GPUTelemetrySnapshot = .empty,
                   pending: [PendingJob] = [], cpuPending: [PendingJob] = []) {
        var snapshot = ClusterSnapshot(generatedAt: date, nodes: [], pending: pending, cpuPending: cpuPending)
        var seen = Set<String>()
        for block in scape.blocks where seen.insert(block.node.name).inserted {
            if block.node.kind == .cpu { snapshot.cpuNodes.append(block.node) } else { snapshot.nodes.append(block.node) }
        }
        reconcile(scape: scape, date: date, reduceMotion: reduceMotion, identity: identity,
                  observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
    }

    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool,
                   identity: ClusterIdentity = ClusterIdentity(), observation next: WorldObservation,
                   clusterID: String = "fixture") {
        if let current = self.clusterID, current != clusterID {
            interruptObservations()
            previousObservation = nil
            previousAllocations = nil
            seenJobIDsByPlot.removeAll()
            vehicles = CityVehicleSystem()
            crewLedger = CrewLedger()
            recentEvents.removeAll()
            mythicEvents.removeAll()
            agentCache = nil
            kaijuTravel = nil
            windDownByPlot = [:]
            densityTransitions = [:]
            celebrationsByPlot = [:]
            arrivalsByPlot = [:]
            statusRingsByPlot = [:]
        }
        self.clusterID = clusterID
        pruneRecentEvents(at: date)
        let previous = previousObservation
        sites = siteLedger.reconcile(scape: scape, observation: next, clusterID: clusterID, date: date)
        let stages = sites.compactMapValues { site -> AbandonmentStage? in
            let stage = CityRoadFrontages.stage(site)
            return stage == .maintained ? nil : stage
        }
        if stages != roadStages {
            roadStages = stages
            roadStageRevision &+= 1
        }
        let reclaimed = Set(sites.compactMap { $0.value.abandonment.removesBuildings ? $0.key : nil })
        let inventoryChanged = reclaimed != reclaimedPlots
        reclaimedPlots = reclaimed
        let inputs = MoodInputs(identity: identity, fresh: next.telemetry.freshness(at: date) == .fresh)
        let leaseBoundaryReached = nextLeaseBoundary.map { $0 <= date } ?? false
        if let previous, moodInputs == inputs, !leaseBoundaryReached, !inventoryChanged, next.hasSameContent(as: previous) {
            if next.snapshot.generatedAt != previous.snapshot.generatedAt { previousObservation = next }
            return
        }

        telemetryCache = nil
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
            let pending = snapshot.gpuPending + snapshot.allCPUPending
            crewPending = pending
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
            reconcileTitan(snapshot: snapshot, scape: scape, date: date)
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
                kaijuLure = CityWorldDirector.KaijuLure.hottest(in: scape, mood: mood, vitals: vitals)
            }
        }
        stallEvidence.observe(scape: scape, mood: mood, telemetry: next.telemetry, date: date)
        let events = ClusterWorldEvent.diff(previous: previous, current: next, previousTier: previousTier,
                                            currentTier: mood.tier, identity: identity, at: date, previousAt: observationDate,
                                            previousAllocations: previousAllocations, currentAllocations: scape.allocations)
        previousAllocations = scape.allocations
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
            case let .jobFailedOrCancelled(job, plots, _), let .departedUnknown(job, plots):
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
        let identityChanged = moodInputs?.identity != identity
        moodInputs = inputs
        observedSignals = CityMythicSignals.make(scape: scape, mood: mood, vitals: vitals, identity: identity,
                                                 events: [], date: date)
        if nodesChanged || inventoryChanged {
            sitePoses = CanyonTerrain.sitePoses(plots: scape.plots, ruinTiers: observedSignals.ruinTiers, reclaimed: reclaimed)
        }
        if nodesChanged {
            cafePlots = Set(scape.plots.lazy.filter {
                ($0.mode == .lit || $0.mode == .half) && $0.shops.contains { $0.kind == .cafe }
            }.map(\.id))
        }
        let cues = telemetryDirectives(scape: scape, telemetry: next.telemetry, date: date)
        dependencies.removeAll(keepingCapacity: true)
        for cue in cues.queue.values where cue.kind == .dependency { dependencies.formUnion(cue.targetPlotIDs) }
        activityPlots = scape.plots.filter { plot in
            dependencies.contains(plot.id) || cues[plot.id]?.isStalled == true || densityTransitions[plot.id] != nil
                || settledEras[plot.id] == .kickoff || plot.node.jobs.contains { $0.state == "CONFIGURING" || $0.state == "STARTING" }
        }
        if nodesChanged || inventoryChanged {
            festivalPlots = settledEras.reduce(into: [:]) { lights, entry in
                if entry.value == .citadel && !reclaimedPlots.contains(entry.key) { lights[entry.key] = 1 }
            }
        }
        let freshness = next.telemetry.freshness(at: date)
        if nodesChanged || queuesChanged || identityChanged || inventoryChanged
            || previous?.telemetry != next.telemetry || crewTelemetryFreshness != freshness {
            reconcileRooms(scape: scape, stages: effectiveStages(at: date), rebuild: nodesChanged || inventoryChanged,
                           telemetry: cues)
            crewTelemetryFreshness = freshness
        }
    }

    /// Observations change worker demand; only construction and site changes
    /// replace the physical room topology.
    private func reconcileRooms(scape: CityScape, stages: [String: Int], rebuild: Bool,
                                telemetry: CityTelemetryDirectives) {
        if rebuild {
            let live = Set(scape.plots.map(\.id))
            for id in Set(planInputs.keys).subtracting(live) {
                planInputs[id] = nil
                for plan in plansByPlot.removeValue(forKey: id) ?? [] { buildingPlans[plan.id] = nil }
            }
        }
        if rebuild || planStages != stages {
            for plot in scape.plots where rebuild || planStages[plot.id] != stages[plot.id] {
                let input = PlanInput(plot, stage: stages[plot.id] ?? 0, ruin: observedSignals.ruinTiers[plot.id],
                                      reclaimed: reclaimedPlots.contains(plot.id))
                guard planInputs[plot.id] != input else { continue }
                planInputs[plot.id] = input
                for plan in plansByPlot[plot.id] ?? [] { buildingPlans.removeValue(forKey: plan.id) }
                let plans = input.reclaimed ? [] : BuildingPlan.plans(
                    for: plot, stage: input.stage, ruin: input.ruin, reusing: plansByPlot[plot.id] ?? [])
                plansByPlot[plot.id] = plans
                for plan in plans { buildingPlans[plan.id] = plan }
            }
        }
        planStages = stages
        crewLedger.reconcile(scape: scape, plans: plansByPlot, pending: crewPending,
                             identity: moodInputs?.identity ?? ClusterIdentity(), telemetry: telemetry)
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
            let current = Set(plot.node.jobs.lazy.filter {
                CityVehicleSystem.occupiesCurb($0) && scape.allocations.primaryPlotID(for: $0.id) == id
            }.map(\.id))
            let previous = seenJobIDsByPlot[id] ?? []
            seenJobIDsByPlot[id] = current
            vehicles.reconcile(plot: plot, previous: previous, current: current,
                               queuedOrigins: queuedOrigins[id] ?? [:], endedJobs: endedJobs[id] ?? [],
                               date: date, animate: hasReconciled && !reduceMotion)
        }
    }

    private func apply(_ events: [ClusterWorldEvent], scape: CityScape, date: Date) {
        let slots = Set(scape.plots.lazy.filter { $0.mode != .unknown }.map(\.id))
        func live(_ times: [String: Date], duration: TimeInterval) -> [String: Date] {
            times.filter { slots.contains($0.key) && date.timeIntervalSince($0.value) < duration }
        }
        var celebrations = live(celebrationsByPlot, duration: CityWorldDirector.panicDuration)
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
                case .nodeThermalHot, .weatherTierChanged, .departedUnknown, .leaseAcquired:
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
        let queuePressure = min(1, Double(cpuPending.count) / 8)
        if !cpuPending.isEmpty {
            titanReason += " · \(cpuPending.count) CPU jobs queued"
            titanLoad += (1 - titanLoad) * queuePressure
        }
        let base = Self.titanWakeTarget(cpuFraction: cpu, gpuFraction: gpu)
        let target = base + (1 - base) * queuePressure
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
        var lights = festivalPlots
        for (plotID, windDown) in windDownByPlot where windDown.fromEra == .citadel && lights[plotID] == nil
            && sites[plotID]?.abandonment.removesBuildings != true {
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
        for stamped in recentEvents.suffix(count) where stamped.date <= date {
            switch stamped.event {
            case let .jobStarted(job, plots, _, _):
                let gpuCount = job.requestedGPUCount ?? scape.plots.lazy.filter {
                    !$0.isCivic && plots.contains($0.id) && ($0.mode == .lit || $0.mode == .half)
                }.prefix(2).count
                if gpuCount >= 2 {
                    saluteKaiju(at: stamped.date, reason: "Saluting job \(job.id)")
                }
            case let .jobCompleted(job, _, _, own, _) where own:
                saluteKaiju(at: stamped.date, reason: "Saluting your completed job · \(job.id)")
            case .weatherTierChanged(_, .storm):
                saluteKaiju(at: stamped.date, reason: "Answering the storm")
            default:
                break
            }
        }
    }

    private func kaijuPose(staticPaths: CitySceneStaticPaths, mood: ClusterMood, lure: CityWorldDirector.KaijuLure?,
                           changedAt: Date, at date: Date, reduceMotion: Bool, flash: Double) -> CityWorldDirector.KaijuPose {
        let habitat = staticPaths.kaijuHabitat
        if kaijuLayoutID != staticPaths.agentLayoutID {
            kaijuLayoutID = staticPaths.agentLayoutID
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
        return CityWorldDirector.kaijuRoamer(date: date, reduceMotion: reduceMotion, habitat: habitat,
                                     patrolAnchor: patrol ? distance : nil, load: mood.load,
                                     charge: lure?.dorsalCharge ?? mood.load,
                                     patrolReason: lure?.reasonText, salute: kaijuSalute, flash: flash,
                                     travelCenter: distance)
    }

    private func rippleKaijuRoar(_ kaiju: CityWorldDirector.KaijuPose, agents: CityAgentSystem,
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
        for tree in staticPaths.forest where shaken < 5 { shake(tree, z: staticPaths.forestSurfaceZ(tree)) }
        if shaken < 5 {
            for plot in scape.plots where !plot.isCivic {
                for tree in plot.trees where tree.revealStage == 0 { shake(tree, z: CityWorldDirector.plotSlabHeight) }
                if shaken == 5 { break }
            }
        }
    }

    private func activityCitizens(scape: CityScape, placement: CityPlacementPlan, directives: CityWorldDirectives,
                                  policy: CityWorldPolicy, construction: [String: DensityTransition],
                                  stages: [String: Int], eras: [String: CityRuntimeEra], date: Date,
                                  reduceMotion: Bool) -> (citizens: [CityActivityCitizen], openCafes: Set<String>) {
        var result: [CityActivityCitizen] = []
        let openCafes = cafePlots
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        if let gate = scape.worksGate {
            for (slot, job) in cpuPending.prefix(placement.cpuQueueSlots.count).enumerated() {
                let point = placement.cpuQueueSlots[slot]
                let dx = gate.x - point.x, dy = gate.y - point.y
                let own = moodInputs?.identity.isOwn(job.user) == true
                let clock = !reduceMotion && (Int(floor(time / 3)) + slot).isMultiple(of: 4)
                result.append(.init(id: "works-queue-\(job.id)", role: own ? .own : .researcher, slot: slot,
                                    pose: .init(kind: .worksQueue, foot: .init(x: point.x, y: point.y, z: 0), state: .wait,
                                                heading: .from(dx: dx, dy: dy), jobID: job.id,
                                                emote: clock ? (own ? "emote.spark" : "emote.clock") : nil,
                                                reason: "Waiting at the Works Gate · \(job.reason)")))
            }
        }

        var candidates = activityPlots
        for id in construction.keys where !candidates.contains(where: { $0.id == id }) {
            if let plot = scape.plots.first(where: { $0.id == id }) { candidates.append(plot) }
        }
        for plot in candidates {
            let id = plot.id
            guard sites[id]?.abandonment.removesBuildings != true else { continue }
            let stalled = directives.telemetry[id]?.isStalled == true
            if (stalled || dependencies.contains(id)), let site = placement.telemetryFrontages[id],
               directives.ruinTiers[id]?.dark != true {
                let seed = cityStableByteHash(id)
                let courier = dependencies.contains(id)
                let heading = CityVehicleHeading(direction: site.tangent).angle
                let lift = sitePoses[id]?.lift ?? 0
                func append(role: AgentArchetype, at anchor: CityWorldAnchor, shift: CGFloat, state: AgentState,
                            angle: Int, emote: String, reason: String) {
                    let foot = CityWorldAnchor(x: anchor.x + site.tangent.dx * shift,
                                               y: anchor.y + site.tangent.dy * shift, z: anchor.z + lift)
                    result.append(.init(id: "telemetry-\(id)-\(role.rawValue)", role: role, slot: seed & 7,
                                        pose: .init(kind: .telemetry, foot: foot, state: state,
                                                    heading: .from(dx: site.tangent.dx, dy: site.tangent.dy), angle: angle,
                                                    plotID: id, emote: emote, reason: reason, afloat: plot.isCivic)))
                }
                if stalled {
                    append(role: .worker, at: site.worker, shift: courier ? -site.workerRun : 0, state: .wait,
                           angle: (heading + 4) & 15, emote: "emote.question", reason: "Checking the stalled job")
                }
                if courier {
                    let moving = !reduceMotion && site.workerRun > 0 && policy.campersOutside && !directives.power.brownout(id)
                    let phase = Double(seed & 31) / 8
                    let cycle = moving ? CityWorldDirector.positiveRemainder((time + phase) / 3.6, 1) : 0.5
                    let progress = CGFloat(1 - abs(2 * cycle - 1))
                    let anchor = stalled ? site.stationaryCourier ?? site.worker : site.worker
                    append(role: .courier, at: anchor, shift: site.workerRun * (stalled ? 0.5 + 0.5 * progress : 2 * progress - 1),
                           state: moving ? .walk : .wait, angle: (heading + (cycle > 0.5 ? 8 : 0)) & 15,
                           emote: "emote.dependency", reason: "Checking on a job dependency")
                }
            }

            guard !plot.isCivic, directives.ruinTiers[id] == nil else { continue }
            let era = eras[id] ?? .idle
            let transition = construction[id]
            let buildingJob = plot.node.jobs.contains { $0.state == "CONFIGURING" || $0.state == "STARTING" }
            guard buildingJob || era == .kickoff || transition != nil else { continue }
            let stage = stages[id] ?? 0
            let rising = transition.map { CityRenderer.constructionRising(plot: plot, transition: $0) } ?? []
            let progress = transition.map { CityRenderer.constructionProgress($0, at: date) } ?? 0
            let eraHost = era == .kickoff ? plot.buildings.filter { building in
                let tiers = max(1, building.tiers.count)
                return CityDensity.isRevealed(building.revealStage, at: stage)
                    && CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage) >= tiers
            }.max(by: { $0.h < $1.h }) : nil
            let working = policy.permitsScaffoldWork(brownout: directives.power.brownout(id))
            for (slot, building) in plot.buildings.enumerated() {
                let riseIndex = rising.firstIndex { $0.building == building }
                let eased = riseIndex.map { CityRenderer.constructionEase(progress: progress, slot: $0, count: rising.count) } ?? 0
                let displayStage = eased >= 0.995 ? (transition?.toStage ?? stage) : stage
                guard eased > 0.001 || CityDensity.isRevealed(building.revealStage, at: displayStage) else { continue }
                let isRising = eased > 0.001 && eased < 0.995
                let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
                let tiers = max(1, building.tiers.count)
                let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: displayStage)
                let complete = !isRising && visible >= tiers
                let height: Int
                if isRising, let index = riseIndex {
                    let rise = rising[index]
                    let step = reduceMotion ? 8 : Int((eased * 8).rounded(.up))
                    height = CityVoxelBuildings.units(rise.from + (rise.to - rise.from) * CGFloat(step) / 8)
                } else {
                    let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
                    height = Int((CGFloat(design.height) * fraction).rounded())
                }
                let state = isRising ? CityVoxelBuildings.State.building
                    : CityRenderer.voxelPavilionState(plot: plot, slot: slot, state: CalmCityStyle.buildingState(for: plot))
                guard let site = CityVoxelBuildings.scaffold(for: design, state: state, height: height, complete: complete,
                                                            era: complete && building == eraHost ? .kickoff : .idle) else { continue }
                let origin = CityVoxelBuildings.origin(plot: plot, building: building)
                let lift = CityRenderer.scaffoldLift(for: site, origin: origin, time: time,
                                                     reduceMotion: reduceMotion, working: working)
                let apron = site.worldRect(origin: origin, site.deckX, 0, site.right + 4 - site.deckX, site.deckFront)
                for (index, worker) in CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: lift).enumerated() {
                    result.append(.init(id: "scaffold-\(id)-\(slot)-\(index)", role: .worker, slot: worker.seed & 15,
                                        pose: .init(kind: .scaffold, foot: worker.foot, state: worker.onLift ? .idle : .workRepair,
                                                    angle: site.design.scaffoldFace.alongX ? 0 : 4, plotID: id,
                                                    opacity: working ? (reduceMotion && isRising ? Double(eased) : 1) : 0,
                                                    reason: worker.onLift ? "Riding the site hoist" : "Working on the scaffold",
                                                    footprint: apron, scaffoldLift: worker.onLift ? lift : nil)))
                }
            }
        }
        return (result, openCafes)
    }

    func frame(scape: CityScape, staticPaths: CitySceneStaticPaths, date: Date,
               band: ZoomBand, reduceMotion: Bool, construction: [String: DensityTransition] = [:],
               moodOverride: ClusterMood? = nil, lightningFlashOverride: Double? = nil,
               sample: CityPalette.Sample? = nil, fantasyShowcase: CityFantasyShowcase? = nil,
               sky preparedSky: CityWorldDirector.Sky? = nil) -> CityFrameState {
        pruneRecentEvents(at: date)
        let mood = moodOverride ?? self.mood
        let sky = preparedSky ?? worldSky(scape: scape, date: date, mood: mood,
                                          sample: sample ?? CityPalette.frame(date: date, demo: false).sample,
                                          showcase: fantasyShowcase, reduceMotion: reduceMotion)
        let policy = sky.policy
        let bounds = staticPaths.groundWorldBounds
        let flash = reduceMotion ? 0 : lightningFlashOverride ?? CityWeatherFX.lightningFlash(
            time: date.timeIntervalSinceReferenceDate, tier: mood.tier, reduceMotion: false
        )
        let lure = moodOverride == nil ? kaijuLure : CityWorldDirector.KaijuLure.hottest(in: scape, mood: mood, vitals: vitals)
        let pose = kaijuPose(staticPaths: staticPaths, mood: mood, lure: lure,
                              changedAt: moodOverride == nil ? observationDate ?? date : date,
                              at: date, reduceMotion: reduceMotion, flash: flash)
        let wake = reduceMotion ? titanWakeTarget : titanWake(at: date)
        let roadCondition = roadCondition(scape: scape, staticPaths: staticPaths)
        let agents = agentSystem(scape: scape, staticPaths: staticPaths)
        let riverTempo = 1 + 1.2 * vitals.allocationFraction
        let ferry = vehicles.sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo)
        let telemetry = previousObservation?.telemetry ?? .empty
        let fantasyLayout = fantasyLayout(scape: scape, staticPaths: staticPaths, haunted: sky.signals.hauntedPlotIDs)
        let result = CityWorldDirector.frame(
            sky: sky, layout: fantasyLayout, plots: scape.plots, bounds: bounds, date: date,
            reduceMotion: reduceMotion, showcase: fantasyShowcase, vitals: vitals, wind: mood.wind,
            events: recentEvents, celebrations: celebrationsByPlot, kaiju: pose, roarAt: kaijuSalute?.start,
            visitor: ufoInvestigationRequestedAt, burner: balloonBurnerStartedAt, river: riverAvoidance,
            telemetry: telemetryDirectives(scape: scape, telemetry: telemetry, date: date), sites: sites
        )
        riverAvoidance = result.river
        let directives = result.directives
        let fantasy = directives.fantasy
        let pedestrians = agents.frames
        var walkers: [CGPoint] = []
        walkers.reserveCapacity(pedestrians.count)
        var fleeing: [CGPoint] = []
        for pedestrian in pedestrians where pedestrian.opacity > 0 && !pedestrian.afloat
            && !pedestrian.shelteredIndoors && pedestrian.activity != .scaffold {
            let point = CGPoint(x: pedestrian.x, y: pedestrian.y)
            walkers.append(point)
            if pedestrian.state == .sprintPanic { fleeing.append(point) }
        }
        let trafficStart = CityFrameProfiler.start()
        let vehicleFrame = vehicles.frame(scape: scape, placement: staticPaths.placement, date: date,
                                          reduceMotion: reduceMotion, riverTempo: riverTempo,
                                          walkers: walkers, ufoNotice: directives.ufoNotice,
                                          ferry: CityVehicleSystem.divertFerry(ferry, around: directives.riverAvoidance),
                                          ruinTiers: directives.ruinTiers, telemetry: directives.telemetry,
                                          fleeing: fleeing, layoutID: staticPaths.agentLayoutID,
                                          repairPlots: directives.power.repairPlots, roadClosures: roadCondition?.closures ?? .empty)
        CityFrameProfiler.stop(.traffic, trafficStart)
        let celebrations = plotPulseByPlot.isEmpty ? celebrationsByPlot
            : celebrationsByPlot.merging(plotPulseByPlot) { max($0, $1) }
        let eras = effectiveEras(at: date)
        let rowboat = CityWatercraftCrew.rowboatPose(time: reduceMotion ? 0 : date.timeIntervalSinceReferenceDate,
                                                    policy: policy, riverAvoidance: directives.riverAvoidance)
        let roomStart = CityFrameProfiler.start()
        var stages = effectiveStages(at: date)
        for (id, transition) in construction { stages[id] = transition.fromStage }
        let freshness = telemetry.freshness(at: date)
        if stages != planStages || crewTelemetryFreshness != freshness {
            reconcileRooms(scape: scape, stages: stages, rebuild: false, telemetry: directives.telemetry)
            crewTelemetryFreshness = freshness
        }
        let population = CityPopulationConditions(dark: policy.zombieHour || fantasyShowcase == .zombies,
                                                   evacuating: fantasy.doomsday || fantasy.cthulhu?.stage == .risen,
                                                   ward: fantasy.golem)
        let construction = construction.filter { sites[$0.key]?.abandonment.removesBuildings != true }
        var activity = activityCitizens(scape: scape, placement: staticPaths.placement, directives: directives, policy: policy,
                                        construction: construction, stages: stages, eras: eras,
                                        date: date, reduceMotion: reduceMotion)
        activity.citizens = crewLedger.advance(vehicles: vehicleFrame, activities: activity.citizens,
                                                openCafes: activity.openCafes, policy: policy, population: population,
                                                agents: agents, at: date, reduceMotion: reduceMotion)
        CityFrameProfiler.stop(.population, roomStart)
        activity.citizens.append(contentsOf: CityAgentSystem.watercraftCitizens(
            ferry: vehicleFrame.ferry, rowboat: rowboat, directives: directives
        ))
        agents.advance(to: date, drivers: CityAgentDrivers(
            pedestrianUmbrellas: policy.pedestrianUmbrellas, pedestrianHurryFactor: policy.pedestrianHurryFactor,
            pendingGPU: vitals.pendingJobs, pendingCPU: cpuPending.count,
            ownJobPlotIDs: moodOverride?.ownJobPlotIDs ?? agentOwnRunningPlots, activePlotIDs: mood.activePlotIDs,
            drainedPlotIDs: mood.drainedPlotIDs,
            civicPlotIDs: civicPlotIDs, celebrations: celebrations, arrivals: arrivalsByPlot,
            hotPlotIDs: moodOverride?.hotPlotIDs ?? agentHotPlotIDs, ownJobIDsByPlot: agentOwnJobIDs,
            pendingJobs: agentPendingJobs, ownQueuedJob: agentOwnQueuedJob,
            events: recentEvents, eventSerial: eventSerial,
            reduceMotion: reduceMotion,
            runningJobs: scape.runningJobs.count,
            campJoggersActive: policy.campersOutside,
            celebrationPulse: directives.celebrationPulse, ruinTiers: directives.ruinTiers,
            repairDeployments: vehicleFrame.repairDeployments, coupledCrew: true
        ), hazards: directives.hazards, ufoNotice: directives.ufoNotice, ferry: vehicleFrame.ferry.portCall,
                       population: population, power: directives.power, policy: policy, activityCitizens: activity.citizens)
        rippleKaijuRoar(directives.kaiju, agents: agents, scape: scape, staticPaths: staticPaths, at: date)
        for threat in fantasy.startle where threat != directives.hazards.king?.center {
            agents.startle(awayFrom: threat, radius: 4.5, reason: fantasy.startleReason, at: date)
        }
        if let site = fantasy.studySite, !fantasyLayout.studySpots.isEmpty {
            agents.gather(at: site, spots: fantasyLayout.studySpots, radius: 170,
                          reason: "Studying the meteor crater", at: date)
        }
        if let crop = fantasy.cropCircle, fantasy.alien == nil, crop.opacity > 0.1 {
            agents.gather(at: crop.center, spots: fantasyLayout.cropStudySpots, radius: 170,
                          reason: "Inspecting the crop circle", at: date, archetypes: [.scholar, .researcher, .corgi], linger: 12)
        }
        if let fairy = fantasy.fairy, fairy.glow > 0.4, !policy.wet {
            agents.gather(at: fairy.center, spots: fantasyLayout.fairyStudySpots, radius: 170,
                          reason: "Visiting the glowing Fairy Ring", at: date, archetypes: [.scholar, .researcher, .corgi], linger: 18)
        }
        let travel = moodOverride == nil ? cloudTravel(at: date)
            : date.timeIntervalSinceReferenceDate * CityWeatherFX.cloudDriftSpeed(wind: mood.wind)
        return CityFrameState(
            vitals: vitals, mood: mood, policy: policy, cloudTravel: reduceMotion ? 0 : travel,
            identity: moodInputs?.identity ?? ClusterIdentity(),
            telemetry: telemetry,
            agents: agents.frames,
            vehicles: vehicleFrame, buildingPlans: buildingPlans, occupiedRooms: crewLedger.occupiedRooms,
            sitePoses: sitePoses, ruinAprons: observedSignals.ruinAprons, roadCondition: roadCondition,
            rowboat: rowboat, campground: campground, campfireStokes: campfireStokes, ferryHorn: ferryHorn,
            cpuPending: cpuPending, construction: construction, corgiLeapingPlotIDs: agents.corgiLeapingPlotIDs(at: date),
            titanWake: wake, titanLoad: titanLoad,
            titanReasonText: fantasy.golem.ward > 0 ? fantasy.golem.reasonText ?? titanReason : titanReason,
            titanWatchPoint: titanWatchPoint,
            directives: directives,
            titanWinkUntil: titanWinkUntil,
            celebrationsByPlot: celebrationsByPlot, gentlePuffsByPlot: gentlePuffsByPlot, hazardSighsByPlot: hazardSighsByPlot,
            recentEvents: recentEvents, eventSerial: eventSerial,
            arrivalsByPlot: arrivalsByPlot, statusRingsByPlot: statusRingsByPlot,
            plotPulseByPlot: plotPulseByPlot, leafBursts: leafBursts, carHonks: carHonks,
            lightningFlashOverride: lightningFlashOverride,
            runtimeEras: eras,
            festivalLights: festivalLights(at: date)
        )
    }

    /// The live cluster facts the fantasy vignettes (and backdrop shooting
    /// stars) answer to at `date`.
    func mythicSignals(scape: CityScape, date: Date, mood override: ClusterMood? = nil) -> CityMythicSignals {
        var signals = observedSignals
        if let override {
            signals.tier = override.tier
            signals.load = override.load
            signals.pendingGPU = override.pendingGPU
        }
        return mythicEvents.isEmpty ? signals : signals.applying(events: mythicEvents, date: date)
    }

    func worldSky(scape: CityScape, date: Date, mood: ClusterMood, sample: CityPalette.Sample,
                  showcase: CityFantasyShowcase?, reduceMotion: Bool) -> CityWorldDirector.Sky {
        let policy = CityWorldPolicy(sample: sample, weatherTier: mood.tier, storm: mood.tier == .storm, wind: mood.wind)
        return .init(policy: policy, signals: mythicSignals(scape: scape, date: date, mood: mood),
                     date: date, showcase: showcase, reduceMotion: reduceMotion)
    }
}

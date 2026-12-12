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


    /// Plots whose node recently finished a job: plot id -> launch date for
    /// the celebratory firework. Entries expire after the burst plays out.
    private(set) var celebrationsByPlot: [String: Date] = [:]

    /// Interactive click/tap reaction timers (never included in CityBaseRenderKey).
    private(set) var kaijuRoarUntil: Date?
    private(set) var titanWinkUntil: Date?

    /// Settled per-plot density stage: what the retained base renders.
    private(set) var settledStages: [String: Int] = [:]
    /// Active construction animations keyed by plot id.
    private(set) var densityTransitions: [String: DensityTransition] = [:]

    @ObservationIgnored private var seenJobIDsByPlot: [String: Set<String>] = [:]
    @ObservationIgnored private var activity: CityScapeActivityKey?
    @ObservationIgnored private var telemetryInputs: TelemetryInputs?
    @ObservationIgnored private var drainedPlotIDs: Set<String> = []
    @ObservationIgnored private var civicPlotIDs: [String] = []
    @ObservationIgnored private(set) var vehicles = CityVehicleSystem()

    private(set) var vitals = ClusterVitals()
    private(set) var mood = ClusterMood.calm
    private(set) var cpuPending: [PendingJob] = []

    private struct TelemetryInputs: Equatable {
        let identity: ClusterIdentity
        let telemetry: GPUTelemetrySnapshot
        let fresh: Bool
    }

    /// The walking crowd, rebuilt only when the scape's layout changes.
    /// Advancing it per frame must not invalidate observers.
    @ObservationIgnored private var agentCache: (key: UUID, system: CityAgentSystem)?

    /// Builds the nav graph and crowd without touching the director cache.
    /// Safe to call from a detached task; the live path installs the result.
    nonisolated static func makeAgentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityAgentSystem {
        let graph = CityNavGraph(
            scape: scape,
            occupancy: staticPaths.occupancy,
            groundBounds: staticPaths.groundWorldBounds
        )
        let chasm = CityRenderer.worksChasmBounds(scape: scape, staticPaths: staticPaths, spriteAtlas: .shared)
        return CityAgentSystem(scape: scape, graph: graph, placement: staticPaths.placement,
                               campgrounds: staticPaths.campgrounds.map(\.center), civicChasm: chasm)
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

    func triggerPlotPulse(plotID: String, at date: Date = Date()) {
        if plotPulseByPlot[plotID] != date { plotPulseByPlot[plotID] = date }
    }

    func triggerLeafBurst(x: CGFloat, y: CGFloat, z: CGFloat, at date: Date = Date()) {
        let burst = LeafBurst(x: x, y: y, z: z, start: date)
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
        let until = date.addingTimeInterval(2.6)
        if kaijuRoarUntil != until { kaijuRoarUntil = until }
    }

    func triggerTitanWink(at date: Date = Date()) {
        let until = date.addingTimeInterval(3.5)
        if titanWinkUntil != until { titanWinkUntil = until }
    }

    func triggerCorgiJoy(plotID: String, at date: Date = Date()) {
        agentCache?.system.reactToActivityCorgi(plotID: plotID, at: date)
    }

    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool,
                   identity: ClusterIdentity = ClusterIdentity(), telemetry: GPUTelemetrySnapshot = .empty,
                   pending: [PendingJob] = [], cpuPending: [PendingJob] = [], activity key: CityScapeActivityKey? = nil) {
        let next = key ?? CityScapeActivityKey(scape: scape, gpuPending: pending, cpuPending: cpuPending)
        let inputs = TelemetryInputs(identity: identity, telemetry: telemetry, fresh: telemetry.freshness(at: date) == .fresh)
        let activityChanged = activity != next
        guard activityChanged || telemetryInputs != inputs else { return }
        if activityChanged {
            let nextVitals = ClusterVitals.build(scape: scape, pendingCount: next.gpuPending.count)
            if vitals != nextVitals { vitals = nextVitals }
            if activity?.gpuPending != next.gpuPending { vehicles.setQueue(next.gpuPending) }
            if self.cpuPending != next.cpuPending { self.cpuPending = next.cpuPending }
            civicPlotIDs = scape.plots.filter(\.isCivic).map(\.id)
            reconcilePlots(scape: scape, at: date, reduceMotion: reduceMotion)
            reconcileTitanWake(fraction: nextVitals.allocationFraction, date: date)
            activity = next
        }
        let nextMood = ClusterMood.build(scape: scape, identity: identity, telemetry: telemetry,
                                         pendingGPU: next.gpuPending.count, pendingCPU: next.cpuPending.count,
                                         now: date, vitals: vitals)
        if mood != nextMood { mood = nextMood }
        telemetryInputs = inputs
    }

    private func reconcilePlots(scape: CityScape, at date: Date, reduceMotion: Bool) {
        vehicles.settle(at: date, reduceMotion: reduceMotion)
        let slots = Set(scape.plots.map(\.id))
        var celebrations = celebrationsByPlot.filter { slots.contains($0.key) && date.timeIntervalSince($0.value) < 3.5 }
        var arrivals = arrivalsByPlot.filter { slots.contains($0.key) && date.timeIntervalSince($0.value) < Self.arrivalDuration }
        var rings = statusRingsByPlot.filter { slots.contains($0.key) && date.timeIntervalSince($0.value.start) < Self.statusRingDuration }
        let pulses = plotPulseByPlot.filter { slots.contains($0.key) && date.timeIntervalSince($0.value) < Self.plotPulseDuration }
        let leaves = leafBursts.filter { date.timeIntervalSince($0.start) < Self.leafBurstDuration }
        let honks = carHonks.filter { date.timeIntervalSince($0.value) < Self.carHonkDuration }
        if let kaijuRoarUntil, date >= kaijuRoarUntil { self.kaijuRoarUntil = nil }
        if let titanWinkUntil, date >= titanWinkUntil { self.titanWinkUntil = nil }

        let hasReconciled = activity != nil
        let disappeared = Set(seenJobIDsByPlot.keys).subtracting(slots)
        for id in disappeared {
            seenJobIDsByPlot[id] = nil
            drainedPlotIDs.remove(id)
            vehicles.removePlot(id)
        }
        reconcileDensity(scape: scape, slots: slots, date: date, hasReconciled: hasReconciled)
        for plot in scape.plots {
            let id = plot.id
            let current = Set(plot.node.jobs.map(\.id))
            let previous = seenJobIDsByPlot[id] ?? []
            seenJobIDsByPlot[id] = current
            vehicles.reconcile(plot: plot, previous: previous, current: current, date: date, animate: hasReconciled && !reduceMotion)
            guard plot.mode != .unknown else {
                celebrations[id] = nil
                continue
            }
            let drained = plot.node.status == .drain
            if hasReconciled, drained != drainedPlotIDs.contains(id) {
                rings[id] = StatusRing(start: date, drained: drained)
            }
            if drained { drainedPlotIDs.insert(id) } else { drainedPlotIDs.remove(id) }
            if hasReconciled {
                if !current.isSubset(of: previous) { arrivals[id] = date }
                if !reduceMotion && !previous.isSubset(of: current) { celebrations[id] = date }
            }
        }
        if celebrationsByPlot != celebrations { celebrationsByPlot = celebrations }
        if arrivalsByPlot != arrivals { arrivalsByPlot = arrivals }
        if statusRingsByPlot != rings { statusRingsByPlot = rings }
        if plotPulseByPlot != pulses { plotPulseByPlot = pulses }
        if leafBursts != leaves { leafBursts = leaves }
        if carHonks != honks { carHonks = honks }
    }

    // MARK: - Titan wake

    /// Eased 0..1 wakefulness target based only on GPUs with known availability.
    private(set) var titanWakeTarget: Double = 0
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

    private func reconcileTitanWake(fraction: Double, date: Date) {
        // Stirs from 50% upward among GPUs with known availability.
        let target = min(1, max(0, (fraction - 0.5) / 0.5))
        let shaped = target * target * (3 - 2 * target)
        guard abs(shaped - titanWakeTarget) > 0.01 else { return }
        titanWakeFrom = titanWake(at: date)
        titanWakeTarget = shaped
        titanWakeStart = date
    }

    /// Advances per-plot density toward job-derived targets. First reconcile
    /// adopts targets silently; later rises start a construction animation
    /// that the settled base picks up once the transition expires, and drops
    /// (job finished or vanished) settle immediately - the city calmly thins
    /// out rather than playing a demolition.
    private func reconcileDensity(scape: CityScape, slots: Set<String>, date: Date, hasReconciled: Bool) {
        var stages = settledStages.filter { slots.contains($0.key) }
        var transitions = densityTransitions.filter { slots.contains($0.key) }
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
        guard !densityTransitions.isEmpty else { return settledStages }
        var stages = settledStages
        for (plotID, transition) in densityTransitions
        where date.timeIntervalSince(transition.start) >= Self.densityTransitionDuration {
            stages[plotID] = transition.toStage
        }
        return stages
    }

    /// Transitions still animating at `date`.
    func activeDensityTransitions(at date: Date) -> [String: DensityTransition] {
        densityTransitions.filter { date.timeIntervalSince($0.value.start) < Self.densityTransitionDuration }
    }

    func frame(scape: CityScape, staticPaths: CitySceneStaticPaths, date: Date,
               band: ZoomBand, reduceMotion: Bool, construction: [String: DensityTransition] = [:],
               moodOverride: ClusterMood? = nil, lightningFlashOverride: Double? = nil) -> CityFrameState {
        let mood = moodOverride ?? self.mood
        let agents = agentSystem(scape: scape, staticPaths: staticPaths)
        let celebrations = plotPulseByPlot.isEmpty ? celebrationsByPlot
            : celebrationsByPlot.merging(plotPulseByPlot) { max($0, $1) }
        agents.advance(to: date, drivers: CityAgentDrivers(
            isStorm: mood.tier == .storm, briskness: mood.walkBriskness,
            pendingGPU: vitals.pendingJobs, pendingCPU: cpuPending.count,
            ownJobPlotIDs: mood.ownJobPlotIDs, activePlotIDs: mood.activePlotIDs,
            drainedPlotIDs: mood.drainedPlotIDs, hoistPlotIDs: construction.keys.sorted(),
            civicPlotIDs: civicPlotIDs, celebrations: celebrations, arrivals: arrivalsByPlot,
            reduceMotion: reduceMotion
        ))
        return CityFrameState(
            vitals: vitals, mood: mood, identity: telemetryInputs?.identity ?? ClusterIdentity(),
            telemetry: telemetryInputs?.telemetry ?? .empty, ufoMission: ufoMission,
            agents: agents.frames,
            localWalkers: agents.localWalkers(runningJobs: scape.runningJobs.count, at: date, reduceMotion: reduceMotion, visible: band != .province),
            vehicles: vehicles.frame(scape: scape, placement: staticPaths.placement, date: date, reduceMotion: reduceMotion,
                                     drawsQueue: band != .province, drawsCommute: band == .street,
                                     riverTempo: 1 + 1.2 * vitals.allocationFraction),
            cpuPending: cpuPending, construction: construction, corgiLeapingPlotIDs: agents.corgiLeapingPlotIDs(at: date),
            titanWake: reduceMotion ? titanWakeTarget : titanWake(at: date),
            kaijuRoarUntil: kaijuRoarUntil, titanWinkUntil: titanWinkUntil,
            celebrationsByPlot: celebrationsByPlot, arrivalsByPlot: arrivalsByPlot, statusRingsByPlot: statusRingsByPlot,
            plotPulseByPlot: plotPulseByPlot, leafBursts: leafBursts, carHonks: carHonks,
            lightningFlashOverride: lightningFlashOverride
        )
    }

    var ufoMission: CityWhimsy.UFOMission {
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

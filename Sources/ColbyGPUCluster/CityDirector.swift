import CoreGraphics
import Foundation
import Observation
import SwiftUI

@MainActor @Observable
final class CityDirector {
    struct CommuteCar: Identifiable {
        enum Phase: Equatable {
            case arriving(start: Date)
            case parked
            case leaving(start: Date)
        }

        let jobID: String
        let plotID: String
        /// Body paint in RGB token space so the renderer can nightify it.
        let colorToken: RGB
        var phase: Phase

        var id: String { "\(plotID)|\(jobID)" }
    }

    static let commuteDuration: TimeInterval = 2.4

    /// One in-flight construction animation: a plot rising from its settled
    /// stage toward a higher job-progress target.
    struct DensityTransition: Equatable {
        let fromStage: Int
        let toStage: Int
        let start: Date
    }

    static let densityTransitionDuration: TimeInterval = 1.15


    private(set) var cars: [CommuteCar] = []
    /// Plots whose node recently finished a job: plot id -> launch date for
    /// the celebratory firework. Entries expire after the burst plays out.
    private(set) var celebrationsByPlot: [String: Date] = [:]

    /// Interactive click/tap reaction timers (never included in CityBaseRenderKey).
    private(set) var kaijuRoarUntil: Date?
    private(set) var titanWinkUntil: Date?
    private(set) var corgiJoyByPlot: [String: Date] = [:]

    /// Settled per-plot density stage: what the retained base renders.
    private(set) var settledStages: [String: Int] = [:]
    /// Active construction animations keyed by plot id.
    private(set) var densityTransitions: [String: CityDirector.DensityTransition] = [:]

    private var seenJobIDsByPlot: [String: Set<String>] = [:]
    private var hasReconciled = false

    /// The walking crowd, rebuilt only when the scape's layout changes.
    /// Advancing it per frame must not invalidate observers.
    @ObservationIgnored private var agentCache: (key: Int, system: CityAgentSystem)?

    /// Layout hash used by the live cache and the detached world builder.
    nonisolated static func agentSystemKey(scape: CityScape, staticPaths: CitySceneStaticPaths) -> Int {
        var hasher = Hasher()
        for plot in scape.plots {
            hasher.combine(plot.id)
            hasher.combine(plot.x)
            hasher.combine(plot.y)
            hasher.combine(plot.w)
            hasher.combine(plot.d)
        }
        hasher.combine(staticPaths.groundWorldBounds.width)
        hasher.combine(staticPaths.groundWorldBounds.height)
        return hasher.finalize()
    }

    /// Builds the nav graph and crowd without touching the director cache.
    /// Safe to call from a detached task; the live path installs the result.
    nonisolated static func makeAgentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityAgentSystem {
        let graph = CityNavGraph(
            scape: scape,
            occupancy: staticPaths.occupancy,
            groundBounds: staticPaths.groundWorldBounds
        )
        return CityAgentSystem(scape: scape, graph: graph, placement: staticPaths.placement)
    }

    /// Installs a crowd built off the main actor so the next `agentSystem`
    /// lookup is a cache hit.
    func installAgentSystem(_ system: CityAgentSystem, key: Int) {
        agentCache = (key, system)
    }

    /// The crowd for this layout. Building the nav graph is the only
    /// expensive step, so it runs once per plot arrangement. Harness and
    /// tests still call this synchronously; the live scene installs first.
    func agentSystem(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CityAgentSystem {
        let key = Self.agentSystemKey(scape: scape, staticPaths: staticPaths)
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
    private var drainedPlotIDs: Set<String> = []

    func triggerPlotPulse(plotID: String, at date: Date = Date()) {
        plotPulseByPlot[plotID] = date
    }

    func triggerLeafBurst(x: CGFloat, y: CGFloat, z: CGFloat, at date: Date = Date()) {
        leafBursts.removeAll { date.timeIntervalSince($0.start) >= Self.leafBurstDuration }
        leafBursts.append(LeafBurst(x: x, y: y, z: z, start: date))
        if leafBursts.count > 8 { leafBursts.removeFirst(leafBursts.count - 8) }
    }

    func triggerCarHonk(carID: String, at date: Date = Date()) {
        carHonks[carID] = date
    }

    /// 0...1 progress of a timed event, nil once it has played out.
    static func eventProgress(since start: Date?, duration: TimeInterval, at date: Date) -> Double? {
        guard let start else { return nil }
        let elapsed = date.timeIntervalSince(start)
        guard elapsed >= 0, elapsed < duration else { return nil }
        return elapsed / duration
    }

    func triggerKaijuRoar(at date: Date = Date()) {
        kaijuRoarUntil = date.addingTimeInterval(2.6)
    }

    func triggerTitanWink(at date: Date = Date()) {
        titanWinkUntil = date.addingTimeInterval(3.5)
    }

    func triggerCorgiJoy(plotID: String, at date: Date = Date()) {
        corgiJoyByPlot[plotID] = date.addingTimeInterval(2.8)
    }

    func isKaijuRoaring(at date: Date) -> Bool {
        kaijuRoarUntil.map { date < $0 } ?? false
    }

    func isTitanWinking(at date: Date) -> Bool {
        titanWinkUntil.map { date < $0 } ?? false
    }

    func isCorgiJoyful(plotID: String, at date: Date) -> Bool {
        corgiJoyByPlot[plotID].map { date < $0 } ?? false
    }


    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool, band: ZoomBand) {

        promoteArrivalsAndExpireDepartures(at: date)
        celebrationsByPlot = celebrationsByPlot.filter { date.timeIntervalSince($0.value) < 3.5 }
        if let kaijuRoarUntil, date >= kaijuRoarUntil { self.kaijuRoarUntil = nil }
        if let titanWinkUntil, date >= titanWinkUntil { self.titanWinkUntil = nil }
        corgiJoyByPlot = corgiJoyByPlot.filter { date < $0.value }
        arrivalsByPlot = arrivalsByPlot.filter { date.timeIntervalSince($0.value) < Self.arrivalDuration }
        statusRingsByPlot = statusRingsByPlot.filter { date.timeIntervalSince($0.value.start) < Self.statusRingDuration }
        plotPulseByPlot = plotPulseByPlot.filter { date.timeIntervalSince($0.value) < Self.plotPulseDuration }
        leafBursts.removeAll { date.timeIntervalSince($0.start) >= Self.leafBurstDuration }
        carHonks = carHonks.filter { date.timeIntervalSince($0.value) < Self.carHonkDuration }

        let plotsByID = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0) })
        let currentPlotIDs = Set(plotsByID.keys)
        let disappearedPlotIDs = Set(seenJobIDsByPlot.keys).subtracting(currentPlotIDs)

        for plotID in disappearedPlotIDs {
            seenJobIDsByPlot.removeValue(forKey: plotID)
            celebrationsByPlot.removeValue(forKey: plotID)
            arrivalsByPlot.removeValue(forKey: plotID)
            statusRingsByPlot.removeValue(forKey: plotID)
            drainedPlotIDs.remove(plotID)
            settledStages.removeValue(forKey: plotID)
            densityTransitions.removeValue(forKey: plotID)
        }
        if !disappearedPlotIDs.isEmpty {
            cars.removeAll { disappearedPlotIDs.contains($0.plotID) }
        }


        reconcileDensity(scape: scape, date: date)

        for plot in scape.plots {
            let plotID = plot.id
            let isEligible = plot.mode == .lit || plot.mode == .half
            let observedJobIDs = Set(plot.node.jobs.map(\.id))
            if plot.mode == .unknown {
                // Losing the allocation observation is not a job departure.
                seenJobIDsByPlot[plotID] = observedJobIDs
                celebrationsByPlot[plotID] = nil
                cars.removeAll { $0.plotID == plotID }
                continue
            }
            let previousObservedJobIDs = seenJobIDsByPlot[plotID, default: []]
            let isDrained = plot.node.status == .drain
            if hasReconciled, isDrained != drainedPlotIDs.contains(plotID) {
                statusRingsByPlot[plotID] = StatusRing(start: date, drained: isDrained)
            }
            if isDrained { drainedPlotIDs.insert(plotID) } else { drainedPlotIDs.remove(plotID) }
            if hasReconciled, !observedJobIDs.subtracting(previousObservedJobIDs).isEmpty {
                arrivalsByPlot[plotID] = date
            }
            let jobsForCars = band == .province ? [] : plot.node.jobs
            let renderedJobIDs = isEligible ? Set(jobsForCars.map(\.id)) : []
            let jobsByID = Dictionary(uniqueKeysWithValues: plot.node.jobs.map { ($0.id, $0) })

            if !hasReconciled {
                for jobID in renderedJobIDs {
                    addOrUpdateCar(
                        jobID: jobID,
                        plotID: plotID,
                        colorToken: carColorRGB(for: jobsByID[jobID]?.user ?? jobID),
                        phase: .parked
                    )
                }
            } else if reduceMotion {
                for jobID in renderedJobIDs {
                    addOrUpdateCar(
                        jobID: jobID,
                        plotID: plotID,
                        colorToken: carColorRGB(for: jobsByID[jobID]?.user ?? jobID),
                        phase: .parked
                    )
                }
                cars.removeAll { $0.plotID == plotID && !renderedJobIDs.contains($0.jobID) }
            } else {
                let arrivingJobIDs = observedJobIDs.subtracting(previousObservedJobIDs)
                let departedJobIDs = previousObservedJobIDs.subtracting(observedJobIDs)

                for jobID in renderedJobIDs {
                    if arrivingJobIDs.contains(jobID) {
                        addOrUpdateCar(
                            jobID: jobID,
                            plotID: plotID,
                            colorToken: carColorRGB(for: jobsByID[jobID]?.user ?? jobID),
                            phase: .arriving(start: date)
                        )
                    } else if !cars.contains(where: { $0.jobID == jobID && $0.plotID == plotID }) {
                        addOrUpdateCar(
                            jobID: jobID,
                            plotID: plotID,
                            colorToken: carColorRGB(for: jobsByID[jobID]?.user ?? jobID),
                            phase: .parked
                        )
                    }
                }
                for jobID in departedJobIDs {
                    setPhase(for: jobID, in: plotID, to: .leaving(start: date))
                }
                // A freed job earns the plot a firework burst.
                if !departedJobIDs.isEmpty {
                    celebrationsByPlot[plotID] = date
                }
                cars.removeAll {
                    $0.plotID == plotID &&
                    !renderedJobIDs.contains($0.jobID) &&
                    !departedJobIDs.contains($0.jobID)
                }
            }


            seenJobIDsByPlot[plotID] = observedJobIDs
        }

        reconcileTitanWake(scape: scape, date: date)
        hasReconciled = true
    }

    // MARK: - Titan wake

    /// Eased 0..1 wakefulness target based only on GPUs with known availability.
    private(set) var titanWakeTarget: Double = 0
    private var titanWakeFrom: Double = 0
    private var titanWakeStart: Date = .distantPast
    static let titanWakeEase: TimeInterval = 1.6

    /// Displayed wake at `date`: a smoothstep ease from the value captured
    /// when the target last changed, so allocation flips read as stirring.
    func titanWake(at date: Date) -> Double {
        let progress = min(1, max(0, date.timeIntervalSince(titanWakeStart) / Self.titanWakeEase))
        let eased = progress * progress * (3 - 2 * progress)
        return titanWakeFrom + (titanWakeTarget - titanWakeFrom) * eased
    }

    private func reconcileTitanWake(scape: CityScape, date: Date) {
        var total = 0
        var used = 0
        for plot in scape.plots where !plot.isCivic {
            switch plot.mode {
            case .lit, .half:
                total += 1
                used += 1
            case .vacant:
                total += 1
            case .closed, .unknown:
                break
            }
        }
        let fraction = total > 0 ? Double(used) / Double(total) : 0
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
    private func reconcileDensity(scape: CityScape, date: Date) {
        for plot in scape.plots where !plot.isCivic {
            let plotID = plot.id
            let target = CityDensity.stage(for: plot.node)
            guard hasReconciled else {
                settledStages[plotID] = target
                continue
            }
            if let transition = densityTransitions[plotID] {
                if date.timeIntervalSince(transition.start) >= Self.densityTransitionDuration {
                    settledStages[plotID] = transition.toStage
                    densityTransitions[plotID] = nil
                } else if target < transition.toStage {
                    // Target fell mid-rise: cancel and settle down at once.
                    densityTransitions[plotID] = nil
                    settledStages[plotID] = target
                    continue
                } else if target > transition.toStage {
                    densityTransitions[plotID] = DensityTransition(
                        fromStage: transition.fromStage,
                        toStage: target,
                        start: transition.start
                    )
                    continue
                } else {
                    continue
                }
            }
            let settled = settledStages[plotID] ?? 0
            if target > settled {
                densityTransitions[plotID] = DensityTransition(fromStage: settled, toStage: target, start: date)
            } else if target < settled {
                settledStages[plotID] = target
            } else if settledStages[plotID] == nil {
                settledStages[plotID] = target
            }
        }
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

    func carWorldPos(
        _ car: CommuteCar,
        scape: CityScape,
        date: Date
    ) -> (x: CGFloat, y: CGFloat, alongX: Bool)? {

        switch car.phase {
        case .parked:
            guard let plot = scape.plots.first(where: { $0.id == car.plotID }) else {
                return nil
            }
            // Route anchor only: the renderer re-seats parked cars into
            // validated curb slots (buildings can cover the authored corner).
            return (plot.lotCorner.x, plot.lotCorner.y, true)
        case let .arriving(start):
            guard let metrics = scape.entryRouteMetrics(for: car.plotID) else { return nil }
            return metrics.sample(progress: easedProgress(since: start, at: date))
        case let .leaving(start):
            guard let metrics = scape.entryRouteMetrics(for: car.plotID) else { return nil }
            return metrics.sample(progress: 1 - easedProgress(since: start, at: date))
        }
    }

    /// Route-following positions for all non-parked cars of a plot with a
    /// minimum following gap and right-hand lanes. Cars per direction are
    /// sorted by (progress, id); a car closer than `minGap` behind its leader
    /// is held back. Deterministic for a fixed car set and date.
    func spacedCarPositions(
        plotID: String,
        scape: CityScape,
        date: Date
    ) -> [String: (x: CGFloat, y: CGFloat, alongX: Bool)] {
        guard let metrics = scape.entryRouteMetrics(for: plotID), metrics.length > 0 else {
            return [:]
        }
        enum Direction {
            case arriving
            case leaving
        }
        let moving: [(id: String, progress: CGFloat, direction: Direction)] = cars.compactMap { car in
            guard car.plotID == plotID else { return nil }
            switch car.phase {
            case let .arriving(start):
                return (car.id, easedProgress(since: start, at: date), .arriving)
            case let .leaving(start):
                return (car.id, easedProgress(since: start, at: date), .leaving)
            case .parked:
                return nil
            }
        }
        let minGap = 1.8 / metrics.length
        var result: [String: (x: CGFloat, y: CGFloat, alongX: Bool)] = [:]
        for direction in [Direction.arriving, Direction.leaving] {
            let convoy = moving
                .filter { $0.direction == direction }
                .sorted {
                    $0.progress == $1.progress
                        ? $0.id < $1.id
                        : $0.progress > $1.progress
                }
            var leaderProgress = CGFloat.infinity
            for car in convoy {
                let clamped = min(car.progress, leaderProgress - minGap)
                guard clamped >= 0 else { continue }
                leaderProgress = clamped
                let sampled = metrics.sample(
                    progress: direction == .arriving ? clamped : 1 - clamped
                )
                let lane: CGFloat = (direction == .arriving ? -1 : 1) * 0.28
                result[car.id] = (
                    sampled.x + (sampled.alongX ? 0 : lane),
                    sampled.y + (sampled.alongX ? lane : 0),
                    sampled.alongX
                )
            }
        }
        return result
    }


    private func promoteArrivalsAndExpireDepartures(at date: Date) {
        cars = cars.compactMap { car in
            switch car.phase {
            case let .arriving(start) where date.timeIntervalSince(start) >= Self.commuteDuration:
                return CommuteCar(jobID: car.jobID, plotID: car.plotID, colorToken: car.colorToken, phase: .parked)
            case let .leaving(start) where date.timeIntervalSince(start) >= Self.commuteDuration:
                return nil
            default:
                return car
            }
        }
    }

    private func addOrUpdateCar(jobID: String, plotID: String, colorToken: RGB, phase: CommuteCar.Phase) {
        cars.removeAll { $0.jobID == jobID && $0.plotID == plotID }
        cars.append(CommuteCar(jobID: jobID, plotID: plotID, colorToken: colorToken, phase: phase))
    }

    private func setPhase(for jobID: String, in plotID: String, to phase: CommuteCar.Phase) {
        guard let index = cars.firstIndex(where: { $0.jobID == jobID && $0.plotID == plotID }) else {
            return
        }
        cars[index].phase = phase
    }

    private func easedProgress(since start: Date, at date: Date) -> CGFloat {
        let raw = max(0, min(1, date.timeIntervalSince(start) / Self.commuteDuration))
        let t = CGFloat(raw)
        return t * t * (3 - 2 * t)
    }

}

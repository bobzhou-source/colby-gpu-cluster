import CoreGraphics
import Foundation

/// Immutable handoff from the clocked world to one renderer pass.
struct CityFrameState {
    let vitals: ClusterVitals
    let mood: ClusterMood
    let identity: ClusterIdentity
    let telemetry: GPUTelemetrySnapshot
    let ufoMission: CityWhimsy.UFOMission
    let agents: [CityAgentFrame]
    let localWalkers: CityAgentSystem.LocalWalkers
    let vehicles: CityVehicleFrame
    let cpuPending: [PendingJob]
    let construction: [String: CityWorldSimulation.DensityTransition]
    let corgiLeapingPlotIDs: Set<String>
    let titanWake: Double
    let kaijuRoarUntil: Date?
    let titanWinkUntil: Date?
    let celebrationsByPlot: [String: Date]
    let arrivalsByPlot: [String: Date]
    let statusRingsByPlot: [String: CityWorldSimulation.StatusRing]
    let plotPulseByPlot: [String: Date]
    let leafBursts: [CityWorldSimulation.LeafBurst]
    let carHonks: [String: Date]
    let lightningFlashOverride: Double?

    var riverTempo: Double { 1 + 1.2 * vitals.allocationFraction }

    func lightningFlash(time: TimeInterval, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 0 }
        return lightningFlashOverride ?? CityWeatherFX.lightningFlash(time: time, tier: mood.tier, reduceMotion: false)
    }
}

struct ClusterVitals: Equatable, Sendable {
    /// Share allocated among GPUs with known availability.
    var allocationFraction: Double = 0
    var runningJobs: Int = 0
    var pendingJobs: Int = 0
    var busiestPlotID: String?
    var busiestAnchor: CGPoint?
    var busiestJobPressure: Double = 0

    static func build(scape: CityScape, pendingCount: Int) -> Self {
        var vitals = Self(pendingJobs: pendingCount)
        var total = 0
        var used = 0
        var seen = Set<String>()
        var bestCount = 0
        for plot in scape.plots where !plot.isCivic {
            if seen.insert(plot.node.name).inserted { vitals.runningJobs += plot.node.jobs.count }
            if plot.mode == .vacant { total += 1 }
            guard plot.mode == .lit || plot.mode == .half else { continue }
            total += 1
            used += 1
            let jobs = plot.node.jobs.count
            guard jobs > 0, jobs >= bestCount else { continue }
            let pressure = CityWindows.runningJobPressure(for: plot.node)
            guard jobs > bestCount || pressure > vitals.busiestJobPressure else { continue }
            bestCount = jobs
            vitals.busiestPlotID = plot.id
            vitals.busiestAnchor = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
            vitals.busiestJobPressure = pressure
        }
        if total > 0 { vitals.allocationFraction = Double(used) / Double(total) }
        return vitals
    }
}

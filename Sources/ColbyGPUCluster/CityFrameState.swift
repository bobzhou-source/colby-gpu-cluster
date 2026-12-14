import CoreGraphics
import Foundation

/// Immutable handoff from the clocked world to one renderer pass.
struct CityFrameState {
    let vitals: ClusterVitals
    let mood: ClusterMood
    let policy: CityWorldPolicy
    let cloudTravel: Double
    let identity: ClusterIdentity
    let telemetry: GPUTelemetrySnapshot
    let agents: [CityAgentFrame]
    let vehicles: CityVehicleFrame
    let buildingPlans: [BuildingID: BuildingPlan]
    let occupiedRooms: Set<RoomID>
    let sitePoses: [String: SitePose]
    let ruinAprons: [CGRect]
    let roadCondition: CityRoadCondition?
    let rowboat: CityWatercraftCrew.RowboatPose?
    let campground: CityCampgroundQueue
    let campfireStokes: [Int: Date]
    let ferryHorn: Date?
    let cpuPending: [PendingJob]
    let construction: [String: CityWorldSimulation.DensityTransition]
    let corgiLeapingPlotIDs: Set<String>
    let titanWake: Double
    let titanLoad: Double
    let titanReasonText: String
    let titanWatchPoint: CGPoint?
    let directives: CityWorldDirectives
    var kaiju: CityWorldDirector.KaijuPose { directives.kaiju }
    var ufo: CityWorldDirector.UFOEvent { directives.ufo }
    var balloon: CityWorldDirector.Balloon { directives.balloon }

    var kaijuReasonText: String { kaiju.reasonText }
    var ufoReasonText: String { ufo.reasonText }
    let titanWinkUntil: Date?
    let celebrationsByPlot: [String: Date]
    let gentlePuffsByPlot: [String: Date]
    let hazardSighsByPlot: [String: Date]
    let recentEvents: [StampedWorldEvent]
    let eventSerial: Int
    let arrivalsByPlot: [String: Date]
    let statusRingsByPlot: [String: CityWorldSimulation.StatusRing]
    let plotPulseByPlot: [String: Date]
    let leafBursts: [CityWorldSimulation.LeafBurst]
    let carHonks: [String: Date]
    let lightningFlashOverride: Double?
    /// Visible runtime era per plot id (civic islands included).
    let runtimeEras: [String: CityRuntimeEra]
    /// Festival string-light strength (0...1) per plot id; absent means dark.
    let festivalLights: [String: Double]
    var fantasy: CityFantasyFrame { directives.fantasy }
    var riverAvoidance: CityRiverAvoidance? { directives.riverAvoidance }

    func runtimeEra(plotID: String) -> CityRuntimeEra { runtimeEras[plotID] ?? .idle }

    var riverTempo: Double { 1 + 1.2 * vitals.allocationFraction }

    func campgroundState(index: Int, center: CGPoint, seed: Int, date: Date,
                         reduceMotion: Bool) -> CityCampgroundState {
        CityCampgroundState(queue: campground, center: center, seed: seed, policy: policy,
                            date: date, stokedAt: campfireStokes[index], reduceMotion: reduceMotion)
    }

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
    /// GPU slots with known availability, and how many of them are allocated.
    var totalGPUs = 0
    var usedGPUs = 0

    static func build(scape: CityScape, pendingCount: Int) -> Self {
        var vitals = Self(pendingJobs: pendingCount)
        var total = 0
        var used = 0
        vitals.runningJobs = Set(scape.blocks.lazy.filter { $0.node.kind != .cpu }.flatMap { $0.node.jobs.map(\.id) }).count
        var bestCount = 0
        for plot in scape.plots where !plot.isCivic {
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
        vitals.totalGPUs = total
        vitals.usedGPUs = used
        if total > 0 { vitals.allocationFraction = Double(used) / Double(total) }
        return vitals
    }
}

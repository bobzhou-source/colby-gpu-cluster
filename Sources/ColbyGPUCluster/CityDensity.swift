import CoreGraphics
import Foundation

/// Job-progress-driven district density.
///
/// Every plot's maximum layout is generated once by `CityAtlasLayout`; each
/// element carries an immutable `revealStage`. A site's running-job progress
/// selects one of ten construction stages, and crossing a 10% boundary
/// unlocks only the newly assigned geometry. Refreshes therefore stay
/// visually stable, and the retained base re-renders exactly when a stage
/// boundary is crossed.
enum CityDensity {
    /// Number of construction stages past the baseline; stage 10 is the
    /// plot's precomputed maximum density.
    static let stageCount = 10

    /// Maps normalized job progress to a construction stage `0...10`.
    ///
    /// `nil`, non-finite, and non-positive progress values pin to the
    /// baseline: jobs without a valid wall-time limit must not invent
    /// progress.
    static func stage(progress: Double?) -> Int {
        guard let progress, progress.isFinite, progress > 0 else { return 0 }
        return min(stageCount, Int(min(1, progress) * 10))
    }

    /// Highest wall-limit progress stage among the node's jobs, held inside
    /// the band of its runtime era: elapsed runtime decides structural
    /// maturity on GPU and CPU nodes alike, and progress only picks a stage
    /// within that band. Jobs without elapsed time fall back to the kickoff
    /// band; sites without running jobs stay at the baseline.
    static func stage(for node: ClusterNode) -> Int {
        let progressStage = stage(progress: node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.progress).max())
        let band = CityRuntimeEra(node: node).stages
        return min(band.upperBound, max(band.lowerBound, progressStage))
    }

    /// Whether an element with `revealStage` is visible at `stage`.
    static func isRevealed(_ revealStage: Int, at stage: Int) -> Bool {
        revealStage <= stage
    }

    /// Deterministic reveal stage for the element at `index` inside a plot's
    /// maximum layout. The first `baseline` elements form the permanent idle
    /// silhouette (stage 0); the rest spread monotonically across stages
    /// `1...10` so every stage boundary unlocks a comparable slice.
    static func revealStage(index: Int, baseline: Int, total: Int) -> Int {
        guard index >= baseline, total > baseline else { return 0 }
        let extras = total - baseline
        return 1 + ((index - baseline) * stageCount) / extras
    }

    /// Number of visible massing tiers for a density building revealed at
    /// `revealStage` once the plot reaches `stage`. Baseline buildings
    /// (reveal stage 0) are always complete; density extras rise one tier per
    /// stage and always top out by stage 10.
    static func visibleTierCount(revealStage: Int, tierCount: Int, stage: Int) -> Int {
        guard tierCount > 0 else { return 0 }
        guard revealStage > 0 else { return tierCount }
        guard stage >= revealStage else { return 0 }
        let steps = min(tierCount - 1, stageCount - revealStage)
        guard steps > 0 else { return tierCount }
        let progressed = min(stage - revealStage, steps)
        return 1 + (progressed * (tierCount - 1)) / steps
    }

    /// Ambient street-activity fraction at `stage`. Activity trails
    /// structural density by one stage so freshly unlocked blocks read as
    /// under construction before they bustle.
    static func activityFraction(stage: Int) -> Double {
        let trailing = max(0, min(stageCount, stage) - 1)
        return 0.35 + 0.65 * Double(trailing) / Double(stageCount - 1)
    }

    /// Stable per-plot stage signature. The retained base render key embeds
    /// this string, so the base image is reused byte-identically while every
    /// plot stays inside its current stage and re-renders exactly on
    /// boundary crossings.
    static func signature(stages: [String: Int]) -> String {
        stages
            .filter { $0.value > 0 }
            .sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }
            .joined(separator: ",")
    }

    /// Job-derived target stages for GPU plots; civic massing is permanent.
    static func targetStages(scape: CityScape) -> [String: Int] {
        scape.plots.reduce(into: [:]) { stages, plot in
            guard !plot.isCivic else { return }
            stages[plot.id] = plot.mode == .lit ? stage(for: plot.node) : 0
        }
    }
}

// MARK: - Job lifetime


/// How long a plot's longest running job has been at work. Runtime, not
/// wall-limit progress, decides how settled a plot looks: a fresh job raises
/// scaffolding, an all-day run grows into a lit citadel.
enum CityRuntimeEra: Int, CaseIterable, Comparable, Hashable, Sendable {
    case idle = 0
    /// Under 10 minutes.
    case kickoff
    /// 10 minutes to 1 hour.
    case settling
    /// 1 to 4 hours.
    case campus
    /// 4 to 12 hours.
    case thriving
    /// 12 hours or more.
    case citadel

    /// Elapsed seconds of one job. `nil` and non-positive values are idle.
    init(elapsedSeconds: Int?) {
        guard let seconds = elapsedSeconds, seconds > 0 else {
            self = .idle
            return
        }
        switch seconds {
        case ..<600: self = .kickoff
        case ..<3_600: self = .settling
        case ..<14_400: self = .campus
        case ..<43_200: self = .thriving
        default: self = .citadel
        }
    }

    /// The era of the node's oldest RUNNING job, on GPU and CPU nodes alike.
    /// A running job whose elapsed time is unknown or zero counts as a
    /// kickoff, so a live node never reads as idle.
    init(node: ClusterNode) {
        var era: CityRuntimeEra?
        for job in node.jobs where job.state == "RUNNING" {
            era = max(era ?? .kickoff, CityRuntimeEra(elapsedSeconds: job.elapsedSeconds))
        }
        self = era ?? .idle
    }

    /// Longest elapsed time among the node's RUNNING jobs.
    static func longestRuntime(of node: ClusterNode) -> Int? {
        node.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.elapsedSeconds).max()
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .idle: "Idle"
        case .kickoff: "Kickoff"
        case .settling: "Settling"
        case .campus: "Campus"
        case .thriving: "Thriving"
        case .citadel: "Citadel"
        }
    }

    /// Density stages the era allows. Progress picks a stage inside the band,
    /// so short runs stay modest and long runs stay dense whatever their wall
    /// limit. Idle keeps the full range for legacy progress-only callers.
    var stages: ClosedRange<Int> {
        switch self {
        case .idle: 0...CityDensity.stageCount
        case .kickoff: 0...3
        case .settling: 2...5
        case .campus: 4...7
        case .thriving: 6...9
        case .citadel: 8...CityDensity.stageCount
        }
    }

    /// Tooltip suffix such as `18.2h · Citadel`.
    static func label(for node: ClusterNode) -> String? {
        let era = CityRuntimeEra(node: node)
        guard era != .idle else { return nil }
        guard let seconds = longestRuntime(of: node), seconds > 0 else { return era.title }
        return "\(DurationText.compact(seconds)) · \(era.title)"
    }
}

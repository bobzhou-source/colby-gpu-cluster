import Foundation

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

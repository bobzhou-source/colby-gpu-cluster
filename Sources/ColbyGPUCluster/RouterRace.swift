import Foundation

/// The race plate's time axis. Spacing follows the square root of time, like a
/// slide rule: a ten-minute job stays legible while a day of queueing still fits.
struct RouterTimeRule: Equatable, Sendable {
    struct Tick: Equatable, Sendable {
        let seconds: Double
        /// Minor ticks carry none.
        let label: String?
    }

    let horizon: Double

    private static let horizons = [0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 20, 24, 30, 36, 48, 60, 72, 96, 120, 168]
        .map { $0 * 3_600.0 }
    private static let majors = [10, 30, 60, 120, 240, 480, 960, 1_440, 2_160, 2_880, 4_320, 5_760, 10_080].map { $0 * 60.0 }
    /// Minor graduations coarsen with distance: (step, last second ruled at that step).
    private static let graduations: [(step: Double, until: Double)] = [
        (600, 3_600), (1_800, 14_400), (3_600, 57_600), (14_400, 172_800), (43_200, .infinity),
    ]

    /// The shortest ruled horizon that holds `seconds` and leaves the last
    /// finish room for its label: nothing ends past 86% of the plate.
    init(covering seconds: Double) {
        let reach = max(0, seconds) / 0.74
        horizon = Self.horizons.first { $0 >= reach } ?? (reach / 86_400).rounded(.up) * 86_400
    }

    /// 0 at now, 1 at the horizon.
    func position(_ seconds: Double) -> Double {
        (min(max(0, seconds), horizon) / horizon).squareRoot()
    }

    var ticks: [Tick] {
        let majors = Self.majors.filter { $0 <= horizon }
        var ticks = [Tick(seconds: 0, label: "NOW")] + majors.map { Tick(seconds: $0, label: Self.label($0)) }
        var from = 0.0
        for graduation in Self.graduations where from < horizon {
            var seconds = from + graduation.step
            while seconds <= min(graduation.until, horizon) {
                if !majors.contains(seconds) { ticks.append(Tick(seconds: seconds, label: nil)) }
                seconds += graduation.step
            }
            from = graduation.until
        }
        return ticks.sorted { $0.seconds < $1.seconds }
    }

    static func label(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "+\(minutes)m" }
        let hours = minutes / 60
        return hours >= 48 && hours % 24 == 0 ? "+\(hours / 24)d" : "+\(hours)h"
    }
}

/// The router's ranking laid out as a race: every profile waits, starts and
/// runs along one time axis, so the order of the finishes is the ranking.
struct RouterRace: Equatable, Sendable {
    /// An idle stretch on one node, open from now until a queued peer starts.
    struct Gap: Equatable, Sendable {
        let node: String?
        let seconds: Double
        /// Too short for the whole job: only a checkpointed slice fits.
        let sliceOnly: Bool
    }

    struct Lane: Equatable, Identifiable, Sendable {
        let candidate: RouterCandidate
        /// 1 is the router's pick.
        let rank: Int
        /// Submitted to start when the route is acquired; the rest of the field is context.
        let isRacer: Bool
        /// Runtime against the baseline the duration was quoted for: 2 halves it.
        let speed: Double?
        /// Where the start may really fall: the wait give or take its uncertainty,
        /// drawn no further than the lane's own finish.
        let whisker: ClosedRange<Double>?
        /// The uncertainty reaches past the finish, where the whisker is cut.
        let whiskerIsOpen: Bool
        /// Longest first.
        let gaps: [Gap]

        var id: String { candidate.id }
        var start: Double { candidate.waitSeconds }
        var finish: Double { candidate.totalSeconds }
        /// Finish plus the modeled penalties: the position the router ranks by.
        var scoredEnd: Double { max(finish, candidate.score) }
        var startsNow: Bool { start < 60 }
        var name: String { RouterText.profile(candidate.gpuProfile, short: true) }
    }

    let lanes: [Lane]
    /// How many lanes race for the lease; 1 is no hedge.
    let raceK: Int
    let rule: RouterTimeRule
    /// One line on why the pick wins, or on what the race does to it.
    let verdict: String

    init(estimate: RouterEstimate, query: RouterQuery) {
        let hedge = min(max(1, estimate.hedgeK ?? 1), max(1, estimate.candidates.count))
        // A tier held by quota cannot start, so it is no racer; a shortlist held whole leaves the pick alone.
        let open = estimate.candidates.prefix(hedge).indices.filter { !estimate.candidates[$0].quotaThrottled }
        let racers = hedge > 1 && !open.isEmpty ? open : [0]
        let baseline = Double(query.durationMinutes) * 60
        let lanes = estimate.candidates.enumerated().map { index, candidate in
            let spread = min(max(0, candidate.uncertainty ?? 0), 1)
            let wait = candidate.waitSeconds
            let reach = wait * (1 + spread)
            let hasWhisker = wait >= 60 && spread > 0
            return Lane(
                candidate: candidate, rank: index + 1, isRacer: racers.contains(index),
                speed: candidate.computeSeconds > 0 ? baseline / candidate.computeSeconds : nil,
                whisker: hasWhisker ? (wait * (1 - spread))...min(reach, candidate.totalSeconds) : nil,
                whiskerIsOpen: hasWhisker && reach > candidate.totalSeconds,
                gaps: Self.gaps(candidate)
            )
        }
        self.lanes = lanes
        raceK = racers.count
        rule = RouterTimeRule(covering: lanes.map(\.scoredEnd).max() ?? 0)
        verdict = Self.verdict(lanes: lanes, starter: racers.count > 1 ? Self.starter(lanes: lanes) : nil)
    }

    var winner: Lane? { lanes.first }

    /// The racer that starts first keeps the lease; every other racer is cancelled at that moment.
    var starter: Lane? {
        raceK > 1 ? Self.starter(lanes: lanes) : nil
    }

    var gunSeconds: Double? { starter?.start }

    private static func starter(lanes: [Lane]) -> Lane? {
        lanes.filter(\.isRacer).min { $0.start < $1.start }
    }

    /// One gap per node: a window that fits the whole job outranks a slice of the same node.
    private static func gaps(_ candidate: RouterCandidate) -> [Gap] {
        var gaps: [Gap] = []
        for window in candidate.backfillWindows + candidate.partialBackfillWindows {
            guard let seconds = window.windowSeconds, seconds > 0 else { continue }
            let gap = Gap(node: window.node, seconds: seconds, sliceOnly: window.sliceOnly || !window.fitsFull)
            if let node = gap.node, let seen = gaps.firstIndex(where: { $0.node == node }) {
                if gaps[seen].sliceOnly, !gap.sliceOnly || gap.seconds > gaps[seen].seconds { gaps[seen] = gap }
            } else {
                gaps.append(gap)
            }
        }
        return gaps.sorted { ($0.sliceOnly ? 1 : 0, -$0.seconds) < ($1.sliceOnly ? 1 : 0, -$1.seconds) }
    }

    private static func verdict(lanes: [Lane], starter: Lane?) -> String {
        guard let pick = lanes.first else { return "" }
        let rivals = lanes.dropFirst()
        let gap = pick.gaps.first
        let place = gap?.node.map { " on \($0)" } ?? ""
        if pick.startsNow {
            if let gap {
                let size = RouterText.duration(gap.seconds)
                return gap.sliceOnly
                    ? "Starts now in a \(size) slice\(place), until a queued peer starts."
                    : "Starts now in a \(size) idle gap\(place), before a queued peer starts."
            }
            let faster = rivals.filter { ($0.speed ?? 0) > (pick.speed ?? 0) * 1.05 }.min { $0.finish < $1.finish }
            if let faster, let speed = faster.speed, faster.finish > pick.finish {
                return "Starts now. \(faster.name) runs \(RouterText.speed(speed)) but finishes \(RouterText.duration(faster.finish - pick.finish)) later."
            }
            return rivals.isEmpty ? "Starts now on the only tier that fits." : "Starts now on the fastest tier that fits."
        }
        // The race can hand the lease to a lane the ranking did not lead with.
        if let starter, starter.id != pick.id {
            return starter.finish > pick.finish
                ? "Done \(RouterText.duration(starter.finish - pick.finish)) before \(starter.name), but \(starter.name) starts first and keeps the lease."
                : "\(starter.name) starts first and keeps the lease; its penalties rank it lower."
        }
        let pace = pick.speed.map { " at \(RouterText.speed($0))" } ?? ""
        let lead = "Waits \(RouterText.duration(pick.start)), runs \(RouterText.duration(pick.candidate.computeSeconds))\(pace)"
        if let gap {
            return "\(lead); a \(RouterText.duration(gap.seconds)) \(gap.sliceOnly ? "slice" : "idle gap") is open\(place) now."
        }
        if let open = rivals.first(where: \.startsNow) {
            return open.finish > pick.finish
                ? "\(lead): \(RouterText.duration(open.finish - pick.finish)) ahead of \(open.name), free now."
                : "\(open.name) is free now but ranks lower once its penalties count."
        }
        if let next = rivals.first {
            return next.finish > pick.finish
                ? "\(lead): \(RouterText.duration(next.finish - pick.finish)) ahead of \(next.name)."
                : "\(lead). \(next.name) ranks lower on penalties."
        }
        return "\(lead) on the only tier that fits."
    }
}

/// The router's shortlist pinned to the diorama: which districts the job
/// would be sent to, in rank order.
struct CityRoute: Equatable, Sendable {
    struct Stop: Equatable, Sendable {
        let rank: Int
        let isRacer: Bool
        /// "H200"
        let name: String
    }

    static let stopLimit = 3

    /// Keyed by lowercased GPU profile.
    let stops: [String: Stop]
    /// Nodes with an idle gap the pick could use.
    let gapNodes: Set<String>
    /// "24G · 3h"
    let question: String
    let pick: String
    let finish: String

    init?(race: RouterRace, query: RouterQuery) {
        guard let winner = race.winner else { return nil }
        stops = Dictionary(
            race.lanes.prefix(Self.stopLimit).map {
                ($0.candidate.gpuProfile.lowercased(), Stop(rank: $0.rank, isRacer: $0.isRacer, name: $0.name))
            },
            uniquingKeysWith: { first, _ in first }
        )
        gapNodes = Set(winner.gaps.compactMap(\.node))
        question = query.brief
        pick = winner.name
        finish = RouterText.duration(winner.finish)
    }

    func stop(profile: String?) -> Stop? {
        profile.flatMap { stops[$0.lowercased()] }
    }
}

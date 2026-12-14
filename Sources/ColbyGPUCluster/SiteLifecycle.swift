import CryptoKit
import Foundation

enum AbandonmentStage: Int, CaseIterable, Comparable, Sendable {
    case maintained, weathered, overgrown, derelict, reclaimed

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var removesBuildings: Bool { self >= .derelict }
}

/// Only the scheduler can report a fault. A site's idle clock and workload
/// incidents never feed back into that report.
struct SiteLifecycle: Equatable, Sendable {
    enum Occupancy: String, Codable, Sendable { case unknown, allocated, reserved, free, unavailable }

    struct Durations: Sendable {
        let weathered: TimeInterval
        let overgrown: TimeInterval
        let derelict: TimeInterval
        let reclaimed: TimeInterval

        static let standard = Self(weathered: 1_800, overgrown: 7_200, derelict: 21_600, reclaimed: 86_400)

        func stage(after seconds: TimeInterval) -> AbandonmentStage {
            if seconds >= reclaimed { return .reclaimed }
            if seconds >= derelict { return .derelict }
            if seconds >= overgrown { return .overgrown }
            if seconds >= weathered { return .weathered }
            return .maintained
        }
    }

    var health: RuinTier?
    var occupancy: Occupancy = .unknown
    var lastConfirmedBusyAt: Date?
    var lastVerifiedAt: Date?
    var verifiedIdle: TimeInterval = 0
    var abandonment: AbandonmentStage = .maintained
    var uncertain = true
}

/// A durable counter and a *non-durable* open interval. Neither app launch,
/// a change of source, nor seeing an old row again can open the far end of
/// an interval started in another session.
final class SiteLifecycleLedger {
    private struct Resource: Codable, Hashable {
        let host: String
        let device: Int?
        let type: String?

        init(_ plot: CityPlot) {
            host = plot.node.name
            device = plot.isCivic ? nil : plot.gpuIndex
            type = plot.gres?.gpuType
        }
    }

    private struct History: Codable, Equatable {
        var health: Int?
        var occupancy: SiteLifecycle.Occupancy = .unknown
        var busy: Date?
        var verified: Date?
        var idle: TimeInterval = 0
    }

    private let defaults: UserDefaults?
    private let durations: SiteLifecycle.Durations
    private let maximumGap: TimeInterval
    private var source: String?
    private var storageKey: String?
    private var history: [Resource: History] = [:]
    private var inactive: [String: [Resource: History]] = [:]
    private var open: [Resource: Date] = [:]

    init(defaults: UserDefaults? = nil, durations: SiteLifecycle.Durations = .standard,
         maximumGap: TimeInterval = 60) {
        self.defaults = defaults
        self.durations = durations
        self.maximumGap = maximumGap
    }

    func interrupt() { open.removeAll(keepingCapacity: true) }

    private func select(_ clusterID: String) {
        guard source != clusterID else { return }
        interrupt()
        if let defaults {
            // Source identities can include private socket paths or URLs.
            let key = "city.site-history.v1." + Data(SHA256.hash(data: Data(clusterID.utf8))).base64EncodedString()
            storageKey = key
            history = defaults.data(forKey: key).flatMap {
                try? PropertyListDecoder().decode([Resource: History].self, from: $0)
            } ?? [:]
        } else {
            if let source { inactive[source] = history }
            history = inactive.removeValue(forKey: clusterID) ?? [:]
        }
        source = clusterID
    }

    /// Only new scheduler evidence earns time; telemetry alone cannot move
    /// this clock. A missing or unreadable device breaks adjacency as well.
    func reconcile(scape: CityScape, observation: WorldObservation, clusterID: String,
                   date: Date) -> [String: SiteLifecycle] {
        select(clusterID)
        let snapshot = observation.snapshot
        let coverage = snapshot.coverage
        let stamp = min(snapshot.generatedAt, coverage?["nodes"]?.observedAt ?? snapshot.generatedAt,
                        coverage?["jobs"]?.observedAt ?? snapshot.generatedAt)
        let schedulerFresh = !snapshot.hasMissingHubSchedulerData
            && RefreshLoopPolicy.isCurrent(snapshot.generatedAt, at: date, maximumAge: maximumGap)
            && RefreshLoopPolicy.isCurrent(stamp, at: date, maximumAge: maximumGap)
            && (coverage?["nodes"]?.observedAt ?? stamp) <= date.addingTimeInterval(5)
            && (coverage?["jobs"]?.observedAt ?? stamp) <= date.addingTimeInterval(5)
        let reservationCoverage = coverage?["reservations"]
        let reservationGap = reservationCoverage.map {
            $0.status != .complete || $0.observedAt.map {
                !RefreshLoopPolicy.isCurrent($0, at: date, maximumAge: maximumGap)
            } != false
        } ?? false
        let leaseGap = snapshot.incomplete.contains("leases.leases")
        let telemetry = observation.telemetry.isEmpty ? snapshot.telemetry ?? .empty : observation.telemetry
        let measured = telemetry.freshness(at: date) == .fresh
        let leases = CityLeaseLedger(observation: observation, allocations: scape.allocations, at: date).protectedPlotIDs
        var reserved = snapshot.reservationNodes.map { Set($0.values.joined()) } ?? []
        func reportedHosts(_ nodes: [ClusterNode]) -> Set<String> {
            var names = Set<String>(minimumCapacity: nodes.count)
            for node in nodes {
                names.insert(node.name)
                let state = node.schedulerState ?? node.state
                if state.hasSuffix("-") || state.localizedCaseInsensitiveContains("planned")
                    || state.localizedCaseInsensitiveContains("reserved") {
                    reserved.insert(node.name)
                }
            }
            return names
        }
        let hosts = reportedHosts(snapshot.nodes)
        let civicHosts = reportedHosts(snapshot.cpuNodes)
        var result: [String: SiteLifecycle] = [:]
        result.reserveCapacity(scape.plots.count)
        var nextOpen: [Resource: Date] = [:]
        var changed = false
        for plot in scape.plots {
            let key = Resource(plot)
            let old = history[key]
            var row = old ?? History()
            let node = plot.node
            let present = plot.isCivic ? civicHosts.contains(node.name) : hosts.contains(node.name)
            let current = schedulerFresh && present && stamp >= (row.verified ?? .distantPast)
            let health = RuinTier.tier(for: plot)
            var uncertain = true
            if current, node.status != .unknown || health != nil {
                let allocated = plot.mode == .lit || plot.mode == .half
                    || node.jobs.contains(where: \.holdsAllocation)
                    || (plot.isCivic && (node.cpu?.allocated ?? 0) > 0)
                let protected = leases.contains(plot.id) || reserved.contains(node.name)
                let occupancy: SiteLifecycle.Occupancy
                // A verified crash wins over allocations left in the scheduler's tables.
                if health == .collapsed { occupancy = .unavailable }
                else if allocated { occupancy = .allocated }
                else if protected { occupancy = .reserved }
                else if health != nil || plot.mode == .closed { occupancy = .unavailable }
                else if leaseGap || reservationGap || plot.mode != .vacant { occupancy = .unknown }
                else if plot.isCivic {
                    occupancy = node.cpu?.allocated == 0 && (node.cpu?.total ?? 0) > 0 ? .free : .unknown
                } else if measured, plot.gres?.used != nil, !node.gres.contains(where: { $0.profile == "mig" }),
                          let device = telemetry.nodes[node.name]?.device(at: plot.gpuIndex - 1),
                          let usage = device.utilizationPercent, (0...100).contains(usage) {
                    occupancy = .free
                } else { occupancy = .unknown }
                let wasCrashed = row.health == RuinTier.collapsed.rawValue
                let crashed = health == .collapsed
                row.health = health?.rawValue
                // The same dormant clock advances on verified idle or verified
                // down samples, but an interval cannot straddle a crash or recovery.
                if crashed != wasCrashed { row.idle = 0 }
                if occupancy != .unknown {
                    uncertain = false
                    if occupancy == .free || crashed {
                        // Host last-busy is authoritative only for a wholly idle host.
                        // A busy sibling must not continually reset a free GPU.
                        let busy = node.lastBusyAt.flatMap { !crashed && node.status == .idle && $0 <= stamp ? $0 : nil }
                        if let busy, busy > (row.busy ?? .distantPast) {
                            row.busy = busy
                            if busy > (row.verified ?? .distantPast) { row.idle = 0 }
                        }
                        if crashed == wasCrashed, let start = open[key] {
                            let elapsed = stamp.timeIntervalSince(start)
                            if elapsed > 0, elapsed <= maximumGap {
                                row.idle += stamp.timeIntervalSince(max(start, row.busy ?? start))
                            }
                        }
                        // A duplicate of the last pre-sleep poll is not a
                        // post-wake observation; it cannot reopen a gap.
                        if open[key] != nil || row.verified != stamp { nextOpen[key] = stamp }
                    } else {
                        row.idle = 0
                        if allocated { row.busy = stamp }
                    }
                    row.occupancy = occupancy
                    row.verified = stamp
                }
            }
            if row != old {
                history[key] = row
                changed = true
            }
            result[plot.id] = SiteLifecycle(health: row.health.flatMap(RuinTier.init(rawValue:)),
                                           occupancy: row.occupancy, lastConfirmedBusyAt: row.busy,
                                           lastVerifiedAt: row.verified,
                                           verifiedIdle: row.health == RuinTier.collapsed.rawValue ? 0 : row.idle,
                                           abandonment: durations.stage(after: row.idle), uncertain: uncertain)
        }
        open = nextOpen
        if changed, let defaults, let storageKey, let data = try? PropertyListEncoder().encode(history) {
            defaults.set(data, forKey: storageKey)
        }
        return result
    }
}

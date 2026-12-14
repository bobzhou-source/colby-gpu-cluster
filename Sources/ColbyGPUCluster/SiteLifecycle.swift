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
    func reconcile(scape: CityScape, observation: WorldObservation, clusterID: String, date: Date,
                   leases: CityLeaseLedger? = nil) -> [String: SiteLifecycle] {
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
        let leasedPlots = (leases ?? CityLeaseLedger(observation: observation, allocations: scape.allocations, at: date)).protectedPlotIDs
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
                let protected = leasedPlots.contains(plot.id) || reserved.contains(node.name)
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


/// Binding refers to a job's placement, not the quality of an independent hardware sample.
enum BindingConfidence: Equatable, Sendable {
    case schedulerConfirmed, deterministicEstimate, hostOnly

    var label: String {
        switch self {
        case .schedulerConfirmed: "Scheduler confirmed"
        case .deterministicEstimate: "Estimated placement"
        case .hostOnly: "Host only"
        }
    }
}

/// One relationship per job and host. Plot IDs include estimated capacity; device
/// indices include only positively identified physical devices.
struct Allocation: Equatable, Sendable {
    let jobID: String
    let host: String
    let plotIDs: [String]
    let deviceIndices: [Int]
    let binding: BindingConfidence
}

struct AllocationLedger: Equatable, Sendable {
    struct Site: Equatable, Sendable {
        let jobs: [ClusterJob]
        let mode: CityMode
        let binding: BindingConfidence
        var resource: GPUResource?
    }

    private(set) var byJobID: [String: [Allocation]] = [:]
    private(set) var sites: [String: Site] = [:]
    private(set) var plotIDsByHost: [String: [String]] = [:]
    private(set) var jobs: [ClusterJob] = []

    /// One event / link endpoint per assigned host, not per GPU in a request.
    func anchors(for jobID: String) -> [String] {
        byJobID[jobID]?.compactMap { $0.plotIDs.first } ?? []
    }

    func primaryPlotID(for jobID: String) -> String? {
        byJobID[jobID]?.first { !$0.plotIDs.isEmpty }?.plotIDs.first
    }

    init(snapshot: ClusterSnapshot, previous: AllocationLedger? = nil) {
        let nodes = (snapshot.nodes + snapshot.cpuNodes).sorted { $0.name < $1.name }
        var unique: [String: ClusterJob] = [:]
        var hosts: [String: Set<String>] = [:]
        for node in nodes {
            for job in node.jobs {
                if unique[job.id] == nil {
                    unique[job.id] = job
                    hosts[job.id] = SlurmParser.expandNodeList(job.nodeList)
                }
                hosts[job.id, default: []].insert(node.name)
            }
        }
        jobs = unique.values.filter(\.holdsAllocation).sorted { $0.id < $1.id }
        var assigned: [String: [ClusterJob]] = [:]
        for job in jobs {
            for host in hosts[job.id] ?? [] { assigned[host, default: []].append(job) }
        }
        for node in nodes {
            let ids = CityAtlasLayout.plotIDs(for: node)
            plotIDsByHost[node.name] = ids
            let active = assigned[node.name] ?? []
            if node.kind == .cpu, let id = ids.first {
                sites[id] = Site(jobs: active, mode: CivicActivity.mode(for: node), binding: .hostOnly)
                for job in active {
                    byJobID[job.id, default: []].append(Allocation(jobID: job.id, host: node.name, plotIDs: ids,
                                                                  deviceIndices: [], binding: .hostOnly))
                }
            } else {
                assign(node, ids: ids, jobs: active, previous: previous)
            }
        }
    }

    private struct Claim {
        let job: ClusterJob
        let type: String?
        let count: Int
    }

    private mutating func assign(_ node: ClusterNode, ids: [String], jobs: [ClusterJob], previous: Self?) {
        let resources = node.gres.indices.flatMap { repeatElement($0, count: max(0, node.gres[$0].count)) }
        var remaining = node.gres.map { min($0.count, max(0, $0.used ?? 0)) }
        var assignments: [Int: ClusterJob] = [:]
        var confirmed = Set<Int>()
        var exact: [Int: [ClusterJob]] = [:]
        var claims: [Claim] = []
        func matches(_ type: String?, _ index: Int) -> Bool {
            guard let type, !type.isEmpty else { return true }
            let resource = node.gres[resources[index]]
            return resource.gpuType.caseInsensitiveCompare(type) == .orderedSame
                || resource.profile.caseInsensitiveCompare(type) == .orderedSame
                || (resource.profile != "other" && resource.profile != "mig"
                    && GPUHardwareProfile.lookup(type).profile == resource.profile)
        }
        for job in jobs {
            if let devices = job.allocatedGPUs?[node.name] {
                for device in devices {
                    if let index = device.index {
                        if ids.indices.contains(index), matches(device.type, index) {
                            exact[index, default: []].append(job)
                        }
                    } else {
                        claims.append(Claim(job: job, type: device.type, count: 1))
                    }
                }
            } else if let requests = job.gpuRequests {
                for request in requests where request.count > 0 {
                    claims.append(Claim(job: job, type: request.type, count: request.count))
                }
            } else if job.queueKind == .gpu {
                // A host attachment gives the job one representative site, never
                // the entire host. Unaccounted-for capacity remains anonymous.
                claims.append(Claim(job: job, type: nil, count: 1))
            }
        }
        for (index, owners) in exact {
            let resource = resources[index]
            remaining[resource] -= 1
            // Conflicting physical claims still occupy capacity but identify no single owner.
            if owners.count == 1 {
                assignments[index] = owners[0]
                confirmed.insert(index)
            }
        }
        // Constrained requests get first choice. Keep surviving claims before
        // allocating free slots, even when the aggregate usage count shrinks.
        claims.sort { ($0.type == nil ? 1 : 0, $0.job.id, $0.type ?? "") < ($1.type == nil ? 1 : 0, $1.job.id, $1.type ?? "") }
        var needed = claims.map(\.count)
        for retaining in [true, false] {
            if retaining && previous == nil { continue }
            for (offset, claim) in claims.enumerated() where needed[offset] > 0 {
                for index in ids.indices {
                    let resource = resources[index]
                    guard remaining[resource] > 0, assignments[index] == nil, exact[index] == nil,
                          !retaining || previous?.sites[ids[index]]?.jobs.first?.id == claim.job.id,
                          matches(claim.type, index) else { continue }
                    assignments[index] = claim.job
                    remaining[resource] -= 1
                    needed[offset] -= 1
                    if needed[offset] == 0 { break }
                }
            }
        }
        var indicesByJob: [String: [Int]] = [:]
        for (index, id) in ids.enumerated() {
            let resource = resources[index]
            let job = assignments[index]
            if let job { indicesByJob[job.id, default: []].append(index) }
            let occupied = job != nil || exact[index] != nil || remaining[resource] > 0
            if job == nil, exact[index] == nil, occupied { remaining[resource] -= 1 }
            let mode: CityMode
            if node.status == .drain { mode = .closed }
            else if node.status == .unknown { mode = .unknown }
            else if occupied { mode = .lit }
            else { mode = node.gres[resource].used == nil ? .unknown : .vacant }
            let confidence: BindingConfidence = confirmed.contains(index) ? .schedulerConfirmed
                : job == nil ? .hostOnly : .deterministicEstimate
            sites[id] = Site(jobs: job.map { [$0] } ?? [], mode: mode, binding: confidence, resource: node.gres[resource])
        }
        for job in jobs {
            let indices = indicesByJob[job.id] ?? []
            let devices = indices.filter(confirmed.contains)
            let confidence: BindingConfidence = indices.isEmpty ? .hostOnly
                : devices.count == indices.count ? .schedulerConfirmed : .deterministicEstimate
            byJobID[job.id, default: []].append(Allocation(jobID: job.id, host: node.name, plotIDs: indices.map { ids[$0] },
                                                          deviceIndices: devices, binding: confidence))
        }
    }
}


/// The same active row, placement and warning policy feed lifecycle, map and events.
struct CityLeaseLedger: Sendable {
    struct Entry: Sendable {
        let row: HarnessLeaseRow
        let plotID: String?
        let hasSuccessor: Bool

        var isAcquiring: Bool {
            switch row.state?.lowercased() {
            case "acquiring", "pending", "submitted": true
            default: false
            }
        }

        func warning(at date: Date) -> Date? {
            guard !hasSuccessor, let expiry = row.expiresAt,
                  (0...CityLeaseLedger.warningWindow).contains(expiry.timeIntervalSince(date)), expiry > date else { return nil }
            return expiry
        }
    }

    static let warningWindow: TimeInterval = 1_800
    static let empty = Self()
    private(set) var entries: [String: Entry] = [:]
    private(set) var protectedPlotIDs: Set<String> = []

    private init() {}

    func nextBoundary(after date: Date) -> Date? {
        entries.values.lazy.compactMap { entry -> Date? in
            guard let expiry = entry.row.expiresAt, expiry > date else { return nil }
            let warning = expiry.addingTimeInterval(-Self.warningWindow)
            return !entry.hasSuccessor && warning > date ? warning : expiry
        }.min()
    }

    private static let inactive: Set<String> = [
        "closed", "completed", "expired", "failed", "cancelled", "canceled", "retired", "released", "terminal",
    ]

    private static func activeRows(in observation: WorldObservation, at date: Date) -> [String: HarnessLeaseRow] {
        var rows: [String: HarnessLeaseRow] = [:]
        var closed = Set((observation.snapshot.staleLeases ?? []).map(\.id))
        for row in HarnessLeaseRow.rows(leases: observation.harness, board: observation.board) {
            if row.isStale { closed.insert(row.id) }
            rows[row.id] = row
        }
        for lease in observation.snapshot.leases ?? [] {
            var row = rows[lease.id] ?? HarnessLeaseRow(id: lease.id)
            row.jobID = lease.jobID ?? row.jobID
            row.profile = lease.profile ?? row.profile
            row.node = lease.node ?? row.node
            row.state = lease.state
            row.expiresAt = lease.expiresAt ?? row.expiresAt
            rows[lease.id] = row
        }
        for event in observation.hubEvents {
            guard let id = event.leaseID else { continue }
            if event.type == .leaseClosed { closed.insert(id) }
            guard event.type == .leaseExpiring else { continue }
            var row = rows[id] ?? HarnessLeaseRow(id: id)
            row.node = row.node ?? event.node
            row.profile = row.profile ?? event.profile
            row.jobID = row.jobID ?? event.jobID
            row.state = row.state ?? event.state
            row.expiresAt = row.expiresAt ?? event.expiresAt ?? event.remainingSeconds.map {
                (event.observedAt ?? observation.snapshot.generatedAt).addingTimeInterval(Double($0))
            }
            rows[id] = row
        }
        return rows.filter { id, row in
            !closed.contains(id) && !inactive.contains(row.state?.lowercased() ?? "")
                && row.expiresAt.map { $0 > date } != false
        }
    }

    private static func successors(in observation: WorldObservation) -> Set<String> {
        var ids = Set<String>()
        for lease in observation.snapshot.leases ?? [] where lease.successorJobID?.isEmpty == false { ids.insert(lease.id) }
        for lease in observation.harness?.leases ?? [] where lease.successorJobID?.isEmpty == false { ids.insert(lease.id) }
        return ids
    }

    init(observation: WorldObservation, allocations: AllocationLedger, at date: Date) {
        let rows = Self.activeRows(in: observation, at: date)
        guard !rows.isEmpty else { return }
        let successors = Self.successors(in: observation)
        // Job-backed rows reserve their actual sites first. Independent host-only
        // leases share neither a warning clock nor a placement if capacity permits.
        let ordered = rows.values.sorted {
            let left = $0.jobID.flatMap { allocations.primaryPlotID(for: $0) } != nil
            let right = $1.jobID.flatMap { allocations.primaryPlotID(for: $0) } != nil
            return left == right ? $0.id < $1.id : left
        }
        for row in ordered {
            let assigned = row.jobID.flatMap { allocations.byJobID[$0] } ?? []
            let known = row.node.map(SlurmParser.expandNodeList) ?? []
            let hosts = known.isEmpty ? Set(assigned.map(\.host)) : known
            let mapped = assigned.filter { hosts.isEmpty || hosts.contains($0.host) }.flatMap(\.plotIDs)
            var anchor = mapped.first
            if !mapped.isEmpty {
                protectedPlotIDs.formUnion(mapped)
            } else {
                let candidates = hosts.sorted().flatMap { allocations.plotIDsByHost[$0] ?? [] }.filter { id in
                    guard let profile = row.profile, let resource = allocations.sites[id]?.resource else { return true }
                    return resource.profile.caseInsensitiveCompare(profile) == .orderedSame
                        || resource.gpuType.caseInsensitiveCompare(profile) == .orderedSame
                }
                // Prefer a not-yet-protected site, then anonymous lit capacity, then vacant.
                func rank(_ id: String) -> Int {
                    let site = allocations.sites[id]
                    let use = site?.mode == .lit && site?.jobs.isEmpty == true ? 0 : site?.mode == .vacant ? 1 : 2
                    return use + (protectedPlotIDs.contains(id) ? 3 : 0)
                }
                anchor = candidates.min { rank($0) < rank($1) }
                if let anchor { protectedPlotIDs.insert(anchor) }
            }
            entries[row.id] = Entry(row: row, plotID: anchor, hasSuccessor: successors.contains(row.id))
        }
    }
}


struct WorldObservation: Equatable, Sendable {
    var snapshot: ClusterSnapshot
    var telemetry: GPUTelemetrySnapshot = .empty
    var harness: HarnessLeaseStatus? = nil
    var board: BoardBrief? = nil
    var hubEvents: [HubWatchEvent] = []
    var router: RouterState? = nil

    /// The poll timestamp itself isn't an observed edge.
    func hasSameContent(as previous: WorldObservation) -> Bool {
        var current = self
        current.snapshot.generatedAt = previous.snapshot.generatedAt
        return current == previous
    }
}

struct StampedWorldEvent: Equatable, Sendable {
    let event: ClusterWorldEvent
    let date: Date
}

enum ClusterWorldEvent: Equatable, Sendable {
    case jobQueued(job: PendingJob)
    case jobStarted(job: ClusterJob, plotIDs: [String], fromQueue: Bool, isOwn: Bool)
    case jobCompleted(job: ClusterJob, plotIDs: [String], confirmed: Bool, isOwn: Bool, celebrate: Bool)
    case jobFailedOrCancelled(job: ClusterJob, plotIDs: [String], state: String)
    case departedUnknown(job: ClusterJob, plotIDs: [String])
    case nodeThermalHot(plotID: String, tempC: Double, utilPct: Double?)
    case leaseAcquired(leaseID: String, plotID: String?)
    case nodeStateChanged(plotID: String, from: NodeStatus, to: NodeStatus, stateLabel: String)
    case leaseExpiring(leaseID: String, plotID: String?, remainingSeconds: Int)
    case weatherTierChanged(from: WeatherTier, to: WeatherTier)

    private var rawState: String? {
        guard case let .nodeStateChanged(_, _, _, label) = self else { return nil }
        return label.lowercased().replacingOccurrences(of: " ", with: "_")
    }

    var isDrain: Bool {
        switch rawState {
        case "drain", "draining", "drained", "drng", "drned": true
        default: false
        }
    }

    var isDown: Bool { rawState == "down" || rawState == "not_responding" }
    var isMaint: Bool { rawState == "maint" || rawState == "maintenance" }

    var isRecovery: Bool {
        guard case let .nodeStateChanged(_, from, to, _) = self else { return false }
        return from == .drain && to != .drain && to != .unknown
    }

    static func diff(previous: WorldObservation?, current: WorldObservation,
                     previousTier: WeatherTier, currentTier: WeatherTier, identity: ClusterIdentity,
                     at date: Date, previousAt: Date? = nil, previousAllocations: AllocationLedger? = nil,
                     currentAllocations: AllocationLedger? = nil, previousLeases: CityLeaseLedger? = nil,
                     currentLeases: CityLeaseLedger? = nil) -> [Self] {
        guard let previous else { return [] }
        let oldSnapshot = previous.snapshot
        let snapshot = current.snapshot
        let oldPending = Set(oldSnapshot.pending.lazy.map(\.id)).union(oldSnapshot.cpuPending.lazy.map(\.id))
        let newPending = Set(snapshot.pending.lazy.map(\.id)).union(snapshot.cpuPending.lazy.map(\.id))
        let oldNodes = Self.nodes(in: oldSnapshot)
        let newNodes = Self.nodes(in: snapshot)
        let oldLedger = previousAllocations ?? AllocationLedger(snapshot: oldSnapshot)
        let newLedger = currentAllocations ?? AllocationLedger(snapshot: snapshot, previous: oldLedger)
        let oldJobs = Dictionary(uniqueKeysWithValues: oldLedger.jobs.map { ($0.id, $0) })
        let currentIDs = Set(newLedger.jobs.map(\.id))
        var events: [Self] = []

        var queued = oldPending
        for job in snapshot.pending where queued.insert(job.id).inserted { events.append(.jobQueued(job: job)) }
        for job in snapshot.cpuPending where queued.insert(job.id).inserted { events.append(.jobQueued(job: job)) }

        for job in newLedger.jobs where job.state == "RUNNING" && oldJobs[job.id]?.state != "RUNNING" {
            events.append(.jobStarted(job: job, plotIDs: newLedger.anchors(for: job.id),
                                      fromQueue: oldPending.contains(job.id), isOwn: identity.isOwn(job.user)))
        }

        let canInferExit = !snapshot.hasMissingHubSchedulerData && snapshot.jobsScope == oldSnapshot.jobsScope
            && (snapshot.queuePublished || !oldSnapshot.queuePublished)
        var terminalByJob: [String: String]?
        for job in oldLedger.jobs where !newPending.contains(job.id) {
            let id = job.id
            guard let assigned = oldLedger.byJobID[id], !currentIDs.contains(id) else { continue }
            if terminalByJob == nil { terminalByJob = Self.terminalStates(in: current) }
            let terminal = terminalByJob?[id]
            let plots = oldLedger.anchors(for: id)
            if terminal == "COMPLETED" {
                events.append(.jobCompleted(job: job, plotIDs: plots, confirmed: true,
                                            isOwn: identity.isOwn(job.user), celebrate: true))
            } else if let terminal {
                events.append(.jobFailedOrCancelled(job: job, plotIDs: plots, state: terminal))
            } else if canInferExit, assigned.allSatisfy({ allocation in
                guard let node = newNodes[allocation.host] else { return false }
                return node.status != .unknown
            }) {
                events.append(.departedUnknown(job: job, plotIDs: plots))
            }
        }

        let priorDate = previousAt ?? oldSnapshot.generatedAt
        let freshTelemetry = current.telemetry.freshness(at: date) == .fresh
        let previousHasReading = previous.telemetry.freshness(at: priorDate) == .fresh
        for name in newNodes.keys.sorted() {
            guard let node = newNodes[name] else { continue }
            let ids = newLedger.plotIDsByHost[name] ?? []
            if let old = oldNodes[name], old.status != node.status || old.state != node.state || old.stateLabel != node.stateLabel {
                for id in ids {
                    events.append(.nodeStateChanged(plotID: id, from: old.status, to: node.status, stateLabel: node.stateLabel))
                }
            }
            if freshTelemetry, let telemetry = current.telemetry.nodes[name], node.kind == .gpu,
               !node.gres.contains(where: { $0.profile == "mig" }) {
                for (index, id) in ids.enumerated() {
                    guard let device = telemetry.device(at: index), let temp = device.temperatureCelsius,
                          temp >= ClusterMood.hotTemperatureCelsius else { continue }
                    if previousHasReading, let prior = previous.telemetry.nodes[name]?.device(at: index)?.temperatureCelsius,
                       prior >= ClusterMood.hotTemperatureCelsius { continue }
                    events.append(.nodeThermalHot(plotID: id, tempC: temp, utilPct: device.utilizationPercent))
                }
            }
        }

        let before = previousLeases ?? CityLeaseLedger(observation: previous, allocations: oldLedger, at: priorDate)
        let after = currentLeases ?? CityLeaseLedger(observation: current, allocations: newLedger, at: date)
        for id in after.entries.keys.sorted() {
            guard let entry = after.entries[id] else { continue }
            let old = before.entries[id]
            if !entry.isAcquiring, old == nil || old?.isAcquiring == true {
                events.append(.leaseAcquired(leaseID: id, plotID: entry.plotID))
            }
            if let expiry = entry.warning(at: date), old?.warning(at: priorDate) == nil {
                events.append(.leaseExpiring(leaseID: id, plotID: entry.plotID,
                                             remainingSeconds: Int(expiry.timeIntervalSince(date))))
            }
        }
        if previousTier != currentTier { events.append(.weatherTierChanged(from: previousTier, to: currentTier)) }
        return events
    }

    private static func nodes(in snapshot: ClusterSnapshot) -> [String: ClusterNode] {
        var nodes: [String: ClusterNode] = [:]
        for node in snapshot.nodes { nodes[node.name] = node }
        for node in snapshot.cpuNodes { nodes[node.name] = node }
        return nodes
    }

    private static func terminalState(_ raw: String?) -> String? {
        guard let state = raw?.uppercased().split(whereSeparator: { $0 == "+" || $0.isWhitespace }).first else { return nil }
        switch state {
        case "COMPLETED", "FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "PREEMPTED", "NODE_FAIL": return String(state)
        default: return nil // The hub's GONE is an observation, not a scheduler outcome.
        }
    }

    private static func terminalStates(in observation: WorldObservation) -> [String: String] {
        var result: [String: String] = [:]
        func record(_ id: String?, _ state: String?) {
            guard let id, let state = terminalState(state) else { return }
            result[id] = state
        }
        for node in observation.snapshot.nodes + observation.snapshot.cpuNodes {
            for job in node.jobs where !job.holdsAllocation { record(job.id, job.state) }
        }
        for lease in observation.harness?.leases ?? [] { record(lease.jobID, lease.schedulerState) }
        for lease in observation.snapshot.leases ?? [] { record(lease.jobID, lease.jobState) }
        for lease in observation.snapshot.staleLeases ?? [] { record(lease.jobID, lease.jobState) }
        for event in observation.hubEvents where event.type == .jobTerminal { record(event.jobID, event.state) }
        return result
    }

}


/// Observation-clock state, not a frame counter. The same sample may be
/// presented hundreds of times or revisited after an unrelated queue update.
struct CityStallEvidence: Sendable {
    private struct Run: Sendable {
        let jobID: String
        let startTime: Date?
        let first: Date
        var last: Date
        var count: Int
        var stalled: Bool
    }

    private var runs: [String: Run] = [:]
    private(set) var stalledPlotIDs = Set<String>()

    mutating func observe(scape: CityScape, mood: ClusterMood, telemetry: GPUTelemetrySnapshot, date: Date) {
        guard telemetry.freshness(at: date) == .fresh, let sample = telemetry.sampledAt else {
            runs.removeAll(keepingCapacity: true)
            stalledPlotIDs.removeAll(keepingCapacity: true)
            return
        }
        var next: [String: Run] = [:]
        stalledPlotIDs.removeAll(keepingCapacity: true)
        for plot in scape.plots where !plot.isCivic && plot.mode == .lit {
            // An inferred ordinal on a shared host is not a job-to-device join.
            guard plot.bindingConfidence == .schedulerConfirmed || plot.gpuCount == 1,
                  let job = plot.node.jobs.first, job.state == "RUNNING",
                  let slot = mood.slotTelemetry(plotID: plot.id), slot.isDeviceReading,
                  let value = slot.utilizationPercent, (0...100).contains(value) else { continue }
            var run: Run
            if let prior = runs[plot.id], prior.jobID == job.id, prior.startTime == job.startTime, sample >= prior.last,
               sample.timeIntervalSince(prior.last) <= GPUTelemetrySnapshot.freshWindow {
                run = prior
                if sample > prior.last {
                    // Enter after sustained <10%; clear only on recovery to 20%.
                    guard value < (prior.stalled ? 20 : 10) else { continue }
                    run.last = sample
                    run.count += 1
                    run.stalled = run.count >= 3 && sample.timeIntervalSince(run.first) >= 30
                }
            } else {
                guard value < 10 else { continue }
                run = Run(jobID: job.id, startTime: job.startTime, first: sample, last: sample, count: 1, stalled: false)
            }
            next[plot.id] = run
            if run.stalled { stalledPlotIDs.insert(plot.id) }
        }
        runs = next
    }
}


/// Live scheduler and hardware facts translated to plot, route and queue IDs once
/// per observation. Rendering assigns a pose to these facts, not new policy.
struct CityTelemetryDirectives: Equatable, Sendable {
    enum VRAMBand: Equatable, Sendable {
        case normal, warm, critical
    }

    struct Lease: Equatable, Sendable, Identifiable {
        let id: String
        let jobLabel: String?
        let purpose: String?
        let owner: String?
        var state: String?
    }

    struct Plot: Equatable, Sendable {
        var vramFraction: Double?
        var vramBand: VRAMBand? {
            vramFraction.map { $0 >= 0.90 ? .critical : $0 >= 0.60 ? .warm : .normal }
        }
        var utilizationPercent: Double?
        var temperatureCelsius: Double?
        var powerWattsPerDevice: Double?
        var isHostReading = false
        var isStalled = false
        var freeingSoonSeconds: Int?
        var tierSoonestFreeSeconds: Int?
        var routerReleaseSeconds: Double?
        var routerQuotaReason: String?
        var isOwn = false
        var isStale = false
        var leases: [Lease] = []
    }

    struct Link: Equatable, Sendable {
        let jobID: String
        let sourcePlotID: String
        let destinationPlotID: String
    }

    struct QueueCue: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case dependency, reservation, blocked }

        let kind: Kind
        let targetPlotIDs: [String]
        let reason: String
        let isQuota: Bool
        var startEstimate: Date?
    }

    let plots: [String: Plot]
    let links: [Link]
    /// Keys are scheduler job IDs, shared by queued vehicles and campers.
    let queue: [String: QueueCue]
    let nextLeaseExpiry: Date?

    static let empty = Self(plots: [:], links: [], queue: [:], nextLeaseExpiry: nil)

    subscript(plotID: String) -> Plot? { plots[plotID] }

    static func make(scape: CityScape, mood: ClusterMood, telemetry: GPUTelemetrySnapshot, date: Date,
                     observation: WorldObservation?, identity: ClusterIdentity, stalledPlotIDs: Set<String> = [],
                     leases: CityLeaseLedger? = nil) -> Self {
        guard !scape.plots.isEmpty || observation != nil else { return .empty }
        let freshness = telemetry.freshness(at: date)
        let allocations = scape.allocations
        var links: [Link] = []
        var runningIDs = Set<String>()
        for job in allocations.jobs where job.state == "RUNNING" {
            let ids = allocations.anchors(for: job.id)
            runningIDs.insert(job.id)
            for (source, destination) in zip(ids, ids.dropFirst()) {
                links.append(.init(jobID: job.id, sourcePlotID: source, destinationPlotID: destination))
            }
        }

        var queue: [String: QueueCue] = [:]
        if let snapshot = observation?.snapshot {
            for job in snapshot.gpuPending + snapshot.allCPUPending {
                let reasonKey = job.reason.trimmingCharacters(in: CharacterSet(charactersIn: " ()")).lowercased()
                let isQuota = reasonKey.hasPrefix("assocgrp") || reasonKey.hasPrefix("qosgrp")
                    || reasonKey.hasPrefix("assocmax") || reasonKey.hasPrefix("qosmax")
                guard let kind = queueKind(reasonKey, isQuota: isQuota) else { continue }
                var targets = Set<String>()
                switch kind {
                case .dependency:
                    for parent in dependencyJobIDs(job.dependency ?? job.reason) where runningIDs.contains(parent) {
                        targets.formUnion(allocations.anchors(for: parent))
                    }
                case .reservation:
                    var hosts = Set<String>()
                    for name in job.reservation?.split(separator: ",") ?? [] {
                        if let assigned = snapshot.reservationNodes?[name.trimmingCharacters(in: .whitespaces)] {
                            hosts.formUnion(assigned)
                        }
                    }
                    if hosts.isEmpty, let assigned = job.nodeList { hosts = SlurmParser.expandNodeList(assigned) }
                    targets.formUnion(hosts.compactMap { host in
                        guard let sites = allocations.plotIDsByHost[host] else { return nil }
                        return sites.first { allocations.sites[$0]?.mode == .lit } ?? sites.first
                    })
                case .blocked:
                    break
                }
                queue[job.id] = QueueCue(kind: kind, targetPlotIDs: targets.sorted(),
                                         reason: job.reason, isQuota: isQuota, startEstimate: job.startEstimate)
            }
        }

        let ledger = leases ?? observation.map { CityLeaseLedger(observation: $0, allocations: allocations, at: date) } ?? .empty
        let (leasesByPlot, nextExpiry) = liveLeases(ledger, at: date)
        var soonestByTier: [GPUTier: Int] = [:]
        for section in observation?.snapshot.tierSections ?? [] { soonestByTier[section.tier] = section.soonestFreeSeconds }
        let routes = Dictionary((observation?.router?.estimate.candidates ?? []).map {
            ($0.gpuProfile.lowercased(), $0)
        }, uniquingKeysWith: { first, _ in first })
        var plots: [String: Plot] = [:]
        plots.reserveCapacity(scape.plots.count)
        for plot in scape.plots {
            var reading = Plot()
            reading.leases = leasesByPlot[plot.id] ?? []
            let ownsLease = reading.leases.contains { $0.owner.map(identity.isOwn) == true }
            reading.isOwn = ownsLease || mood.nodesByPlotID[plot.id]?.hasOwnJob == true
            if !plot.isCivic {
                let sample = telemetry.nodes[plot.node.name]
                reading.isStale = freshness == .stale && sample?.reading(for: plot) != nil
                if freshness == .fresh, let slot = mood.slotTelemetry(plotID: plot.id) {
                    reading.isHostReading = !slot.isDeviceReading
                    reading.vramFraction = memoryFraction(used: slot.memoryUsedMiB, total: slot.memoryTotalMiB)
                    reading.temperatureCelsius = slot.temperatureCelsius
                    reading.utilizationPercent = slot.utilizationPercent
                    reading.powerWattsPerDevice = slot.powerWattsPerDevice
                    reading.isStalled = stalledPlotIDs.contains(plot.id)
                }
                if plot.mode == .lit {
                    reading.freeingSoonSeconds = plot.node.jobs.lazy.filter(\.isFreeingSoon).compactMap(\.remainingSeconds).min()
                }
                let profile = plot.gres?.profile ?? plot.node.profile
                if let tier = GPUTier(rawValue: profile) { reading.tierSoonestFreeSeconds = soonestByTier[tier] }
                if let candidate = routes[profile.lowercased()] {
                    reading.routerReleaseSeconds = candidate.releaseSeconds
                    if candidate.quotaThrottled { reading.routerQuotaReason = candidate.quotaReason ?? "Quota throttled" }
                }
            }
            plots[plot.id] = reading
        }
        return Self(plots: plots, links: links, queue: queue, nextLeaseExpiry: nextExpiry)
    }

    private static func liveLeases(_ ledger: CityLeaseLedger, at date: Date) -> ([String: [Lease]], Date?) {
        var result: [String: [Lease]] = [:]
        var nextExpiry: Date?
        for id in ledger.entries.keys.sorted() {
            guard let entry = ledger.entries[id], let plotID = entry.plotID else { continue }
            let row = entry.row
            guard row.expiresAt.map({ $0 > date }) != false else { continue }
            result[plotID, default: []].append(Lease(id: id, jobLabel: row.jobLabel, purpose: row.purpose,
                                                      owner: row.owner, state: row.state))
            if let expiry = row.expiresAt { nextExpiry = min(nextExpiry ?? expiry, expiry) }
        }
        return (result, nextExpiry)
    }

    private static func memoryFraction(used: Double?, total: Double?) -> Double? {
        guard let used, let total, used.isFinite, total.isFinite, used >= 0, total > 0 else { return nil }
        return min(1, used / total)
    }

    private static func queueKind(_ key: String, isQuota: Bool) -> QueueCue.Kind? {
        if key.hasPrefix("dependency") { return .dependency }
        if key.hasPrefix("reservation") || key.hasPrefix("begintime") { return .reservation }
        if key.hasPrefix("reqnodenotavail") || key.hasPrefix("partitiondown") || isQuota {
            return .blocked
        }
        return nil
    }

    /// Slurm `%E`: `afterok:123,afterany:456:789`/`?` clauses, optional
    /// array IDs, and parenthesized dependency status in newer Slurm versions.
    private static func dependencyJobIDs(_ expression: String) -> [String] {
        expression.split(whereSeparator: { $0 == "," || $0 == "?" }).flatMap { clause in
            let parts = clause.split(separator: ":")
            let kind = parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard kind.hasPrefix("after") || kind == "before" || kind == "corresponding" || kind == "dependency" else {
                return [String]()
            }
            return parts.dropFirst().compactMap { token in
                let token = token.trimmingCharacters(in: .whitespaces)
                let id = token.prefix { $0.isASCII && ($0.isNumber || $0 == "_" || $0 == ".") }
                return id.first?.isNumber == true ? String(id) : nil
            }
        }
    }
}


/// Cluster weather band. Higher raw values are rougher.
enum WeatherTier: Int, CaseIterable, Equatable, Comparable, Sendable {
    case calm, active, surge, storm

    static func < (lhs: WeatherTier, rhs: WeatherTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct SlotTelemetry: Sendable, Equatable {
    let isDeviceReading: Bool
    let utilizationPercent: Double?
    let temperatureCelsius: Double?
    let powerDrawWatts: Double?
    let memoryUsedMiB: Double?
    let memoryTotalMiB: Double?
    private let deviceCount: Int
    var powerWattsPerDevice: Double? { powerDrawWatts.map { $0 / Double(max(1, deviceCount)) } }

    init(device: GPUDeviceTelemetry) {
        isDeviceReading = true
        deviceCount = 1
        utilizationPercent = device.utilizationPercent
        temperatureCelsius = device.temperatureCelsius
        powerDrawWatts = device.powerDrawWatts
        memoryUsedMiB = device.memoryUsedMiB
        memoryTotalMiB = device.memoryTotalMiB
    }

    init(node: GPUNodeTelemetry) {
        isDeviceReading = false
        deviceCount = node.deviceCount
        utilizationPercent = node.utilizationPercent
        temperatureCelsius = node.temperatureCelsius
        powerDrawWatts = node.powerDrawWatts
        memoryUsedMiB = node.memoryUsedMiB
        memoryTotalMiB = node.memoryTotalMiB
    }
}

/// A site-local reading. Logical slices and unindexed hardware can carry an
/// explicitly host-scoped sample, never a neighboring device's measurements.
struct NodeMood: Sendable, Equatable {
    let plotID: String
    let nodeName: String
    let gpuTier: GPUTier
    /// Allocated GPU fraction for this node, or the civic CPU fraction. 0...1.
    let load: Double
    /// Fresh telemetry utilization in 0...1. Nil when the sample is missing or not fresh.
    let utilization: Double?
    fileprivate let slotTelemetry: SlotTelemetry?
    var temperatureCelsius: Double? { slotTelemetry?.temperatureCelsius }
    var slotUtilizationFraction: Double? { slotTelemetry?.utilizationPercent.map { $0 / 100 } ?? utilization }
    var powerDrawWatts: Double? { slotTelemetry?.powerDrawWatts }
    var memoryUsedMiB: Double? { slotTelemetry?.memoryUsedMiB }
    var memoryTotalMiB: Double? { slotTelemetry?.memoryTotalMiB }
    var powerWattsPerDevice: Double? { slotTelemetry?.powerWattsPerDevice }
    let hasOwnJob: Bool
    let isHot: Bool
    let isDrained: Bool
    let hasDome: Bool
    let runningJobs: Int
}

/// Cluster weather derived at scheduler or telemetry ingress.
struct ClusterMood: Sendable, Equatable {
    let load: Double
    let pendingGPU: Int
    let pendingCPU: Int
    let tier: WeatherTier
    /// 0...1 gust, monotonic in both tier and load.
    let wind: Double
    let nodesByPlotID: [String: NodeMood]
    /// Civic plots only, 0...1. Missing fraction is stored as 0.
    let cpuLoadByPlotID: [String: Double]
    let ownJobPlotIDs: [String]
    let activePlotIDs: [String]
    let drainedPlotIDs: [String]

    static let hotTemperatureCelsius = 72.0

    /// Storm wins over surge, surge over active. Pending GPU can promote a tier
    /// without the allocation fraction moving.
    static func tier(load: Double, pendingGPU: Int) -> WeatherTier {
        let load = load.isFinite ? min(1, max(0, load)) : 0
        let pending = max(0, pendingGPU)
        if load >= 0.90 || pending >= 6 { return .storm }
        if load >= 0.75 || pending >= 3 { return .surge }
        if load >= 0.35 { return .active }
        return .calm
    }

    /// Gust in 0...1. Bands do not overlap, so a higher tier is always windier
    /// than a lower one at the same load, and a higher load is windier inside a tier.
    static func wind(tier: WeatherTier, load: Double) -> Double {
        let clamped = load.isFinite ? min(1, max(0, load)) : 0
        switch tier {
        case .calm: return 0.08 + 0.16 * clamped
        case .active: return 0.32 + 0.18 * clamped
        case .surge: return 0.58 + 0.16 * clamped
        case .storm: return 0.82 + 0.18 * clamped
        }
    }

    static func build(
        scape: CityScape,
        identity: ClusterIdentity,
        telemetry: GPUTelemetrySnapshot,
        pendingGPU: Int,
        pendingCPU: Int,
        now: Date,
        vitals: ClusterVitals? = nil
    ) -> ClusterMood {
        let load = (vitals ?? ClusterVitals.build(scape: scape, pendingCount: pendingGPU)).allocationFraction
        let tier = tier(load: load, pendingGPU: pendingGPU)
        let readings = telemetry.freshness(at: now) == .fresh ? telemetry.nodes : [:]
        var nodes: [String: NodeMood] = [:]
        nodes.reserveCapacity(scape.plots.count)
        var cpuLoad: [String: Double] = [:]
        if !scape.plots.isEmpty {
            cpuLoad.reserveCapacity(min(scape.plots.count, 32))
        }
        var ownIDs: [String] = []
        var activeIDs: [String] = []
        var drainedIDs: [String] = []
        for plot in scape.plots {
            let node = plot.node
            let gpuTier: GPUTier = plot.isCivic ? .other : (GPUTier(rawValue: plot.gres?.profile ?? node.profile) ?? .other)
            let nodeLoad: Double
            if plot.isCivic {
                nodeLoad = clampedUnit(CivicActivity.fraction(for: node.cpu) ?? 0)
                cpuLoad[plot.id] = nodeLoad
            } else {
                nodeLoad = gpuAllocation(node)
            }
            let slot = readings[node.name]?.reading(for: plot)
            let utilization = telemetryUnit(slot?.utilizationPercent)
            let hot = !plot.isCivic && ((slot?.temperatureCelsius ?? 0) >= hotTemperatureCelsius
                || (utilization ?? 0) >= 0.85 || (readings[node.name] == nil && plot.mode == .lit && nodeLoad >= 0.75))
            let domeTier = gpuTier == .h200 || gpuTier == .rtxpro6000
            var running = 0
            var own = false
            for job in node.jobs {
                if job.state == "RUNNING" { running += 1 }
                if !own && identity.isOwn(job.user) { own = true }
            }
            if own { ownIDs.append(plot.id) }
            if running > 0 && !plot.isCivic { activeIDs.append(plot.id) }
            if node.status == .drain { drainedIDs.append(plot.id) }
            nodes[plot.id] = NodeMood(
                plotID: plot.id,
                nodeName: node.name,
                gpuTier: gpuTier,
                load: nodeLoad,
                utilization: utilization,
                slotTelemetry: slot,
                hasOwnJob: own,
                isHot: hot,
                isDrained: node.status == .drain,
                hasDome: hot && domeTier,
                runningJobs: running
            )
        }
        return ClusterMood(
            load: load,
            pendingGPU: pendingGPU,
            pendingCPU: pendingCPU,
            tier: tier,
            wind: wind(tier: tier, load: load),
            nodesByPlotID: nodes,
            cpuLoadByPlotID: cpuLoad,
            ownJobPlotIDs: ownIDs.sorted(),
            activePlotIDs: activeIDs.sorted(),
            drainedPlotIDs: drainedIDs.sorted()
        )
    }

    static let calm = ClusterMood(
        load: 0,
        pendingGPU: 0,
        pendingCPU: 0,
        tier: .calm,
        wind: wind(tier: .calm, load: 0),
        nodesByPlotID: [:],
        cpuLoadByPlotID: [:],
        ownJobPlotIDs: [],
        activePlotIDs: [],
        drainedPlotIDs: []
    )

    func withWeatherTier(_ tier: WeatherTier) -> Self {
        Self(
            load: load, pendingGPU: pendingGPU, pendingCPU: pendingCPU,
            tier: tier, wind: Self.wind(tier: tier, load: load),
            nodesByPlotID: nodesByPlotID, cpuLoadByPlotID: cpuLoadByPlotID,
            ownJobPlotIDs: ownJobPlotIDs, activePlotIDs: activePlotIDs, drainedPlotIDs: drainedPlotIDs
        )
    }

    func slotTelemetry(plotID: String) -> SlotTelemetry? { nodesByPlotID[plotID]?.slotTelemetry }

    var hotPlotIDs: [String] {
        sortedPlotIDs { $0.isHot }
    }

    /// Membership form of `hotPlotIDs` for per-plot checks. Building the set
    /// once per frame is enough; `nodesByPlotID[id]?.isHot` is the cheaper lookup.
    var isHotPlotIDs: Set<String> {
        Set(hotPlotIDs)
    }

    var domePlotIDs: [String] {
        sortedPlotIDs { $0.hasDome }
    }

    /// Scales drifting FX. Calm 1, active 1.5, surge 1.8, storm 2.4.
    var windSpeedMultiplier: Double {
        switch tier {
        case .calm: 1.0
        case .active: 1.5
        case .surge: 1.8
        case .storm: 2.4
        }
    }

    private func sortedPlotIDs(_ include: (NodeMood) -> Bool) -> [String] {
        nodesByPlotID.compactMap { include($0.value) ? $0.key : nil }.sorted()
    }

    private static func gpuAllocation(_ node: ClusterNode) -> Double {
        var total = 0
        var used = 0
        for resource in node.gres {
            total += max(0, resource.count)
            used += max(0, resource.used ?? 0)
        }
        guard total > 0 else { return 0 }
        return clampedUnit(Double(used) / Double(total))
    }

    /// Telemetry reports percent. Freshness is the caller's gate.
    private static func telemetryUnit(_ percent: Double?) -> Double? {
        guard let percent, percent.isFinite else { return nil }
        return clampedUnit(percent / 100)
    }

    private static func clampedUnit(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}


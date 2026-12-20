import Foundation
enum NodeStatus: String, Codable, Sendable { case idle, partial, busy, drain, unknown }
enum GPUTier: String, CaseIterable, Sendable {
    case h200, rtxpro6000, a100, l40s, l4, mig, other
    private static let ranks = Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($0.element.rawValue, $0.offset) })
    static func rank(for profile: String) -> Int { ranks[profile, default: .max] }
    private static let shortLabels: [Self: String] = [.rtxpro6000: "RTX", .other: "Other"]
    private static let displayNames: [Self: String] = [.rtxpro6000: "RTX Pro 6000", .mig: "MIG slice", .other: "Other GPU"]
    var shortLabel: String { Self.shortLabels[self] ?? rawValue.uppercased() }
    var displayName: String { Self.displayNames[self] ?? shortLabel }
    var boardWatts: Double? { switch self { case .h200, .rtxpro6000: 600; case .a100: 400; case .l40s: 350; case .l4: 72; case .mig, .other: nil } }
}
struct TierEntry: Identifiable, Sendable {
    let node: ClusterNode, gres: GPUResource
    var id: String { "\(node.name):\(gres.gpuType)" }
}
struct TierSection: Identifiable, Sendable {
    let tier: GPUTier, entries: [TierEntry]
    var id: String { tier.rawValue }
    var openCount: Int {
        entries.reduce(0) { total, entry in
            guard entry.node.acceptsAllocations, let free = entry.gres.free else { return total }
            return total + free
        }
    }
    var soonestFreeSeconds: Int? {
        entries.lazy.compactMap { entry in
            entry.node.acceptsAllocations && entry.gres.count > 0 && entry.gres.free == 0
                ? entry.node.freeInSeconds : nil
        }.min()
    }
}
struct ClusterHeadline: Equatable, Sendable { let primary: String, secondary: String?, statusKey: NodeStatus }

struct JobGPURequest: Hashable, Codable, Sendable { let type: String?, count: Int }
private extension Optional where Wrapped == [JobGPURequest] {
    var requestedCount: Int? { self?.reduce(0) { $0 + $1.count } }
    var hasGPURequest: Bool { self?.contains { $0.count > 0 } == true }
}
/// Feeds report unknown counts and rates as negative (or zero) sentinels.
extension Optional where Wrapped: Comparable & Numeric {
    var nonNegative: Wrapped? { flatMap { $0 >= 0 ? $0 : nil } }
    var positive: Wrapped? { flatMap { $0 > 0 ? $0 : nil } }
}
extension Collection { var nonEmpty: Self? { isEmpty ? nil : self } }
func counted(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
struct AllocatedGPU: Hashable, Codable, Sendable { let index: Int?, type: String? }
struct JobEfficiency: Hashable, Codable, Sendable {
    var rssMB, reqMemMB, cpuEfficiency, diskWriteBps, diskReadBps: Double?
    var restarts: Int?
    var observedAt: Date?
    var diskBps: Double? { diskWriteBps == nil && diskReadBps == nil ? nil : (diskReadBps ?? 0) + (diskWriteBps ?? 0) }
}

struct DependencyEdge: Hashable, Sendable {
    enum Kind: String { case afterok, afterany, afternotok, after, aftercorr, singleton }
    let kind: Kind, jobID: String, state: String?

    static func parse(_ dependency: String?) -> [Self] {
        guard let dependency else { return [] }
        var edges = [Self]()
        for term in dependency.split(whereSeparator: { $0 == "," || $0 == "?" }) {
            let parts = term.split(separator: "(", maxSplits: 1)
            guard let head = parts.first else { continue }
            let fields = head.split(separator: ":")
            guard let name = fields.first, let kind = Kind(rawValue: String(name)) else { continue }
            let state = parts.count == 2 && parts[1].last == ")" ? String(parts[1].dropLast()) : nil
            if kind == .singleton { edges.append(Self(kind: kind, jobID: "", state: state)); continue }
            for field in fields.dropFirst() {
                if let match = field.wholeMatch(of: #/([0-9]+)(?:_\*)?(?:\+[0-9]+)?/#) {
                    edges.append(Self(kind: kind, jobID: String(match.1), state: state))
                }
            }
        }
        return edges
    }
}
struct ClusterJob: Identifiable, Hashable, Codable, Sendable {
    let id, user, name, state: String
    let elapsedSeconds: Int?, limitSeconds: Int?, remainingSeconds: Int?
    let nodeList: String, reason: String
    var gpuRequests: [JobGPURequest]? = nil
    var partition: String?
    var cpus, memoryMB: Int?
    var dependency: String?, reservation: String?
    var allocatedGPUs: [String: [AllocatedGPU]]? = nil
    var gpuIndices: [String: [Int]]?
    var startTime: Date?, startEstimate: Date?
    var reqNodes: Set<String>?, schedNodes: Set<String>?
    var requestedNodes: Int?, submittedAt: Date?
    var efficiency: JobEfficiency?
    private static let allocationStates: Set = ["RUNNING", "STARTING", "COMPLETING", "CONFIGURING", "SUSPENDED", "STOPPED", "RESIZING"]
    var holdsAllocation: Bool { Self.allocationStates.contains(state) }
    var requestedGPUCount: Int? { gpuRequests.requestedCount }
    var requestsGPU: Bool { gpuRequests.hasGPURequest }
    var queueKind: NodeComputeKind { .forJob(partition: partition, requestsGPU: requestsGPU) }
    var pendingJob: PendingJob {
        PendingJob(
            id: id, user: user, name: name, reason: reason.isEmpty ? "Pending" : reason,
            limitSeconds: limitSeconds, gpuRequests: gpuRequests, partition: partition, cpus: cpus, memoryMB: memoryMB,
            nodeList: nodeList.nonEmpty, dependency: dependency, reservation: reservation,
            startEstimate: startEstimate, reqNodes: reqNodes, schedNodes: schedNodes,
            requestedNodes: requestedNodes, submittedAt: submittedAt
        )
    }
    static func remaining(elapsed: Int?, limit: Int?) -> Int? {
        guard let elapsed = elapsed.nonNegative, let limit = limit.nonNegative else { return nil }
        return max(0, limit - elapsed)
    }
    var isFreeingSoon: Bool { state == "RUNNING" && remainingSeconds.map { (0...1_800).contains($0) } == true }
    var progress: Double? {
        guard let elapsedSeconds, let limitSeconds = limitSeconds.positive else { return nil }
        return min(1, max(0, Double(elapsedSeconds) / Double(limitSeconds)))
    }
}
struct GPUResource: Hashable, Codable, Sendable {
    let gpuType: String, profile: String
    var vramGB: Double
    let count: Int, used: Int?
    var free: Int? { used.map { max(0, count - $0) } }
    static func primaryFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        if (lhs.profile == "mig") != (rhs.profile == "mig") { return rhs.profile == "mig" }
        let lhsRank = GPUTier.rank(for: lhs.profile), rhsRank = GPUTier.rank(for: rhs.profile)
        if lhsRank != rhsRank { return lhsRank < rhsRank }
        // Telemetry can fill in unknown VRAM without changing the primary device.
        if lhs.profile == "mig", lhs.vramGB != rhs.vramGB { return lhs.vramGB > rhs.vramGB }
        if lhs.profile != rhs.profile { return lhs.profile < rhs.profile }
        return lhs.gpuType < rhs.gpuType
    }
}
enum NodeComputeKind: String, CaseIterable, Codable, Sendable {
    case gpu, cpu
    static func forJob(partition: String?, requestsGPU: Bool) -> Self {
        if requestsGPU || partition?.lowercased().contains("gpu") == true { return .gpu }
        return partition == nil ? .gpu : .cpu
    }
}
struct NodeTrend: Codable, Hashable, Sendable {
    var duty30m, duty3d, wear24h, thermal30m: Double?
    var downSince: Date?
    var lastActiveAt: Date?
    var faults2d, hwFault: Double?
    var faultLastAt: Date?

    enum CodingKeys: String, CodingKey {
        case duty30m, duty3d, wear24h, thermal30m, downSince
        case lastActiveAt = "last_active_at"
        case faults2d = "faults_2d", hwFault = "hw_fault", faultLastAt = "fault_last_at"
    }
}
struct CPUHardware: Hashable, Codable, Sendable {
    let vendor, model, classLabel, microarchitecture: String
    let physicalCores: Int, isa: [String]
    var manufacturer: String {
        switch vendor { case "AuthenticAMD": "AMD"; case "GenuineIntel": "Intel"; default: vendor }
    }
}
struct HostTelemetry: Hashable, Codable, Sendable {
    let loadAverage: Double?, freeMB, configuredMB: Int?, bootTime, observedAt: Date?
    var summary: String {
        var pieces = [String]()
        if let loadAverage { pieces.append("Load average \(loadAverage.formatted(.number.precision(.fractionLength(0...3))))") }
        if let freeMB { pieces.append("OS free \(freeMB) MB") }
        if let configuredMB { pieces.append("Configured \(configuredMB) MB") }
        if let bootTime { pieces.append("Boot \(bootTime.formatted(date: .abbreviated, time: .standard))") }
        if let observedAt { pieces.append("Sampled \(observedAt.formatted(date: .abbreviated, time: .standard))") }
        return pieces.joined(separator: " · ")
    }
}
/// Scheduler accounting belongs to the host, not to any particular GPU or core.
struct AllocationHistory: Hashable, Codable, Sendable {
    static let daySeconds = 86_400, weekSeconds = 604_800
    struct Window: Hashable, Codable, Sendable {
        let status: SnapshotSectionCoverage.Status
        let coveredSeconds: Int?
        var jobs, users, starts, allocatedUnitSeconds, idleSeconds, idleTailSeconds, eligibleSeconds: Int?
        var complete: Self? { status == .complete ? self : nil }
    }
    let resource: NodeComputeKind
    let asOf: Date, coveredFrom, lastAllocStartAt, lastAllocEndAt: Date?
    let day, week: Window
}

struct ClusterNode: Identifiable, Hashable, Codable, Sendable {
    var id: String { name }
    let name: String
    var gres: [GPUResource]
    let state: String, status: NodeStatus, stateLabel: String
    var jobs: [ClusterJob]
    var cpu: SchedulerAllocation? = nil, memoryMB: SchedulerAllocation? = nil
    var kind: NodeComputeKind = .gpu
    var partitions: [String] = []
    var lastBusyAt: Date?, lastJobEnd: Date?
    var schedulerState: String?, gpuUsageSource: String?
    var trend: NodeTrend? = nil
    var cpuHardware: CPUHardware? = nil
    var hostTelemetry: HostTelemetry? = nil
    var allocationHistory: AllocationHistory?
    var downSince: Date? { trend?.downSince }
    private var primaryGPU: GPUResource? { gres.first { $0.profile != "mig" } ?? gres.first }
    var gpuType: String { primaryGPU?.gpuType ?? "CPU" }
    var profile: String { primaryGPU?.profile ?? "cpu" }
    var boardWatts: Double? { gres.lazy.compactMap { GPUTier(rawValue: $0.profile)?.boardWatts }.first }
    var vramGB: Double { primaryGPU?.vramGB ?? 0 }
    var gpuCount: Int { primaryGPU?.count ?? 0 }
    var acceptsAllocations: Bool { status != .drain && status != .unknown }
    var plannedMaintenance: Bool {
        let raw = (schedulerState ?? state).lowercased(), label = ClusterIdentity.trimmed(stateLabel).lowercased()
        if raw.contains("$") || label.hasSuffix("held for a queued job") || label == "maintenance" || label == "reserved" { return true }
        return raw.split(whereSeparator: { $0 == "+" || $0 == "," }).contains { token in
            switch token.drop(while: \.isWhitespace).prefix(while: \.isLetter) {
            case "maint", "maintenance", "resv", "reserved", "planned": true
            default: token.last(where: { !$0.isWhitespace }) == "-"
            }
        }
    }
    var freeGPUCount: Int { acceptsAllocations ? gres.reduce(0) { $0 + ($1.free ?? 0) } : 0 }
    var allocatedGPUCount: Int { acceptsAllocations ? gres.reduce(0) { $0 + ($1.used ?? 0) } : 0 }
    var unknownGPUCount: Int {
        switch status {
        case .drain: 0
        case .unknown: totalGPUCount
        case .idle, .partial, .busy: gres.reduce(0) { $0 + ($1.used == nil ? $1.count : 0) }
        }
    }
    var totalGPUCount: Int { gres.reduce(0) { $0 + $1.count } }
    var isIdle: Bool { freeGPUCount > 0 }
    var freeInSeconds: Int? { jobs.lazy.compactMap(\.remainingSeconds).max() }
    static func nameOrder(_ lhs: Self, _ rhs: Self) -> Bool { lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
    static func availabilityOrder(_ lhs: Self, _ rhs: Self) -> Bool { lhs.isIdle == rhs.isIdle ? nameOrder(lhs, rhs) : lhs.isIdle }
    var freeInText: String {
        if status == .unknown { return "Availability unknown" }
        if status == .drain { return "Unavailable" }
        if kind == .cpu {
            guard let total = cpu?.total else { return "Cores unreported" }
            guard let free = cpu?.free else { return "Availability unknown" }
            return free == 0 ? "All \(total) cores busy" : "\(free) of \(total) cores free"
        }
        let total = totalGPUCount
        guard total > 0 else { return "No GPUs reported" }
        let unknown = unknownGPUCount, free = freeGPUCount
        if unknown == total { return "GPU usage unknown" }
        if unknown > 0 { return "\(free) known free · \(unknown) unknown" }
        if free == total { return "Available now" }
        if free > 0 { return "\(free) of \(total) GPUs free" }
        guard let freeInSeconds else { return "Allocated · release time unknown" }
        return "Allocated · \(DurationText.compact(freeInSeconds)) wall limit left"
    }
}
private extension KeyedDecodingContainer {
    func required<T: Decodable>(_ key: Key) throws -> T { try decode(T.self, forKey: key) }
    func optional<T: Decodable>(_ key: Key) throws -> T? { try decodeIfPresent(T.self, forKey: key) }
}
extension ClusterNode {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: values.required(.name), gres: values.required(.gres), state: values.required(.state),
            status: values.required(.status), stateLabel: values.required(.stateLabel), jobs: values.required(.jobs),
            cpu: values.optional(.cpu), memoryMB: values.optional(.memoryMB),
            kind: values.optional(.kind) ?? .gpu, partitions: values.optional(.partitions) ?? [],
            lastBusyAt: values.optional(.lastBusyAt), lastJobEnd: values.optional(.lastJobEnd),
            schedulerState: values.optional(.schedulerState), gpuUsageSource: values.optional(.gpuUsageSource),
            trend: values.optional(.trend), cpuHardware: values.optional(.cpuHardware), hostTelemetry: values.optional(.hostTelemetry),
            allocationHistory: values.optional(.allocationHistory)
        )
    }
}
struct PendingJob: Identifiable, Hashable, Codable, Sendable {
    let id, user, name, reason: String
    let limitSeconds: Int?
    var gpuRequests: [JobGPURequest]? = nil
    var partition: String?
    var cpus, memoryMB: Int?
    var nodeList: String?
    var dependency: String?, reservation: String?
    var startEstimate: Date?
    var reqNodes: Set<String>?, schedNodes: Set<String>?
    var requestedNodes: Int?, submittedAt: Date?
    var requestedGPUCount: Int? { gpuRequests.requestedCount }
    var queueKind: NodeComputeKind { .forJob(partition: partition, requestsGPU: gpuRequests.hasGPURequest) }
}
struct SchedulerAllocation: Hashable, Codable, Sendable {
    let total: Int?, allocated: Int?
    var idle: Int?
    var free: Int? {
        if let idle { return idle }
        guard let total, let allocated else { return nil }
        return max(0, total - allocated)
    }
    var text: String { "\(allocated?.formatted() ?? "—") / \(total?.formatted() ?? "—")" }
    static func reported(total: Int?, allocated: Int?, idle: Int? = nil) -> Self? {
        let result = Self(total: total.nonNegative, allocated: allocated.nonNegative, idle: idle.nonNegative)
        return result.total == nil && result.allocated == nil && result.idle == nil ? nil : result
    }
}
struct SnapshotLease: Identifiable, Hashable, Codable, Sendable {
    let id: String, profile: String?, state: String
    let jobID: String?, jobState: String?, node: String?
    let expiresAt: Date?
    var successorJobID: String?
    var stage: String?, stageProgress: Double?, lastExitCode: Int?, runKind: GPUApp.Archetype?
    var queuedCount: Int?, drainSealed: Bool?, queueHalted: Bool?, busyDevices: Int?
}
struct SnapshotSectionCoverage: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case complete, partial, unavailable }
    let status: Status, observedAt: Date?
    var partitions: [String]? = nil
    var isObserved: Bool { status == .complete && observedAt != nil }
}
struct ClusterReservation: Codable, Equatable, Sendable {
    let name: String, nodes: Set<String>
    let start: Date, end: Date
}
struct ClusterSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    var nodes: [ClusterNode]
    var pending: [PendingJob], queuePublished = true
    var jobsScope: String?
    var leases: [SnapshotLease]? = nil, staleLeases: [SnapshotLease]? = nil
    var telemetry: GPUTelemetrySnapshot? = nil
    var incomplete: [String] = []
    var topologyFingerprint: String?
    var cpuNodes: [ClusterNode] = []
    var cpuPending: [PendingJob] = []
    var reservationNodes: [String: Set<String>]? = nil
    var reservations: [ClusterReservation]? = nil
    var coverage: [String: SnapshotSectionCoverage]? = nil
    var terminalStates: [String: String]? = nil
    var queue10m: Double? = nil
    static let empty = ClusterSnapshot(generatedAt: .now, nodes: [], pending: [])
    static let optionalHubFields: Set<String> = ["capacity.topology", "capacity.telemetry", "leases.leases"]
    private static let schedulerCoverage: [(section: String, field: String)] = [("nodes", "capacity.nodes"), ("jobs", "snapshot.jobs")]
    private func isUnobserved(_ section: String) -> Bool {
        guard let coverage else { return false }
        return coverage[section]?.isObserved != true
    }
    var missingHubSchedulerFields: [String] {
        var missing = incomplete.filter { !Self.optionalHubFields.contains($0) }
        for (section, field) in Self.schedulerCoverage where isUnobserved(section) && !missing.contains(field) { missing.append(field) }
        return missing
    }
    var hasMissingHubSchedulerData: Bool {
        incomplete.contains { !Self.optionalHubFields.contains($0) } || Self.schedulerCoverage.contains { isUnobserved($0.section) }
    }
    var partialSnapshotRibbonText: String? {
        let missing = missingHubSchedulerFields
        guard !missing.isEmpty else { return nil }
        return "Partial snapshot · \(missing.joined(separator: ", "))"
    }
    var freeGPUs: Int { nodes.reduce(0) { $0 + $1.freeGPUCount } }
    var totalGPUs: Int { nodes.reduce(0) { $0 + $1.totalGPUCount } }
    var busyCount: Int { nodes.reduce(0) { $0 + $1.allocatedGPUCount } }
    var unknownGPUs: Int { nodes.reduce(0) { $0 + $1.unknownGPUCount } }
    var cpuCoreTotals: (allocated: Int, total: Int)? {
        var result: (allocated: Int, total: Int)?
        for node in cpuNodes {
            guard let cpu = node.cpu, let total = cpu.total else { continue }
            let (allocatedSum, totalSum) = result ?? (0, 0)
            let (allocated, allocatedOverflow) = allocatedSum.addingReportingOverflow(cpu.allocated ?? 0)
            let (totalCores, totalOverflow) = totalSum.addingReportingOverflow(total)
            guard !allocatedOverflow, !totalOverflow else { return nil }
            result = (allocated, totalCores)
        }
        return result
    }
    var gpuPending: [PendingJob] { pending.filter { $0.queueKind == .gpu } }
    var allCPUPending: [PendingJob] {
        var seen = Set<String>()
        var jobs = cpuPending.filter { seen.insert($0.id).inserted }
        for job in pending where job.queueKind == .cpu && seen.insert(job.id).inserted { jobs.append(job) }
        return jobs
    }
    var menuBarAvailabilityText: String {
        guard !nodes.isEmpty else { return "—" }
        let total = totalGPUs, unknown = unknownGPUs
        if unknown > 0, unknown == total { return "Unknown" }
        let counts = "\(freeGPUs)/\(total)"
        return unknown > 0 ? "\(counts) · \(unknown) unknown" : counts
    }
    var tierSections: [TierSection] {
        var grouped: [GPUTier: [TierEntry]] = [:]
        for node in nodes {
            for gres in node.gres {
                let tier = GPUTier(rawValue: gres.profile) ?? .other
                grouped[tier, default: []].append(TierEntry(node: node, gres: gres))
            }
        }
        return GPUTier.allCases.compactMap { tier in
            guard var entries = grouped.removeValue(forKey: tier) else { return nil }
            entries.sort {
                let order = $0.node.name.localizedStandardCompare($1.node.name)
                if order != .orderedSame { return order == .orderedAscending }
                return GPUResource.primaryFirst($0.gres, $1.gres)
            }
            return TierSection(tier: tier, entries: entries)
        }
    }

    var headline: ClusterHeadline {
        let sections = tierSections, unknown = unknownGPUs
        let commuters = pending.lazy.filter { $0.queueKind == .gpu }.count

        func headline(_ primary: String, _ secondary: String?, _ status: NodeStatus) -> ClusterHeadline {
            var detail = secondary
            func append(_ part: String) { detail = detail.map { "\($0) · \(part)" } ?? part }
            if unknown > 0 { append(counted(unknown, "GPU") + " unknown") }
            if commuters > 0 { append(counted(commuters, "commuter") + " at the bridge") }
            return ClusterHeadline(primary: primary, secondary: detail, statusKey: status)
        }

        func estimate(_ label: String, in candidates: ArraySlice<TierSection>) -> String? {
            candidates.lazy.compactMap { section in
                section.soonestFreeSeconds.map { (section.tier, $0) }
            }.min { $0.1 < $1.1 }.map { tier, seconds in
                "\(label): \(tier.displayName) frees in ~\(DurationText.compact(seconds))"
            }
        }

        if let index = sections.firstIndex(where: { $0.openCount > 0 }) {
            return headline("\(sections[index].tier.displayName) is vacant",
                            estimate("Next best", in: sections[..<index]), .idle)
        }
        let release = estimate(unknown > 0 ? "Soonest known" : "Soonest", in: sections[...])
        if unknown > 0 { return headline("GPU availability unknown", release, .unknown) }
        if release != nil || nodes.contains(where: { $0.status != .drain }) {
            return headline("All cities settled", release ?? "No wall limits posted", .partial)
        }
        return headline("Province closed", "All cities are offline", .drain)
    }
}

extension ClusterSnapshot {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            generatedAt: values.required(.generatedAt), nodes: values.required(.nodes), pending: values.required(.pending),
            queuePublished: values.required(.queuePublished), jobsScope: values.optional(.jobsScope),
            leases: values.optional(.leases), staleLeases: values.optional(.staleLeases), telemetry: values.optional(.telemetry),
            incomplete: values.required(.incomplete), topologyFingerprint: values.optional(.topologyFingerprint),
            cpuNodes: values.optional(.cpuNodes) ?? [], cpuPending: values.optional(.cpuPending) ?? [],
            reservationNodes: values.optional(.reservationNodes), reservations: values.optional(.reservations),
            coverage: values.optional(.coverage), queue10m: values.optional(.queue10m)
        )
    }
}
enum SnapshotRefreshState: String, Sendable { case fresh, refreshing, stale, unavailable }
struct ServiceStatusSnapshot: Sendable {
    let sourceID, attemptID: String
    let sequence: UInt64
    let observedAt, staleAfter: Date
    let refreshState: SnapshotRefreshState
    let errors: [String]
}

struct ServiceSnapshotGate: Sendable {
    private(set) var snapshot: ServiceStatusSnapshot?

    mutating func accept(_ candidate: ServiceStatusSnapshot, now: Date) -> Bool {
        guard candidate.observedAt <= now else { return false }
        if let current = snapshot {
            guard candidate.sourceID == current.sourceID,
                  candidate.attemptID == current.attemptID,
                  candidate.sequence > current.sequence else { return false }
        }
        snapshot = candidate
        return true
    }
    func freshness(at now: Date) -> SnapshotRefreshState {
        guard let snapshot else { return .unavailable }
        return now > snapshot.staleAfter ? .stale : snapshot.refreshState
    }
}

public struct DurationIntegrator: Equatable, Sendable {
    public var age: Double = 0
    private var seeded = false

    public init() {}

    init(age: Double) { seed(age) }

    public mutating func seed(_ seconds: Double) {
        if seconds.isFinite { (age, seeded) = (max(0, seconds), true) }
    }

    mutating func step(x: Double, dt: Double, wake: Double) {
        if x == 0 { age *= exp(-dt / wake); return }
        let rate = (1 - x) / wake
        age += rate == 0 ? dt * x : -expm1(-dt * rate) * (x / rate - age)
    }

    mutating func sync(_ data: Double?, dt: Double) {
        guard let data, data.isFinite else { return }
        let target = max(0, data)
        if seeded { age += (target - age) * -expm1(-dt / 30) }
        else { seed(target) }
    }

    func band(_ lower: Double, _ upper: Double) -> Double { Curve.ss(lower, upper, age) }

    static func advance(_ age: inout Float, x: Float, dt: Float, wake: Float) {
        let rate = (1 - x) / wake
        age += rate == 0 ? dt * x : -expm1(-dt * rate) * (x / rate - age)
    }

    public mutating func step(drive: Double, dt: Double, riseScale: Double = 1, decayHalfLife: Double) {
        if drive > 0 {
            age += dt * drive * riseScale
        } else if age != 0 {
            age *= exp(-0.6931471805599453 * dt / max(1, decayHalfLife))
            if age < 1e-6 { age = 0 }
        }
    }

    public func depth(tau: Double, delay: Double = 0) -> Double {
        log1p(max(0, age - delay) / max(1, tau))
    }

    public func blend(tau: Double) -> Double {
        let d = depth(tau: tau)
        return d / (1 + d)
    }
}

public struct DurationBank: Equatable, Sendable {
    public enum Axis: Int, CaseIterable, Sendable {
        case parked, burn, calm, queue, down, jobless, hazard
        case sync, throttle, fault, scar, vault, freight, relay, serve, train, eval
    }

    public static let zero = DurationBank()

    private var parked = DurationIntegrator(), burn = DurationIntegrator(), calm = DurationIntegrator()
    private var queue = DurationIntegrator(), down = DurationIntegrator(), jobless = DurationIntegrator()
    private var hazard = DurationIntegrator()
    private var sync = DurationIntegrator(), throttle = DurationIntegrator(), fault = DurationIntegrator()
    private var scar = DurationIntegrator(), vault = DurationIntegrator(), freight = DurationIntegrator()
    private var relay = DurationIntegrator(), serve = DurationIntegrator(), train = DurationIntegrator(), eval = DurationIntegrator()

    public init() {}

    public subscript(axis: Axis) -> DurationIntegrator {
        get {
            switch axis {
            case .parked: parked
            case .burn: burn
            case .calm: calm
            case .queue: queue
            case .down: down
            case .jobless: jobless
            case .hazard: hazard
            case .sync: sync
            case .throttle: throttle
            case .fault: fault
            case .scar: scar
            case .vault: vault
            case .freight: freight
            case .relay: relay
            case .serve: serve
            case .train: train
            case .eval: eval
            }
        }
        set {
            switch axis {
            case .parked: parked = newValue
            case .burn: burn = newValue
            case .calm: calm = newValue
            case .queue: queue = newValue
            case .down: down = newValue
            case .jobless: jobless = newValue
            case .hazard: hazard = newValue
            case .sync: sync = newValue
            case .throttle: throttle = newValue
            case .fault: fault = newValue
            case .scar: scar = newValue
            case .vault: vault = newValue
            case .freight: freight = newValue
            case .relay: relay = newValue
            case .serve: serve = newValue
            case .train: train = newValue
            case .eval: eval = newValue
            }
        }
    }
}

enum DurationText {
    static func compact(_ seconds: Int?) -> String {
        guard var seconds else { return "Unlimited" }
        seconds = max(0, seconds)
        if seconds < 90 { return "\(seconds)s" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return String(format: "%.1fh", Double(seconds) / 3_600) }
        return String(format: "%.1fd", Double(seconds) / 86_400)
    }
    static func spaced(_ compact: String) -> String {
        guard let unit = compact.last, "smhd".contains(unit), compact.first?.isNumber == true else { return compact }
        return "\(compact.dropLast()) \(unit)"
    }
    static func age(from timestamp: Date, to now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(timestamp)))
        if seconds >= 3_600 { return "\(seconds / 3_600)h" }
        if seconds >= 60 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }
    static func precise(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total < 60 { return "\(total)s" }
        let minutes = Int((Double(total) / 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 24 * 60 { return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m" }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }
    static func axisOffset(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "+\(minutes)m" }
        let hours = minutes / 60
        return hours >= 48 && hours % 24 == 0 ? "+\(hours / 24)d" : "+\(hours)h"
    }
    static func signed(_ seconds: Double) -> String { (seconds < 0 ? "−" : "+") + precise(abs(seconds)) }
    static func remaining(until expiry: Date, now: Date) -> String {
        let seconds = expiry.timeIntervalSince(now)
        return seconds <= 0 ? "expired" : "\(precise(seconds)) left"
    }
}
enum GPUTelemetryFreshness: Equatable, Sendable { case fresh, stale, unavailable }
struct GPUApp: Hashable, Codable, Sendable {
    enum Archetype: String, Codable, Sendable { case serve, train, eval, other }
    var archetype: Archetype, usedMiB: Double?
}
struct GPUPeer: Hashable, Codable, Sendable { var a, b, lanes: Int }

// A base poll must not renew any omitted deep reading. Only carried fields need
// explicit timestamps; fresh fields inherit the enclosing sample's timestamp.
private struct DeepPoll {
    let previous: Date, oldest: Date
    var inherited: [Int: Date]?, carried: [Int: Date]?
    var changed = false
    mutating func fill<T>(_ id: Int, _ value: inout T?, _ prior: T?) {
        guard value == nil, let prior else { return }
        let observed = inherited?[id] ?? previous
        guard observed >= oldest else { return }
        value = prior
        if carried == nil { carried = [:] }
        carried?[id] = observed
        changed = true
    }
}
struct GPUDeviceTelemetry: Equatable, Codable, Sendable {
    var index: Int?
    var name: String
    var utilizationPercent: Double?, memoryUsedMiB: Double?, memoryTotalMiB: Double?
    var powerDrawWatts: Double?, temperatureCelsius: Double?, memoryTemperatureCelsius: Double?
    var memoryUtilPercent, clockMHz, clockMaxMHz, fanPercent, eccUncorrected, powerLimitWatts: Double?
    var throttleMask: UInt32?, pstate, pcieGen, pcieWidth: Int?
    var nvlinkTxBps, nvlinkRxBps, pcieTxBps, pcieRxBps: Double?
    var archetype: GPUApp.Archetype?, apps: [GPUApp]?
    var carriedAt: [Int: Date]?
    var clockRatio: Double? {
        guard let clockMHz, let clockMaxMHz, clockMaxMHz > 0 else { return nil }
        return clockMHz / clockMaxMHz
    }
    fileprivate mutating func merge(_ old: Self, previous: Date, oldest: Date) -> Bool {
        var poll = DeepPoll(previous: previous, oldest: oldest, inherited: old.carriedAt, carried: carriedAt)
        poll.fill(0, &memoryUtilPercent, old.memoryUtilPercent)
        poll.fill(1, &clockMHz, old.clockMHz)
        poll.fill(2, &clockMaxMHz, old.clockMaxMHz)
        poll.fill(3, &fanPercent, old.fanPercent)
        poll.fill(4, &eccUncorrected, old.eccUncorrected)
        poll.fill(5, &powerLimitWatts, old.powerLimitWatts)
        poll.fill(6, &throttleMask, old.throttleMask)
        poll.fill(7, &pstate, old.pstate)
        poll.fill(8, &pcieGen, old.pcieGen)
        poll.fill(9, &pcieWidth, old.pcieWidth)
        poll.fill(10, &nvlinkTxBps, old.nvlinkTxBps)
        poll.fill(11, &nvlinkRxBps, old.nvlinkRxBps)
        poll.fill(12, &pcieTxBps, old.pcieTxBps)
        poll.fill(13, &pcieRxBps, old.pcieRxBps)
        poll.fill(14, &archetype, old.archetype)
        poll.fill(15, &apps, old.apps)
        if poll.changed { carriedAt = poll.carried }
        return poll.changed
    }
    var hasReading: Bool {
        utilizationPercent != nil || memoryUsedMiB != nil || memoryTotalMiB != nil ||
            powerDrawWatts != nil || temperatureCelsius != nil || memoryTemperatureCelsius != nil
    }
}
struct GPUNodeTelemetry: Equatable, Codable, Sendable {
    var name: String, devices: [GPUDeviceTelemetry]
    var fabricTxBps, fabricRxBps: Double?, peers: [GPUPeer]?
    var carriedAt: [Int: Date]?
    func device(at index: Int) -> GPUDeviceTelemetry? {
        guard index >= 0 else { return nil }
        var match: GPUDeviceTelemetry?
        for device in devices where device.index == index {
            if match != nil { return nil }
            match = device
        }
        return match
    }
    func reading(for plot: CityPlot) -> SlotTelemetry? {
        guard !plot.isCivic, !devices.isEmpty else { return nil }
        if plot.node.gres.contains(where: { $0.profile == "mig" }) || devices.allSatisfy({ $0.index == nil }) {
            return SlotTelemetry(node: self)
        }
        return device(at: plot.gpuIndex - 1).map(SlotTelemetry.init(device:))
    }
    var deviceCount: Int { devices.count }
    private func sum(_ key: KeyPath<GPUDeviceTelemetry, Double?>, valid: (Double) -> Bool) -> (Double, Int)? {
        var total = 0.0, count = 0
        for device in devices {
            guard let value = device[keyPath: key], valid(value) else { continue }
            (total, count) = (total + value, count + 1)
        }
        return count > 0 && total.isFinite ? (total, count) : nil
    }
    private static func validUtilization(_ value: Double) -> Bool { (0...100).contains(value) }
    var reportingDeviceCount: Int { devices.reduce(0) { $0 + ($1.utilizationPercent.map(Self.validUtilization) == true ? 1 : 0) } }
    var utilizationPercent: Double? { sum(\.utilizationPercent, valid: Self.validUtilization).map { $0 / Double($1) } }
    var isPartial: Bool { devices.contains { $0.utilizationPercent.map(Self.validUtilization) != true } }
    // Full-host sums are only meaningful with full coverage.
    var memoryUsedMiB: Double? { reportedMemory.flatMap { $0.count == deviceCount ? $0.used : nil } }
    var memoryTotalMiB: Double? { reportedMemory.flatMap { $0.count == deviceCount ? $0.total : nil } }
    var powerDrawWatts: Double? { reportedPower.flatMap { $0.count == deviceCount ? $0.watts : nil } }
    var meanPowerLimitWatts: Double? {
        guard let (watts, count) = sum(\.powerLimitWatts, valid: { $0.isFinite && $0 > 0 }), count == deviceCount else { return nil }
        return watts / Double(count)
    }
    var reportedPower: (watts: Double, count: Int)? { sum(\.powerDrawWatts) { $0.isFinite && $0 >= 0 } }
    var memoryTemperatureCelsius: Double? { devices.lazy.compactMap(\.memoryTemperatureCelsius).max() }
    var temperatureCelsius: Double? { devices.lazy.compactMap(\.temperatureCelsius).filter { $0.isFinite && $0 > -273.15 }.max() }
    var reportedMemory: (used: Double, total: Double, count: Int)? {
        var used = 0.0, total = 0.0, count = 0
        for device in devices {
            guard let deviceUsed = device.memoryUsedMiB, let deviceTotal = device.memoryTotalMiB,
                  deviceUsed.isFinite, deviceUsed >= 0, deviceTotal.isFinite, deviceTotal > 0 else { continue }
            (used, total, count) = (used + deviceUsed, total + deviceTotal, count + 1)
        }
        return count > 0 && used.isFinite && total.isFinite ? (used, total, count) : nil
    }
}
struct GPUTelemetrySnapshot: Equatable, Codable, Sendable {
    static let freshWindow: TimeInterval = 60, futureTolerance: TimeInterval = 5, deepWindow: TimeInterval = 90
    static let empty = GPUTelemetrySnapshot()
    var isEmpty: Bool { sampledAt == nil && nodes.isEmpty && readError == nil }
    var sampledAt: Date?
    var nodes: [String: GPUNodeTelemetry] = [:]
    var readError: String?, sourcePath: String?
    func freshness(at now: Date) -> GPUTelemetryFreshness {
        guard let sampledAt else { return .unavailable }
        let age = now.timeIntervalSince(sampledAt)
        if age < -Self.futureTolerance { return .unavailable }
        if readError != nil { return .stale }
        return age <= Self.freshWindow ? .fresh : .stale
    }
    mutating func mergeDeep(from old: Self) {
        guard !nodes.isEmpty, let sampledAt, let previous = old.sampledAt, sampledAt >= previous,
              sampledAt <= previous.addingTimeInterval(Self.deepWindow), sourcePath == old.sourcePath else { return }
        let oldest = sampledAt.addingTimeInterval(-Self.deepWindow)
        for (name, prior) in old.nodes {
            guard var node = nodes[name] else { continue }
            var poll = DeepPoll(previous: previous, oldest: oldest, inherited: prior.carriedAt, carried: node.carriedAt)
            poll.fill(0, &node.fabricTxBps, prior.fabricTxBps)
            poll.fill(1, &node.fabricRxBps, prior.fabricRxBps)
            poll.fill(2, &node.peers, prior.peers)
            var changed = poll.changed
            node.carriedAt = poll.carried
            for i in node.devices.indices {
                var current = node.devices[i]
                guard let index = current.index, let device = prior.device(at: index),
                      current.merge(device, previous: previous, oldest: oldest) else { continue }
                node.devices[i] = current
                changed = true
            }
            if changed { nodes[name] = node }
        }
    }
    func markingReadError(_ message: String) -> GPUTelemetrySnapshot {
        var copy = self
        copy.readError = message
        return copy
    }
}

// MARK: - Shared demo, replay and historical observation inputs
extension ClusterSnapshot {
    mutating func stamp(at date: Date) { generatedAt = date; telemetry?.sampledAt = date }
    func stamped(at date: Date) -> Self {
        var copy = self
        copy.stamp(at: date)
        return copy }
    func fixtureObservation(crashes: [Crash] = [], kaijuStrike: Bool = false, islandDrill: Bool = false) -> WorldObservation {
        .init(snapshot: self, telemetry: telemetry ?? .empty, crashes: crashes, kaijuStrike: kaijuStrike, islandDrill: islandDrill) }
}

extension ClusterJob {
    init(starting job: PendingJob, on host: String, cpus: Int? = nil) {
        self.init(id: job.id, user: job.user, name: job.name, state: "RUNNING", elapsedSeconds: 1,
                  limitSeconds: job.limitSeconds, remainingSeconds: job.limitSeconds, nodeList: host, reason: "",
                  gpuRequests: job.gpuRequests, cpus: cpus)
    }
}

@MainActor enum CityScenario {
    private struct InvalidInput: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
    static func readSnapshot(_ url: URL) throws -> ClusterSnapshot {
        let raw = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        do { return try decoder.decode(ClusterSnapshot.self, from: raw) }
        catch DecodingError.keyNotFound {
            guard var record = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else { throw InvalidInput("Invalid snapshot: \(url.lastPathComponent)") }
            if record["schema"] as? String == StatusFeedMapper.supportedSchema {
                return try StatusFeedMapper.snapshot(from: raw, localPath: url.path)
            }
            if var telemetry = record["telemetry"] as? [String: Any], var nodes = telemetry["nodes"] as? [String: [String: Any]] {
                for (host, node) in nodes where node["name"] == nil { nodes[host]?["name"] = node["node"] ?? host }
                telemetry["nodes"] = nodes; record["telemetry"] = telemetry }
            for key in ["nodes", "cpuNodes"] {
                guard var nodes = record[key] as? [[String: Any]] else { continue }
                for i in nodes.indices {
                    guard var jobs = nodes[i]["jobs"] as? [[String: Any]] else { continue }
                    for j in jobs.indices {
                        if jobs[j]["nodeList"] == nil { jobs[j]["nodeList"] = nodes[i]["name"] }
                        if jobs[j]["reason"] == nil { jobs[j]["reason"] = "" } }
                    nodes[i]["jobs"] = jobs }
                record[key] = nodes }
            return try decoder.decode(ClusterSnapshot.self, from: JSONSerialization.data(withJSONObject: record)) } }
    enum Fixture: String { case colby, demo, civic }
    // Captured scheduler data round-trips through the same model as live snapshots.
    static func fixture(_ name: Fixture, date: Date = .now) -> ClusterSnapshot {
        let bundle = Bundle.main.url(forResource: "ColbyGPUCluster_ColbyGPUCluster", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: name.rawValue, withExtension: "json", subdirectory: "Scenarios"), let data = try? Data(contentsOf: url),
              var snapshot = try? JSONDecoder().decode(ClusterSnapshot.self, from: data) else {
            preconditionFailure("Missing or invalid bundled scenario: \(name.rawValue)") }
        let shift = date.timeIntervalSince(snapshot.generatedAt)
        snapshot.generatedAt = date
        snapshot.telemetry?.sampledAt?.addTimeInterval(shift)
        return snapshot }
    private static func usage(_ gpu: GPUResource, _ used: Int?) -> GPUResource {
        .init(gpuType: gpu.gpuType, profile: gpu.profile, vramGB: gpu.vramGB, count: gpu.count, used: used) }
    private static func mapNodes(_ input: ClusterSnapshot, _ transform: (ClusterNode) -> ClusterNode) -> ClusterSnapshot {
        var snapshot = input
        (snapshot.nodes, snapshot.cpuNodes) = (input.nodes.map(transform), input.cpuNodes.map(transform))
        return snapshot }
    static func healthySnapshot(_ snapshot: ClusterSnapshot) -> ClusterSnapshot {
        var snapshot = mapNodes(snapshot) { node in
            let count = node.gpuCount, large = count >= 4, used = node.allocatedGPUCount / (large ? 2 : 1)
            let status: NodeStatus = count > 0 ? (used == 0 ? .idle : used == count ? .busy : .partial)
                : node.acceptsAllocations ? node.status : .idle
            let state = status == .idle ? "IDLE" : status == .busy ? "ALLOCATED" : "MIXED"
            return ClusterNode(name: node.name, gres: large ? node.gres.map { usage($0, used) } : node.gres,
                state: state, status: status, stateLabel: state.capitalized, jobs: large ? Array(node.jobs.prefix(used)) : node.jobs,
                cpu: node.cpu, memoryMB: node.memoryMB, kind: node.kind, partitions: node.partitions) }
        snapshot.pending = []
        // Cool every GPU below the hot threshold: a healthy city stirs nothing.
        for (name, node) in snapshot.telemetry?.nodes ?? [:] { let board = snapshot.nodes.first { $0.name == name }?.boardWatts
            for (i, d) in node.devices.enumerated() {
                if let board = d.powerLimitWatts.flatMap({ $0 > 0 && $0.isFinite ? $0 : nil }) ?? board, let watts = d.powerDrawWatts { snapshot.telemetry?.nodes[name]?.devices[i].powerDrawWatts = min(watts, 0.60 * board) }
                snapshot.telemetry?.nodes[name]?.devices[i].temperatureCelsius = d.temperatureCelsius.map { min($0, SiteActivity.hotCelsius - 12) }
                snapshot.telemetry?.nodes[name]?.devices[i].utilizationPercent = d.utilizationPercent.map { min($0, 70) } } }
        return snapshot }
    /// `--city-drain <node>`: that node drains with its work evicted.
    static func drainedSnapshot(_ snapshot: ClusterSnapshot, node name: String) throws -> ClusterSnapshot {
        guard snapshot.nodes.contains(where: { $0.name == name }) || snapshot.cpuNodes.contains(where: { $0.name == name }) else {
            throw InvalidInput("No node \(name) to drain") }
        return mapNodes(snapshot) { $0.name == name ? evicted($0) : $0 } }
    private static func evicted(_ n: ClusterNode, ended: Date? = nil) -> ClusterNode {
        .init(name: n.name, gres: n.gres.map { usage($0, 0) }, state: ended == nil ? "DRAIN" : "IDLE", status: ended == nil ? .drain : .idle,
            stateLabel: ended == nil ? "Draining" : "Idle", jobs: [], cpu: n.cpu.map { .init(total: $0.total, allocated: 0) },
            memoryMB: n.memoryMB, kind: n.kind, partitions: n.partitions, lastJobEnd: ended) }
    private static let idleH200 = GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: 0)
    private static let busyA100 = GPUResource(gpuType: "A100", profile: "a100", vramGB: 40, count: 1, used: 1)
    /// Release one device per observation. Extra adjacent idle devices
    /// share the oldest history, so their access lanes can disappear.
    static func decaySnapshot(date: Date, used: Int, count: Int = 6) -> ClusterSnapshot {
        let resource = GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: count, used: used)
        let job = runningJob("4100", user: "avery", name: "forecast", host: "n1", elapsed: 4_000, limit: 7_200,
            requests: [.init(type: "h200", count: used)], allocation: ["n1": (0..<used).map { .init(index: $0, type: "h200") }])
        let host = ClusterNode(name: "n1", gres: [resource], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [job])
        let drained = ClusterNode(name: "n2", gres: [idleH200], state: "DRAINED", status: .drain, stateLabel: "Drained", jobs: [])
        let devices = (0..<count).map { index in
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: index < used ? 92 : 0) }
        return .init(generatedAt: date, nodes: [host, drained], pending: [], telemetry: .init(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: devices)])) }
    /// A first poll with accounting history, without accelerated aging or prior observations.
    static func vacantSnapshot(date: Date) -> ClusterSnapshot { var s = fixture(.colby, date: date)
        let hours = ["n8": 0.5, "n2": 6, "n10": 24, "n16": 168]
        for i in s.nodes.indices { let host = s.nodes[i]
            guard let age = hours[host.name] else { continue }
            s.nodes[i] = evicted(host, ended: date - age * 3600)
            s.telemetry?.nodes.removeValue(forKey: host.name) }
        s.pending = []
        return s }
    @discardableResult
    static func promoteHandoff(_ snapshot: inout ClusterSnapshot, prior: ClusterSnapshot) -> Bool {
        guard let next = snapshot.pending.first, let host = snapshot.nodes.firstIndex(where: { $0.name == "n7" }) else { return false }
        snapshot.nodes[host] = prior.nodes[host]
        snapshot.telemetry?.nodes["n7"] = prior.telemetry?.nodes["n7"]
        snapshot.nodes[host].jobs = [.init(starting: next, on: "n7")]
        snapshot.pending.removeFirst()
        return true }
    static let drills: [String: (source: String, node: String?, live: String?)] = [
        "w32-heli-on-station": ("w29-fire", nil, "fireHeli:c1"), "w32-heli-reinforcement": ("w29-fire", nil, "milHeli:c2"),
        "w32-meteor-debris": ("meteor", nil, "meteor:n7"), "w32-corpses": ("meteor", "n10", nil), "w32-truck-reinforcement": ("meteor", "n10", nil),
        "w32-wall-tiers": ("tinder", "n1", nil), "w32-wall-breach": ("tinder", "n1", nil), "w32-spill-overwhelm": ("colby-healthy", "n8", nil),
        "w32-embers": ("tinder", "n1", nil), "w32-moss-fire-scorch": ("tinder", "n1", nil)]
    private static let fixtureAges: [Substring: Double] = ["15m": 900, "4h": 14_400, "2d": 172_800, "1w": 604_800, "1m": 2_592_000]
    static func fixtureAge(_ shot: String, fallback: Double, strictSuffix: Bool = false) -> Double {
        shot.split(separator: "-", omittingEmptySubsequences: !strictSuffix).last.flatMap { fixtureAges[$0] } ?? fallback }
    private static func laborShot(_ shot: String, at date: Date, prior: inout ClusterSnapshot?) -> ClusterSnapshot {
        let age = fixtureAge(shot, fallback: 259_200)
        var snapshot = healthySnapshot(fixture(.colby, date: date))
        var readings: [String: GPUNodeTelemetry] = [:]
        let contrast = shot == "w40-extremes-contrast" || shot == "w40-ladder-mosaic" || shot == "w40-parked-vs-ruin-vs-vacant"
        let preferred = ["n13", "n14", "n15", "n16"].compactMap { host in snapshot.nodes.firstIndex { $0.name == host } }
        let indices = preferred.count == 4 ? preferred : Array(snapshot.nodes.indices.prefix(4))
        let modes = ["burn", "down", "parked", "calm"]
        var reservations: [ClusterReservation] = []
        for (position, i) in indices.enumerated() {
            let original = snapshot.nodes[i], mode = contrast ? modes[position] : shot
            let parked = mode.contains("parked"), down = mode.contains("down") || mode.contains("jobless") || mode.contains("camps-3plus")
            let calm = mode.contains("calm"), burn = mode.contains("burn") || mode.contains("thermal") || mode.contains("hazard")
            let active = !down && !calm && !parked
            let runs = active ? original.jobs.map { existing -> ClusterJob in
                var job = existing
                job.startTime = date - age
                return job
            } : []
            let resources = original.gres.map { usage($0, active ? $0.count : 0) }
            let node = ClusterNode(name: original.name, gres: resources, state: down ? "DRAIN" : active ? "ALLOCATED" : "IDLE",
                status: down ? .drain : active ? .busy : .idle, stateLabel: down ? "Drained" : active ? "Allocated" : "Idle",
                jobs: runs, memoryMB: .init(total: 524_288, allocated: active ? 490_000 : 0),
                lastBusyAt: calm ? date - age : nil, lastJobEnd: calm ? date - age : nil,
                trend: .init(duty30m: burn ? 0.98 : 0, duty3d: burn ? 0.97 : 0, wear24h: mode.contains("hazard") ? 1 : 0,
                    thermal30m: burn ? 0.96 : 0, downSince: down ? date - age : nil, lastActiveAt: parked ? date - age : nil))
            snapshot.nodes[i] = node
            if parked {
                reservations.append(.init(name: "standby-\(node.name)", nodes: [node.name], start: date - age, end: date + age))
            }
            let count = resources.reduce(0) { $0 + $1.count }
            let utilization = active ? 95.0 : 0.0
            let devices = (0..<count).map { GPUDeviceTelemetry(index: $0, name: node.gpuType, utilizationPercent: utilization,
                memoryUsedMiB: active ? 75_000 : 0, memoryTotalMiB: 80_000, powerDrawWatts: active ? 620 : 35) }
            readings[node.name] = .init(name: node.name, devices: devices)
        }
        snapshot.telemetry = .init(sampledAt: date, nodes: readings)
        snapshot.reservations = reservations
        if let target = indices.first.map({ snapshot.nodes[$0].name }), contrast || shot.contains("queue") {
            snapshot.pending = [.init(id: "w40-queue", user: "qzhou29", name: "waiting crew",
                reason: shot.contains("begintime") ? "BeginTime" : "Priority", limitSeconds: 3_600,
                startEstimate: date + 900, reqNodes: [target], submittedAt: date - age)]
        }
        if shot.contains("layoff") || shot.contains("clean-finish") || shot.contains("camp") || contrast {
            prior = healthySnapshot(fixture(.colby, date: date - 1))
            var terminals: [String: String] = [:]
            let current = Set(snapshot.nodes.flatMap(\.jobs).map(\.id))
            for job in prior?.nodes.flatMap(\.jobs) ?? [] where !current.contains(job.id) {
                terminals[job.id] = shot.contains("clean") ? "COMPLETED" : "OUT_OF_MEMORY"
            }
            snapshot.terminalStates = terminals
        }
        return snapshot
    }
    /// Synthetic observations only: the normal allocator, duration bank, traffic and incident solvers own the picture.
    private static func deepShot(_ shot: String, at date: Date, prior: inout ClusterSnapshot?) -> ClusterSnapshot {
        var s = healthySnapshot(fixture(.colby, date: date))
        let age = fixtureAge(shot, fallback: 86_400)
        let groups = s.nodes.indices.filter { s.nodes[$0].gpuCount >= 2 && s.nodes[$0].profile != "mig" }
        let indices = shot.contains("parking") || shot.contains("freight") || shot.contains("shanty") ? Array(groups) : Array(groups.suffix(4))
        let names = indices.map { s.nodes[$0].name }, count = indices.reduce(0) { $0 + s.nodes[$1].gpuCount }
        let members = Dictionary(uniqueKeysWithValues: indices.map { k in
            (s.nodes[k].name, (0..<s.nodes[k].gpuCount).map { AllocatedGPU(index: $0, type: nil) })
        })
        let fabric = shot.contains("cascade"), freight = shot.contains("freight") || shot.contains("parking")
        let fire = shot.contains("burn") || shot.contains("mixed") || shot.contains("hospital") || shot.contains("triage")
        var hosts = [String: GPUNodeTelemetry](), leases = [SnapshotLease]()
        for (idx, k) in indices.enumerated() {
            let old = s.nodes[k], n = old.gpuCount, id = fabric ? "fabric-run" : "batch-\(old.name)"
            let duration = shot.contains("street") ? 3600 * expm1([0.0, 2, 5, 8][idx % 4]) : age
            let spread = shot.contains("petals") || shot.contains("street")
            let throttle = shot.contains("mixed") || spread && idx == 1, fault = spread && idx == 2
            let use = fire || throttle ? 100.0 : 74.0
            let kind: GPUApp.Archetype = spread ? [.serve, .train, .eval, .other][idx % 4] : .train
            let slots = fabric ? count : n
            let job = ClusterJob(id: id, user: "operator", name: "compute", state: "RUNNING", elapsedSeconds: Int(duration),
                limitSeconds: Int(2 * duration + 3600), remainingSeconds: Int(duration + 3600),
                nodeList: fabric ? names.joined(separator: ",") : old.name, reason: "",
                gpuRequests: [.init(type: nil, count: slots)], cpus: 32, memoryMB: 131072,
                allocatedGPUs: fabric ? members : [old.name: members[old.name]!], startTime: date - duration,
                efficiency: .init(rssMB: spread ? 4096 : 119000, reqMemMB: 131072, cpuEfficiency: spread ? 0.04 : 0.93,
                                  diskWriteBps: Double(slots) * (freight ? 1e9 : 8e6), restarts: fault ? 4 : 0, observedAt: date))
            let mem = old.memoryMB?.total ?? 524288
            s.nodes[k] = ClusterNode(name: old.name, gres: old.gres.map { usage($0, $0.count) }, state: "ALLOCATED",
                status: .busy, stateLabel: "Allocated", jobs: [job], memoryMB: .init(total: mem, allocated: mem),
                trend: .init(duty30m: use / 100, duty3d: use / 100, thermal30m: fire || throttle || fabric ? 1 : 0.4,
                             faults2d: fault ? 4 : 0, hwFault: 0))
            let devices = (0..<n).map { i in
                GPUDeviceTelemetry(index: i, name: old.gpuType, utilizationPercent: use, memoryUsedMiB: 73000,
                    memoryTotalMiB: 80000, powerDrawWatts: fire ? 650 : 340, temperatureCelsius: fire ? 96 : 62,
                    clockMHz: throttle ? 840 : 1620, clockMaxMHz: 1620, fanPercent: fire ? 98 : 50,
                    eccUncorrected: fault ? 3 : 0, throttleMask: throttle ? 0x60 : 0,
                    nvlinkTxBps: 27e9, pcieTxBps: freight ? 12e9 : 1e9, archetype: kind, apps: [.init(archetype: kind, usedMiB: 73000)])
            }
            hosts[old.name] = .init(name: old.name, devices: devices, fabricTxBps: fabric ? 12e9 : 0,
                                     peers: (1..<n).map { .init(a: $0 - 1, b: $0, lanes: 8) })
            if spread { leases.append(.init(id: "lease-\(k)", profile: nil, state: "active", jobID: id, jobState: "RUNNING",
                node: old.name, expiresAt: date + 3600, successorJobID: "queued-\(k)", stage: "running", queuedCount: 5)) }
        }
        s.telemetry = .init(sampledAt: date, nodes: hosts); s.leases = leases
        if shot.contains("shanty") {
            prior = s; s.terminalStates = [:]
            for k in indices {
                for j in s.nodes[k].jobs { s.terminalStates?[j.id] = "OUT_OF_MEMORY" }
                s.nodes[k] = evicted(s.nodes[k], ended: date - age)
            }
            s.telemetry = nil
        }
        return s
    }
    static let handoffPlots: [String: [(host: String, terminal: String)]] = [
        "handoff": [("n7", "COMPLETED")], "outbreak": [("n7", "FAILED")],
        "meteor": [("n7", "COMPLETED"), ("n10", "FAILED")], "lifecycle": [("n7", "COMPLETED")]]
    static func replay(_ shot: String, at date: Date, prior: inout ClusterSnapshot?, ledger: SiteLifecycleLedger, observedAt: Date? = nil) throws -> ClusterSnapshot {
        let scenario = drills[shot]?.source ?? shot
        if scenario.hasSuffix(".json") {
            return try readSnapshot(URL(fileURLWithPath: scenario)).stamped(at: date) }
        switch scenario.prefix(4) {
        case "w43-", "w44-": return deepShot(scenario, at: observedAt ?? date, prior: &prior)
        case "w40-": return laborShot(scenario, at: observedAt ?? date, prior: &prior)
        default: break
        }
        if let layout = scenarioPlots[scenario] {
            var s = layout.inDemo ? fixture(.demo, date: date) : ClusterSnapshot(generatedAt: date, nodes: [], pending: [])
            for (i, row) in layout.rows.enumerated() {
                let node = row.node("n\(i + 1)", observedAt: observedAt ?? date, ledger: ledger)
                if layout.inDemo { s.nodes[i] = node } else { s.nodes.append(node) }
                if let utilization = row.utilization {
                    if s.telemetry == nil { s.telemetry = .init(sampledAt: date, nodes: [:]) }
                    s.telemetry?.nodes[node.name] = .init(name: node.name, devices: [.init(index: 0, name: node.gpuType, utilizationPercent: utilization)]) } }
            s.pending = []
            return s }
        func colby() -> ClusterSnapshot { healthySnapshot(fixture(.colby, date: date)) }
        func index(_ host: String, in s: ClusterSnapshot) -> Int { s.nodes.firstIndex { $0.name == host }! }
        func ticket(_ host: String, _ slot: Int, _ count: Int) -> PendingJob {
            PendingJob(id: "98\(host.dropFirst())0\(slot)", user: slot == 3 ? "qzhou29" : "vjain",
                name: "forecast", reason: slot == 1 ? "Priority" : "Resources", limitSeconds: 43_200,
                gpuRequests: [.init(type: nil, count: count)], reqNodes: [host], submittedAt: date.addingTimeInterval(-Double(5 - slot) * 570)) }
        lazy var s = colby()
        switch scenario {
        case "civic": return fixture(.civic, date: date)
        case "colby", "canyon": return fixture(.colby, date: date)
        case "leisure":
            s = fixture(.colby, date: date); s.pending = []; prior = s
        case "vacant": return vacantSnapshot(date: observedAt ?? date)
        case "shift": return shiftSnapshot(date: date)
        case "w32-camp-laidoff": prior = decaySnapshot(date: date, used: 6, count: 8); fallthrough
        case "decay": return decaySnapshot(date: date, used: 1, count: 8)
        case "incidents": return try disruptionSnapshot(date: date)
        case "shroud", "colby-healthy": return colby()
        case "stage", "rebirth", "restoration":
            if scenario == "restoration" { s = try drainedSnapshot(s, node: "n8") }
            let dead = try drainedSnapshot(s, node: "n7")
            for n in dead.nodes where RuinTier.tier(for: n)?.dark == true { for id in CityAtlasLayout.plotIDs(for: n) { ledger.inject(id, down: 86_400) } }
            if scenario == "stage" { return dead }
            prior = dead
        case "maintenance", "w29-gpu", "w29-fire", "wall-fire", "ruin-repair":
            func busy(_ host: String, _ left: Int, _ memory: Int? = nil) -> ClusterNode {
                let gpu = memory == nil, job = runningJob("run-\(host)", user: gpu ? "avery" : "riley", name: gpu ? "forecast" : "analysis",
                    host: host, elapsed: 7200 - left, limit: 7200, requests: gpu ? [.init(type: "a100", count: 1)] : nil)
                return .init(name: host, gres: gpu ? [busyA100] : [], state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [job],
                    cpu: memory.map { _ in .init(total: 64, allocated: 64) }, memoryMB: memory.map { .init(total: 128000, allocated: $0) },
                    kind: gpu ? .gpu : .cpu, partitions: gpu ? [] : ["normal"]) }
            let nodes = [busy("n1", 5400), busy("n2", 600)], islands = scenario == "w29-fire" || scenario == "maintenance" ? [busy("c1", 720, 119000), busy("c2", 3600, 36000)] : []
            if scenario != "maintenance" { return .init(generatedAt: date, nodes: nodes, pending: [], cpuNodes: islands) }
            let service = ClusterNode(name: "n3", gres: [usage(busyA100, 0)], state: "MAINT", status: .drain, stateLabel: "Maintenance", jobs: [])
            let queue = (1...4).map { n in PendingJob(id: "gpu-\(n)", user: "visitor", name: "forecast", reason: "Resources",
                limitSeconds: 3600, gpuRequests: [.init(type: "a100", count: 1)], startEstimate: date + 600, submittedAt: date - 9000) }
            // Keep the tier queued without triggering the independent cluster-wide abyssal crisis.
            let spare = ClusterNode(name: "n4", gres: [idleH200], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
            return .init(generatedAt: date, nodes: nodes + [service, spare], pending: queue, cpuNodes: islands,
                cpuPending: (1...12).map { .init(id: "cpu-\($0)", user: "visitor", name: "analysis", reason: "Priority", limitSeconds: 3600, partition: "normal") },
                reservations: [.init(name: "MAINT", nodes: ["n3"], start: date - 600, end: date + 2700)])
        case "w41-deck-busy", "w41-cargo-run", "w41-idle-vs-hot", "w41-crash-salvage":
            // W41 §9.3: c1 slammed (112/128 cores, 1.3/1.4 TB, 3 RUNNING jobs) coupled to n1's 95 % GPU block by user riley;
            // c2 online at 0 %. The crash drill drains c1 from that slammed prior so the lift sinks, splashes and is salvaged.
            func job(_ id: String, _ host: String, gpu: Bool) -> ClusterJob { runningJob(id, user: "riley", name: gpu ? "forecast" : "prep",
                host: host, elapsed: 1800, limit: 43_200, requests: gpu ? [.init(type: "a100", count: 1)] : nil) }
            let gpu = ClusterNode(name: "n1", gres: [busyA100], state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [job("w41-g", "n1", gpu: true)])
            func island(_ host: String, busy: Bool) -> ClusterNode {
                return .init(name: host, gres: [], state: busy ? "ALLOCATED" : "IDLE", status: busy ? .busy : .idle, stateLabel: busy ? "Allocated" : "Idle",
                    jobs: busy ? (1...3).map { job("w41-c\($0)", host, gpu: false) } : [], cpu: .init(total: 128, allocated: busy ? 112 : 0),
                    memoryMB: .init(total: 1_468_006, allocated: busy ? 1_300_000 : 0), kind: .cpu, partitions: ["normal"]) }
            let hotFirst = scenario != "w41-idle-vs-hot"
            var w41 = ClusterSnapshot(generatedAt: date, nodes: [gpu], pending: [],
                                      cpuNodes: [island("c1", busy: hotFirst), island("c2", busy: !hotFirst)])
            w41.telemetry = .init(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [.init(index: 0, name: "A100", utilizationPercent: 95)])])
            guard scenario == "w41-crash-salvage" else { return w41 }
            prior = w41
            return try drainedSnapshot(w41, node: "c1")
        case let recipe where handoffPlots[recipe] != nil:
            if scenario == "handoff" || scenario == "meteor" { s.pending = [ticket("n7", 1, 1)] }
            prior = s
            s.terminalStates = [:]
            for (host, terminal) in handoffPlots[recipe]! {
                let i = index(host, in: s), node = s.nodes[i], gpu = node.gres[0], job = node.jobs[0]
                s.terminalStates?[job.id] = terminal
                s.nodes[i] = .init(name: host, gres: [usage(gpu, 0)], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
                s.telemetry?.nodes[host] = .init(name: host, devices: (0..<gpu.count).map {
                    .init(index: $0, name: gpu.gpuType, utilizationPercent: 0, memoryUsedMiB: 0, memoryTotalMiB: gpu.vramGB * 1024)
                }) }
        case "lease":
            s.leases = [.init(id: "train", profile: nil, state: "active", jobID: s.nodes[index("n15", in: s)].jobs.first?.id,
                              jobState: "RUNNING", node: "n15", expiresAt: date.addingTimeInterval(7200))]
        case "thermal":
            prior = s
            s.telemetry?.sampledAt = date
            s.telemetry?.nodes["n2"]?.devices[1].temperatureCelsius = 84
        case "stalled":
            if let total = s.telemetry?.nodes["n7"]?.devices.first?.memoryTotalMiB {
                s.telemetry?.nodes["n7"]?.devices[0].utilizationPercent = 4
                s.telemetry?.nodes["n7"]?.devices[0].memoryUsedMiB = total * 0.95 }
        case "backlog":
            for i in s.nodes.indices { s.nodes[i].gres = s.nodes[i].gres.map { usage($0, $0.count) } }
            s.pending = (1...4).map { ticket("n15", $0, 1) }
            s.telemetry?.nodes["n15"]?.devices[0].temperatureCelsius = 84
        case "avenue":
            // The two allocated hosts across the local street share one distributed allocation.
            let a = index("n1", in: s), b = index("n10", in: s)
            let distributed = runningJob("97251", user: "avery", name: "ocean", host: "n1,n10", elapsed: 42_300, limit: 43_200,
                requests: [.init(type: nil, count: 2)], allocation: ["n1": [.init(index: 1, type: s.nodes[a].gres[0].gpuType)],
                    "n10": [.init(index: 0, type: s.nodes[b].gres[0].gpuType)]])
            s.nodes[a].jobs[s.nodes[a].jobs.count - 1] = distributed
            s.nodes[b].jobs[0] = distributed
            for (i, host) in ["n2", "n10", "n1", "n15"].enumerated() {
                for slot in 1...(i + 1) { s.pending.append(ticket(host, slot, slot == 1 ? i + 1 : 1)) } }
            s.reservations = [.init(name: "inspection", nodes: ["n15"], start: date.addingTimeInterval(2400), end: date.addingTimeInterval(9600)),
                              .init(name: "service", nodes: ["n7", "n8"], start: date.addingTimeInterval(-600), end: date.addingTimeInterval(18000))]
            s.telemetry?.nodes["n15"]?.devices[0].memoryUsedMiB = 10 * 1024
            s.telemetry?.nodes["n15"]?.devices[1].memoryUsedMiB = 110 * 1024
            prior = s
            s.telemetry?.nodes["n15"]?.devices[0].memoryUsedMiB = 110 * 1024
            s.telemetry?.nodes["n15"]?.devices[1].memoryUsedMiB = 40 * 1024
        default:
            s = fixture(.demo, date: date)
            let idle = scenario == "idle"
            if idle || scenario == "full" {
                for i in s.nodes.indices where idle || s.nodes[i].status != .drain {
                    s.nodes[i].gres = s.nodes[i].gres.map { usage($0, idle ? 0 : $0.count) }
                    if idle { s.nodes[i].jobs = [] } }
                if idle { s.pending = [] } } }
        return s }
    /// Hold hardware, job age and capacity constant across four different loads.
    static func shiftSnapshot(date: Date) -> ClusterSnapshot { var snapshot = fixture(.colby, date: date)
        let host = snapshot.nodes.firstIndex { $0.name == "n15" }!
        let devices = [2.0, 18, 72, 99].enumerated().map { index, load in
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: load,
                               memoryUsedMiB: index == 0 ? 133_120 : 1_400 * load, memoryTotalMiB: 144_384) }
        snapshot.nodes[host].jobs[0].allocatedGPUs = ["n15": devices.indices.map { AllocatedGPU(index: $0, type: "h200") }]
        snapshot.telemetry?.nodes["n15"] = .init(name: "n15", devices: devices)
        snapshot.telemetry?.sampledAt = date
        return snapshot }
    /// One queue observation with a distributed lease winding down while
    /// three other nodes finish work, stand empty, and lose contact.
    private static func disruptionSnapshot(date: Date) throws -> ClusterSnapshot {
        var snapshot = try drainedSnapshot(fixture(.colby, date: date), node: "n8")
        snapshot = try drainedSnapshot(snapshot, node: "n2")
        let lease = runningJob("88001", user: "qzhou29", name: "distributed-train", host: "n1,n10",
            elapsed: 42_300, limit: 43_200, requests: [.init(type: nil, count: 2)])
        for i in snapshot.nodes.indices { let node = snapshot.nodes[i]
            switch node.name {
            case "n1", "n10": snapshot.nodes[i].jobs[0] = lease
            case "n7", "n2": let state = node.name == "n7" ? "DRAINING" : "DOWN"
                snapshot.nodes[i] = ClusterNode(name: node.name, gres: node.gres, state: state, status: .drain,
                                                stateLabel: state.capitalized, jobs: node.jobs, cpu: node.cpu, memoryMB: node.memoryMB)
            default: break } }
        return snapshot }
    /// Every RUNNING job reports `seconds` elapsed, with its wall limit
    /// widened past it so progress stays below one.
    static func withRunningElapsed(_ snapshot: ClusterSnapshot, seconds: Int) -> ClusterSnapshot {
        mapNodes(snapshot) { input in
            var node = input
            for i in node.jobs.indices where node.jobs[i].state == "RUNNING" { let job = node.jobs[i], limit = max(job.limitSeconds ?? 0, seconds + 1)
                node.jobs[i] = ClusterJob(id: job.id, user: job.user, name: job.name, state: job.state,
                                         elapsedSeconds: seconds, limitSeconds: limit, remainingSeconds: limit - seconds,
                                         nodeList: job.nodeList, reason: job.reason, gpuRequests: job.gpuRequests,
                                         partition: job.partition, cpus: job.cpus, memoryMB: job.memoryMB) }
            return node } }
    private static func runningJob(_ id: String, user: String, name: String, host: String, elapsed: Int, limit: Int,
                                   requests: [JobGPURequest]? = nil, allocation: [String: [AllocatedGPU]]? = nil) -> ClusterJob {
        .init(id: id, user: user, name: name, state: "RUNNING", elapsedSeconds: elapsed, limitSeconds: limit,
            remainingSeconds: limit - elapsed, nodeList: host, reason: "", gpuRequests: requests, allocatedGPUs: allocation) }
    struct ScenarioPlot {
        let status: NodeStatus
        var hours: Double? = nil, utilization: Double? = nil
        @MainActor func node(_ name: String, observedAt: Date, ledger: SiteLifecycleLedger) -> ClusterNode {
            let busy = status == .busy, state = busy ? "ALLOCATED" : status.rawValue.uppercased()
            let gpu = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 1, used: busy ? 1 : 0)
            let jobs = busy ? [runningJob("4821900", user: "avery", name: "forecast-rl", host: name, elapsed: 3_600, limit: 7_200)] : []
            if status == .drain, let hours { ledger.inject(name, down: hours * 3600) }
            return .init(name: name, gres: [gpu], state: state, status: status, stateLabel: status == .drain ? "Draining" : state.capitalized,
                jobs: jobs, lastJobEnd: status == .idle ? hours.map { observedAt - $0 * 3600 } : nil) } }
    static let scenarioPlots: [String: (rows: [ScenarioPlot], inDemo: Bool)] = [
        "allocated": ([.init(status: .busy)], true), "free": ([.init(status: .idle)], true),
        "drained": ([.init(status: .drain)], true), "unknown": ([.init(status: .unknown)], true),
        "w32-green-continuum": ([0.5, 2, 6, 24, 168, 336].map { .init(status: .idle, hours: $0) }, false),
        "w32-down-curve": ([1.0, 6, 24].map { .init(status: .drain, hours: $0) }, false),
        "tinder": (Array(repeating: .init(status: .idle, hours: 336), count: 3), false),
        "w32-allocated-underused": ([.init(status: .busy, utilization: 3)], false)] }

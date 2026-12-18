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
            trend: values.optional(.trend), cpuHardware: values.optional(.cpuHardware)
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
    var powerDrawWatts: Double?, temperatureCelsius: Double?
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
            powerDrawWatts != nil || temperatureCelsius != nil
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
    var reportedPower: (watts: Double, count: Int)? { sum(\.powerDrawWatts) { $0.isFinite && $0 >= 0 } }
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


import Foundation

enum NodeStatus: String, Codable, Sendable {
    case idle, partial, busy, drain, unknown
}

enum GPUTier: String, CaseIterable, Sendable {
    case h200, rtxpro6000, a100, l40s, l4, mig, other

    var shortLabel: String {
        switch self {
        case .rtxpro6000: "RTX"
        case .other: "Other"
        default: rawValue.uppercased()
        }
    }

    var displayName: String {
        switch self {
        case .rtxpro6000: "RTX Pro 6000"
        case .mig: "MIG slice"
        case .other: "Other GPU"
        default: shortLabel
        }
    }
}

struct TierEntry: Identifiable, Sendable {
    let node: ClusterNode
    let gres: GPUResource

    var id: String { "\(node.name):\(gres.gpuType)" }
}

struct TierSection: Identifiable, Sendable {
    let tier: GPUTier
    let entries: [TierEntry]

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

struct ClusterHeadline: Equatable, Sendable {
    let primary: String
    let secondary: String?
    let statusKey: NodeStatus
}

struct JobGPURequest: Hashable, Codable, Sendable {
    let type: String?
    /// `squeue %b` reports the requested GRES count per node.
    let count: Int
}

struct AllocatedGPU: Hashable, Codable, Sendable {
    let index: Int?
    let type: String?
}

struct ClusterJob: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let user: String
    let name: String
    let state: String
    let elapsedSeconds: Int?
    let limitSeconds: Int?
    let remainingSeconds: Int?
    let nodeList: String
    let reason: String
    var gpuRequests: [JobGPURequest]? = nil
    var partition: String? = nil
    var cpus: Int? = nil
    var memoryMB: Int? = nil
    var dependency: String? = nil
    var reservation: String? = nil
    var allocatedGPUs: [String: [AllocatedGPU]]? = nil
    var startTime: Date? = nil
    var startEstimate: Date? = nil

    var holdsAllocation: Bool {
        switch state {
        case "RUNNING", "STARTING", "COMPLETING", "CONFIGURING", "SUSPENDED", "STOPPED", "RESIZING": true
        default: false
        }
    }

    var requestedGPUCount: Int? { gpuRequests?.reduce(0) { $0 + $1.count } }
    var requestsGPU: Bool { gpuRequests?.contains { $0.count > 0 } == true }
    var queueKind: NodeComputeKind { .forJob(partition: partition, requestsGPU: requestsGPU) }

    var pendingJob: PendingJob {
        PendingJob(
            id: id, user: user, name: name, reason: reason.isEmpty ? "Pending" : reason,
            limitSeconds: limitSeconds, gpuRequests: gpuRequests,
            partition: partition, cpus: cpus, memoryMB: memoryMB,
            nodeList: nodeList.isEmpty ? nil : nodeList, dependency: dependency, reservation: reservation,
            startEstimate: startEstimate
        )
    }

    static func remaining(elapsed: Int?, limit: Int?) -> Int? {
        guard let elapsed, let limit, elapsed >= 0, limit >= 0 else { return nil }
        return max(0, limit - elapsed)
    }

    var isFreeingSoon: Bool {
        state == "RUNNING" && remainingSeconds.map { (0..<1_800).contains($0) } == true
    }

    var progress: Double? {
        guard let elapsedSeconds, let limitSeconds, limitSeconds > 0 else { return nil }
        return min(1, max(0, Double(elapsedSeconds) / Double(limitSeconds)))
    }
}

struct GPUResource: Hashable, Codable, Sendable {
    let gpuType: String
    let profile: String
    var vramGB: Double
    let count: Int
    let used: Int?

    var free: Int? { used.map { max(0, count - $0) } }

    private static let tierRanks = Dictionary(uniqueKeysWithValues: GPUTier.allCases.enumerated().map {
        ($0.element.rawValue, $0.offset)
    })

    static func primaryFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        if (lhs.profile == "mig") != (rhs.profile == "mig") { return rhs.profile == "mig" }
        let lhsRank = tierRanks[lhs.profile] ?? Int.max
        let rhsRank = tierRanks[rhs.profile] ?? Int.max
        if lhsRank != rhsRank { return lhsRank < rhsRank }
        // Telemetry can fill in unknown VRAM without changing the primary device.
        if lhs.profile == "mig", lhs.vramGB != rhs.vramGB { return lhs.vramGB > rhs.vramGB }
        if lhs.profile != rhs.profile { return lhs.profile < rhs.profile }
        return lhs.gpuType < rhs.gpuType
    }
}

enum NodeComputeKind: String, Codable, Sendable {
    case gpu, cpu

    static func forJob(partition: String?, requestsGPU: Bool) -> Self {
        if requestsGPU || partition?.lowercased().contains("gpu") == true { return .gpu }
        return partition == nil ? .gpu : .cpu
    }
}

struct ClusterNode: Identifiable, Hashable, Codable, Sendable {
    var id: String { name }

    let name: String
    var gres: [GPUResource]
    let state: String
    let status: NodeStatus
    let stateLabel: String
    var jobs: [ClusterJob]
    var cpu: SchedulerAllocation? = nil
    var memoryMB: SchedulerAllocation? = nil
    var kind: NodeComputeKind = .gpu
    var partitions: [String] = []
    var lastBusyAt: Date? = nil
    var schedulerState: String? = nil
    var gpuUsageSource: String? = nil

    private var primaryGPU: GPUResource? {
        guard let first = gres.first else { return nil }
        return first.profile == "mig" ? gres.first { $0.profile != "mig" } ?? first : first
    }

    var gpuType: String { primaryGPU?.gpuType ?? "CPU" }
    var profile: String { primaryGPU?.profile ?? "cpu" }
    var vramGB: Double { primaryGPU?.vramGB ?? 0 }
    var gpuCount: Int { primaryGPU?.count ?? 0 }
    var acceptsAllocations: Bool { status != .drain && status != .unknown }
    var freeGPUCount: Int {
        acceptsAllocations ? gres.reduce(0) { $0 + ($1.free ?? 0) } : 0
    }
    var allocatedGPUCount: Int {
        acceptsAllocations ? gres.reduce(0) { $0 + ($1.used ?? 0) } : 0
    }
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

    static func nameOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    static func availabilityOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.isIdle == rhs.isIdle ? nameOrder(lhs, rhs) : lhs.isIdle
    }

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
        let unknown = unknownGPUCount
        let free = freeGPUCount
        if unknown == total { return "GPU usage unknown" }
        if unknown > 0 { return "\(free) known free · \(unknown) unknown" }
        if free == total { return "Available now" }
        if free > 0 { return "\(free) of \(total) GPUs free" }
        guard let freeInSeconds else { return "Allocated · release time unknown" }
        return "Allocated · \(DurationText.compact(freeInSeconds)) wall limit left"
    }

    var determiningJob: ClusterJob? {
        jobs.max { ($0.remainingSeconds ?? Int.max) < ($1.remainingSeconds ?? Int.max) }
    }
}

extension ClusterNode {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try values.decode(String.self, forKey: .name),
            gres: try values.decode([GPUResource].self, forKey: .gres),
            state: try values.decode(String.self, forKey: .state),
            status: try values.decode(NodeStatus.self, forKey: .status),
            stateLabel: try values.decode(String.self, forKey: .stateLabel),
            jobs: try values.decode([ClusterJob].self, forKey: .jobs),
            cpu: try values.decodeIfPresent(SchedulerAllocation.self, forKey: .cpu),
            memoryMB: try values.decodeIfPresent(SchedulerAllocation.self, forKey: .memoryMB),
            kind: try values.decodeIfPresent(NodeComputeKind.self, forKey: .kind) ?? .gpu,
            partitions: try values.decodeIfPresent([String].self, forKey: .partitions) ?? [],
            lastBusyAt: try values.decodeIfPresent(Date.self, forKey: .lastBusyAt),
            schedulerState: try values.decodeIfPresent(String.self, forKey: .schedulerState),
            gpuUsageSource: try values.decodeIfPresent(String.self, forKey: .gpuUsageSource)
        )
    }
}

struct PendingJob: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let user: String
    let name: String
    let reason: String
    let limitSeconds: Int?
    var gpuRequests: [JobGPURequest]? = nil
    var partition: String? = nil
    var cpus: Int? = nil
    var memoryMB: Int? = nil
    var nodeList: String? = nil
    var dependency: String? = nil
    var reservation: String? = nil
    var startEstimate: Date? = nil

    var requestedGPUCount: Int? { gpuRequests?.reduce(0) { $0 + $1.count } }

    var queueKind: NodeComputeKind {
        .forJob(partition: partition, requestsGPU: gpuRequests?.contains { $0.count > 0 } == true)
    }
}

struct MenuBarSummary: Equatable, Sendable {
    enum Tower: Equatable, Sendable { case open, working, offline, unknown }

    let text: String
    let towers: [(tier: GPUTier, state: Tower)]

    static func == (lhs: MenuBarSummary, rhs: MenuBarSummary) -> Bool {
        lhs.text == rhs.text && lhs.towers.elementsEqual(rhs.towers) {
            $0.tier == $1.tier && $0.state == $1.state
        }
    }
}

struct SchedulerAllocation: Hashable, Codable, Sendable {
    let total: Int?
    let allocated: Int?
    /// Slurm CPU states report idle separately from other (unavailable) cores.
    var idle: Int? = nil

    var free: Int? {
        if let idle { return idle }
        guard let total, let allocated else { return nil }
        return max(0, total - allocated)
    }

    var text: String {
        "\(allocated?.formatted() ?? "—") / \(total?.formatted() ?? "—")"
    }

    static func reported(total: Int?, allocated: Int?, idle: Int? = nil) -> Self? {
        let total = total.flatMap { $0 >= 0 ? $0 : nil }
        let allocated = allocated.flatMap { $0 >= 0 ? $0 : nil }
        let idle = idle.flatMap { $0 >= 0 ? $0 : nil }
        guard total != nil || allocated != nil || idle != nil else { return nil }
        return Self(total: total, allocated: allocated, idle: idle)
    }
}

struct SnapshotLease: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let profile: String?
    let state: String
    let jobID: String?
    let jobState: String?
    let node: String?
    let expiresAt: Date?
    var successorJobID: String? = nil
}

struct SnapshotSectionCoverage: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case complete, partial, unavailable
    }

    let status: Status
    let observedAt: Date?
    var partitions: [String]? = nil
}

struct ClusterSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    var nodes: [ClusterNode]
    var pending: [PendingJob]
    /// False when the source publishes no queue at all (Colby's HTML page), so
    /// an empty `pending` means "not reported" rather than "nothing queued".
    var queuePublished = true
    var jobsScope: String? = nil
    var leases: [SnapshotLease]? = nil
    var staleLeases: [SnapshotLease]? = nil
    var telemetry: GPUTelemetrySnapshot? = nil
    var incomplete: [String] = []
    var topologyFingerprint: String? = nil
    var cpuNodes: [ClusterNode] = []
    var cpuPending: [PendingJob] = []
    var reservationNodes: [String: Set<String>]? = nil
    var coverage: [String: SnapshotSectionCoverage]? = nil

    static let empty = ClusterSnapshot(generatedAt: .now, nodes: [], pending: [])

    /// Hub sections that may be absent even when the scheduler batch is
    /// current: topology and telemetry are best-effort, leases are optional.
    static let optionalHubFields: Set<String> = ["capacity.topology", "capacity.telemetry", "leases.leases"]

    /// `incomplete` minus the optional sections, augmented by explicit census coverage.
    var missingHubSchedulerFields: [String] {
        var missing = incomplete.filter { !Self.optionalHubFields.contains($0) }
        if let coverage {
            for (section, field) in [("nodes", "capacity.nodes"), ("jobs", "snapshot.jobs")] {
                if coverage[section]?.status != .complete || coverage[section]?.observedAt == nil {
                    if !missing.contains(field) { missing.append(field) }
                }
            }
        }
        return missing
    }

    var hasMissingHubSchedulerData: Bool { !missingHubSchedulerFields.isEmpty }

    /// Status-ribbon text when scheduler data is actually missing; nil when
    /// only optional sections are absent.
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
        var result = cpuPending.filter { seen.insert($0.id).inserted }
        for job in pending where job.queueKind == .cpu && seen.insert(job.id).inserted {
            result.append(job)
        }
        return result
    }

    var menuBarAvailabilityText: String {
        guard !nodes.isEmpty else { return "—" }
        let total = totalGPUs
        let unknown = unknownGPUs
        if unknown > 0, unknown == total { return "Unknown" }
        let counts = "\(freeGPUs)/\(total)"
        return unknown > 0 ? "\(counts) · \(unknown) unknown" : counts
    }

    private static func earliestSection(in sections: ArraySlice<TierSection>) -> (GPUTier, Int)? {
        var earliest: (GPUTier, Int)?
        for section in sections {
            if let seconds = section.soonestFreeSeconds, earliest.map({ seconds < $0.1 }) ?? true {
                earliest = (section.tier, seconds)
            }
        }
        return earliest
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
        let sections = tierSections
        let commuters = pending.lazy.filter { $0.queueKind == .gpu }.count
        let unknown = unknownGPUs

        func headline(_ primary: String, _ secondary: String?, _ status: NodeStatus) -> ClusterHeadline {
            var detail = secondary
            func append(_ part: String) { detail = detail.map { "\($0) · \(part)" } ?? part }
            if unknown > 0 { append("\(unknown) GPU\(unknown == 1 ? "" : "s") unknown") }
            if commuters > 0 { append("\(commuters) commuter\(commuters == 1 ? "" : "s") at the bridge") }
            return ClusterHeadline(primary: primary, secondary: detail, statusKey: status)
        }

        func estimate(_ label: String, in candidates: ArraySlice<TierSection>) -> String? {
            Self.earliestSection(in: candidates).map { tier, seconds in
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

    var menuBarSummary: MenuBarSummary {
        let towers = tierSections.flatMap { section in
            section.entries.map { entry in
                let state: MenuBarSummary.Tower = entry.node.acceptsAllocations
                    ? entry.gres.free.map { $0 > 0 ? .open : .working } ?? .unknown : .offline
                return (tier: section.tier, state: state)
            }
        }
        return MenuBarSummary(text: menuBarAvailabilityText, towers: towers)
    }
}

extension ClusterSnapshot {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            generatedAt: try values.decode(Date.self, forKey: .generatedAt),
            nodes: try values.decode([ClusterNode].self, forKey: .nodes),
            pending: try values.decode([PendingJob].self, forKey: .pending),
            queuePublished: try values.decode(Bool.self, forKey: .queuePublished),
            jobsScope: try values.decodeIfPresent(String.self, forKey: .jobsScope),
            leases: try values.decodeIfPresent([SnapshotLease].self, forKey: .leases),
            staleLeases: try values.decodeIfPresent([SnapshotLease].self, forKey: .staleLeases),
            telemetry: try values.decodeIfPresent(GPUTelemetrySnapshot.self, forKey: .telemetry),
            incomplete: try values.decode([String].self, forKey: .incomplete),
            topologyFingerprint: try values.decodeIfPresent(String.self, forKey: .topologyFingerprint),
            cpuNodes: try values.decodeIfPresent([ClusterNode].self, forKey: .cpuNodes) ?? [],
            cpuPending: try values.decodeIfPresent([PendingJob].self, forKey: .cpuPending) ?? [],
            reservationNodes: try values.decodeIfPresent([String: Set<String>].self, forKey: .reservationNodes),
            coverage: try values.decodeIfPresent([String: SnapshotSectionCoverage].self, forKey: .coverage)
        )
    }
}

/// Freshness-bounded state for a service observation.  It remains independent
/// from AppKit/SwiftUI so refresh race ordering is unit-testable.
enum SnapshotRefreshState: String, Sendable {
    case fresh, refreshing, stale, unavailable
}

struct ServiceStatusSnapshot: Sendable {
    let sourceID: String
    let attemptID: String
    let sequence: UInt64
    let observedAt: Date
    let staleAfter: Date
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
                  candidate.sequence > current.sequence
            else { return false }
        }
        snapshot = candidate
        return true
    }

    func freshness(at now: Date) -> SnapshotRefreshState {
        guard let snapshot else { return .unavailable }
        return now > snapshot.staleAfter ? .stale : snapshot.refreshState
    }
}

enum DurationText {
    /// A scheduler wall limit, with fractional hours or days.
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

    /// Relative panel timestamps show a single unit without rounding up.
    static func age(from timestamp: Date, to now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(timestamp)))
        if seconds >= 3_600 { return "\(seconds / 3_600)h" }
        if seconds >= 60 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }

    /// Router estimates use minutes expressed exactly instead of tenths of an hour.
    static func precise(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total < 60 { return "\(total)s" }
        let minutes = Int((Double(total) / 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 24 * 60 {
            return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
        }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }

    static func axisOffset(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "+\(minutes)m" }
        let hours = minutes / 60
        return hours >= 48 && hours % 24 == 0 ? "+\(hours / 24)d" : "+\(hours)h"
    }

    static func signed(_ seconds: Double) -> String {
        (seconds < 0 ? "−" : "+") + precise(abs(seconds))
    }

    static func remaining(until expiry: Date, now: Date) -> String {
        let seconds = expiry.timeIntervalSince(now)
        return seconds <= 0 ? "expired" : "\(precise(seconds)) left"
    }
}


/// How much a caller may trust a GPU telemetry snapshot at a given instant.
enum GPUTelemetryFreshness: Equatable, Sendable {
    case fresh, stale, unavailable
}

/// One physically reported GPU. Every metric stays optional: a device that did not report a
/// value is `nil`, never `0`.
struct GPUDeviceTelemetry: Equatable, Codable, Sendable {
    /// Missing indices can contribute to host aggregates, never to a slot.
    var index: Int?
    var name: String
    var utilizationPercent: Double? = nil
    var memoryUsedMiB: Double? = nil
    var memoryTotalMiB: Double? = nil
    var powerDrawWatts: Double? = nil
    var temperatureCelsius: Double? = nil

    var hasReading: Bool {
        utilizationPercent != nil || memoryUsedMiB != nil || memoryTotalMiB != nil ||
            powerDrawWatts != nil || temperatureCelsius != nil
    }
}

/// Measured GPU state for one scheduler node.
///
/// Aggregates only describe the devices that actually reported. Sums that would silently treat a
/// missing reading as zero are withheld (`nil`) instead.
struct GPUNodeTelemetry: Equatable, Codable, Sendable {
    var name: String
    var devices: [GPUDeviceTelemetry]

    /// Array order is unrelated to physical GPU order. Ambiguous indices
    /// are no better evidence than missing ones.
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

    /// Physical devices present in the sample for this node.
    var deviceCount: Int { devices.count }

    private func sum(
        _ key: KeyPath<GPUDeviceTelemetry, Double?>, valid: (Double) -> Bool
    ) -> (Double, Int)? {
        var total = 0.0
        var count = 0
        for device in devices {
            guard let value = device[keyPath: key], valid(value) else { continue }
            total += value
            count += 1
        }
        return count > 0 && total.isFinite ? (total, count) : nil
    }

    private static func validUtilization(_ value: Double) -> Bool { (0...100).contains(value) }

    var reportingDeviceCount: Int {
        devices.reduce(0) { $0 + ($1.utilizationPercent.map(Self.validUtilization) == true ? 1 : 0) }
    }
    var utilizationPercent: Double? {
        sum(\.utilizationPercent, valid: Self.validUtilization).map { $0 / Double($1) }
    }
    var isPartial: Bool { devices.contains { $0.utilizationPercent.map(Self.validUtilization) != true } }

    // Full-host sums are only meaningful with full coverage.
    var memoryUsedMiB: Double? { reportedMemory.flatMap { $0.count == deviceCount ? $0.used : nil } }
    var memoryTotalMiB: Double? { reportedMemory.flatMap { $0.count == deviceCount ? $0.total : nil } }
    var powerDrawWatts: Double? { reportedPower.flatMap { $0.count == deviceCount ? $0.watts : nil } }
    var reportedPower: (watts: Double, count: Int)? { sum(\.powerDrawWatts) { $0.isFinite && $0 >= 0 } }

    /// Partial coverage is acceptable for a maximum.
    var temperatureCelsius: Double? {
        devices.lazy.compactMap(\.temperatureCelsius).filter { $0.isFinite && $0 > -273.15 }.max()
    }

    /// Always aggregate numerator and denominator over exactly the same devices.
    var reportedMemory: (used: Double, total: Double, count: Int)? {
        var used = 0.0
        var total = 0.0
        var count = 0
        for device in devices {
            guard let deviceUsed = device.memoryUsedMiB, let deviceTotal = device.memoryTotalMiB,
                  deviceUsed.isFinite, deviceUsed >= 0, deviceTotal.isFinite, deviceTotal > 0 else { continue }
            used += deviceUsed
            total += deviceTotal
            count += 1
        }
        return count > 0 && used.isFinite && total.isFinite ? (used, total, count) : nil
    }
}

/// One decoded telemetry sample: the measured GPU state of a cluster at a single instant.
struct GPUTelemetrySnapshot: Equatable, Codable, Sendable {
    /// Longest age still considered live.
    static let freshWindow: TimeInterval = 60
    /// Clock-skew tolerance for samples stamped slightly in the future.
    static let futureTolerance: TimeInterval = 5

    static let empty = GPUTelemetrySnapshot()

    /// True when nothing has been read yet — no sample, no node, no failure.
    /// The HUD uses this to decide whether a telemetry file is attached at all,
    /// independently of which cluster data source is in use.
    var isEmpty: Bool {
        sampledAt == nil && nodes.isEmpty && readError == nil
    }

    /// Timestamp carried by the sample itself — never the file's modification time.
    var sampledAt: Date? = nil
    var nodes: [String: GPUNodeTelemetry] = [:]
    var readError: String? = nil
    var sourcePath: String? = nil

    func freshness(at now: Date) -> GPUTelemetryFreshness {
        guard let sampledAt else { return .unavailable }
        let age = now.timeIntervalSince(sampledAt)
        if age < -Self.futureTolerance { return .unavailable }
        if readError != nil { return .stale }
        return age <= Self.freshWindow ? .fresh : .stale
    }

    /// Keeps the last good reading visible while marking why it stopped updating.
    func markingReadError(_ message: String) -> GPUTelemetrySnapshot {
        var copy = self
        copy.readError = message
        return copy
    }
}


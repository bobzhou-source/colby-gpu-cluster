import Foundation

enum NodeStatus: String, Codable, Sendable {
    case idle
    case partial
    case busy
    case drain
    case unknown
}

enum GPUTier: String, CaseIterable, Sendable {
    case h200, rtxpro6000, a100, l40s, l4, mig, other

    var shortLabel: String {
        switch self {
        case .h200: "H200"
        case .rtxpro6000: "RTX"
        case .a100: "A100"
        case .l40s: "L40S"
        case .l4: "L4"
        case .mig: "MIG"
        case .other: "Other"
        }
    }

    var displayName: String {
        switch self {
        case .h200: "H200"
        case .rtxpro6000: "RTX Pro 6000"
        case .a100: "A100"
        case .l40s: "L40S"
        case .l4: "L4"
        case .mig: "MIG slice"
        case .other: "Other GPU"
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
            guard entry.node.status != .drain && entry.node.status != .unknown else { return total }
            return total + entry.gres.free
        }
    }
    var soonestFreeSeconds: Int? {
        entries
            .filter { $0.node.status != .drain && $0.node.status != .unknown && $0.gres.free == 0 }
            .compactMap { $0.node.freeInSeconds }
            .min()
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

    var requestedGPUCount: Int? { gpuRequests?.reduce(0) { $0 + $1.count } }

    var progress: Double? {
        guard let elapsedSeconds, let limitSeconds, limitSeconds > 0 else { return nil }
        return min(1, max(0, Double(elapsedSeconds) / Double(limitSeconds)))
    }
}

struct GPUResource: Hashable, Codable, Sendable {
    let gpuType: String
    let profile: String
    let vramGB: Double
    let count: Int
    let used: Int

    var free: Int { max(0, count - used) }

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

struct ClusterNode: Identifiable, Hashable, Codable, Sendable {
    var id: String { name }

    let name: String
    let gres: [GPUResource]
    let state: String
    let status: NodeStatus
    let stateLabel: String
    var jobs: [ClusterJob]
    var cpu: SchedulerAllocation? = nil
    var memoryMB: SchedulerAllocation? = nil

    private var primaryGPU: GPUResource {
        guard let first = gres.first else { preconditionFailure("ClusterNode requires at least one GPU resource.") }
        return first.profile == "mig" ? gres.first { $0.profile != "mig" } ?? first : first
    }

    var gpuType: String { primaryGPU.gpuType }
    var profile: String { primaryGPU.profile }
    var vramGB: Double { primaryGPU.vramGB }
    var gpuCount: Int { primaryGPU.count }
    var freeGPUCount: Int {
        (status == .drain || status == .unknown) ? 0 : gres.reduce(0) { $0 + $1.free }
    }
    var totalGPUCount: Int { gres.reduce(0) { $0 + $1.count } }
    var isIdle: Bool { freeGPUCount > 0 }

    var freeInSeconds: Int? {
        jobs.compactMap(\.remainingSeconds).max()
    }

    var freeInText: String {
        if status == .unknown { return "Availability unknown" }
        if status == .drain { return "Unavailable" }
        if freeGPUCount == totalGPUCount { return "Available now" }
        if freeGPUCount > 0 { return "\(freeGPUCount) of \(totalGPUCount) GPUs free" }
        guard let freeInSeconds else { return "Allocated · release time unknown" }
        return "Allocated · \(DurationText.compact(freeInSeconds)) wall limit left"
    }

    var determiningJob: ClusterJob? {
        jobs.max { ($0.remainingSeconds ?? Int.max) < ($1.remainingSeconds ?? Int.max) }
    }
}

struct PendingJob: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let user: String
    let name: String
    let reason: String
    let limitSeconds: Int?
    var gpuRequests: [JobGPURequest]? = nil

    var requestedGPUCount: Int? { gpuRequests?.reduce(0) { $0 + $1.count } }
}

struct MenuBarSummary: Equatable, Sendable {
    enum Tower: Equatable, Sendable {
        case open
        case working
        case offline
    }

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

    var text: String {
        "\(allocated?.formatted() ?? "—") / \(total?.formatted() ?? "—")"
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
    var telemetry: GPUTelemetrySnapshot? = nil
    var incomplete: [String] = []
    var topologyFingerprint: String? = nil

    static let empty = ClusterSnapshot(generatedAt: .now, nodes: [], pending: [])

    var freeGPUs: Int { nodes.reduce(0) { $0 + $1.freeGPUCount } }
    var totalGPUs: Int { nodes.reduce(0) { $0 + $1.totalGPUCount } }
    var busyCount: Int {
        let drainedGPUs = nodes.reduce(0) { total, node in
            total + ((node.status == .drain || node.status == .unknown) ? node.totalGPUCount : 0)
        }
        return totalGPUs - freeGPUs - drainedGPUs
    }

    private static func earliestSection(in sections: [TierSection]) -> TierSection? {
        var earliest: TierSection?

        for section in sections {
            guard let seconds = section.soonestFreeSeconds else { continue }
            guard let current = earliest, let currentSeconds = current.soonestFreeSeconds else {
                earliest = section
                continue
            }
            if seconds < currentSeconds {
                earliest = section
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
        let bestOpenIndex = sections.firstIndex(where: { $0.openCount > 0 })
        let commuters = pending.count

        func appendingCommuters(to secondary: String?) -> String? {
            guard commuters > 0 else { return secondary }
            let commuterText = "\(commuters) commuter\(commuters == 1 ? "" : "s") at the bridge"
            guard let secondary else { return commuterText }
            return "\(secondary) · \(commuterText)"
        }

        if let bestOpenIndex {
            let bestOpen = sections[bestOpenIndex]
            let betterSection = Self.earliestSection(in: Array(sections[..<bestOpenIndex]))
            let secondary = betterSection.map {
                "Next best: \($0.tier.displayName) frees in ~\(DurationText.compact($0.soonestFreeSeconds))"
            }
            return ClusterHeadline(
                primary: "\(bestOpen.tier.displayName) is vacant",
                secondary: appendingCommuters(to: secondary),
                statusKey: .idle
            )
        }

        if let soonestSection = Self.earliestSection(in: sections) {
            return ClusterHeadline(
                primary: "All cities settled",
                secondary: appendingCommuters(
                    to: "Soonest: \(soonestSection.tier.displayName) frees in ~\(DurationText.compact(soonestSection.soonestFreeSeconds))"
                ),
                statusKey: .partial
            )
        }

        if nodes.contains(where: { $0.status != .drain }) {
            return ClusterHeadline(
                primary: "All cities settled",
                secondary: appendingCommuters(to: "No wall limits posted"),
                statusKey: .partial
            )
        }

        return ClusterHeadline(
            primary: "Province closed",
            secondary: appendingCommuters(to: "All cities are offline"),
            statusKey: .drain
        )
    }

    var menuBarSummary: MenuBarSummary {
        let towers = tierSections.flatMap { section in
            section.entries.map { entry in
                let state: MenuBarSummary.Tower
                if entry.node.status == .drain || entry.node.status == .unknown {
                    state = .offline
                } else if entry.gres.free > 0 {
                    state = .open
                } else {
                    state = .working
                }
                return (tier: section.tier, state: state)
            }
        }
        return MenuBarSummary(
            text: nodes.isEmpty ? "—" : "\(freeGPUs)/\(totalGPUs)",
            towers: towers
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
    static func compact(_ seconds: Int?) -> String {
        guard var seconds else { return "Unlimited" }
        seconds = max(0, seconds)
        if seconds < 90 { return "\(seconds)s" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return String(format: "%.1fh", Double(seconds) / 3_600) }
        return String(format: "%.1fd", Double(seconds) / 86_400)
    }
}

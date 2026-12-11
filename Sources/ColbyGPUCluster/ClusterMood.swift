import Foundation

/// Cluster weather band. Higher raw values are rougher.
enum WeatherTier: Int, CaseIterable, Equatable, Comparable, Sendable {
    case calm, active, surge, storm

    static func < (lhs: WeatherTier, rhs: WeatherTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Per-plot reading of one scheduler node. GPU plots that share a node share
/// the same load, jobs, and heat; `plotID` is what differs.
struct NodeMood: Sendable, Equatable {
    let plotID: String
    let nodeName: String
    let gpuTier: GPUTier
    /// Allocated GPU fraction for this node, or the civic CPU fraction. 0...1.
    let load: Double
    /// Fresh telemetry utilization in 0...1. Nil when the sample is missing or not fresh.
    let utilization: Double?
    let hasOwnJob: Bool
    let isHot: Bool
    let isDrained: Bool
    let hasDome: Bool
    let runningJobs: Int

    static func == (lhs: NodeMood, rhs: NodeMood) -> Bool {
        lhs.plotID == rhs.plotID
            && lhs.nodeName == rhs.nodeName
            && lhs.gpuTier.rawValue == rhs.gpuTier.rawValue
            && lhs.load == rhs.load
            && lhs.utilization == rhs.utilization
            && lhs.hasOwnJob == rhs.hasOwnJob
            && lhs.isHot == rhs.isHot
            && lhs.isDrained == rhs.isDrained
            && lhs.hasDome == rhs.hasDome
            && lhs.runningJobs == rhs.runningJobs
    }
}

/// One frame of cluster weather. Built from the scape; the renderer reads it,
/// it does not subscribe to the clock.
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
        now: Date
    ) -> ClusterMood {
        // Same ratio as `CityRenderer.clusterVitals(...).allocationFraction`.
        // Inlined so this stays nonisolated; that helper lives on the main-actor renderer.
        let fraction = allocationFraction(of: scape)
        let load = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let tier = tier(load: load, pendingGPU: pendingGPU)
        let fresh = telemetry.freshness(at: now) == .fresh
        var nodes: [String: NodeMood] = [:]
        nodes.reserveCapacity(scape.plots.count)
        var cpuLoad: [String: Double] = [:]
        if !scape.plots.isEmpty {
            cpuLoad.reserveCapacity(min(scape.plots.count, 32))
        }
        for plot in scape.plots {
            let node = plot.node
            let gpuTier: GPUTier = plot.isCivic ? .other : (GPUTier(rawValue: node.profile) ?? .other)
            let nodeLoad: Double
            if plot.isCivic {
                nodeLoad = clampedUnit(CivicActivity.fraction(for: node.cpu) ?? 0)
                cpuLoad[plot.id] = nodeLoad
            } else {
                nodeLoad = gpuAllocation(node)
            }
            let utilization = fresh ? telemetryUnit(telemetry.nodes[node.name]?.utilizationPercent) : nil
            let hot = !plot.isCivic && (nodeLoad >= 0.75 || (utilization ?? 0) >= 0.8)
            let domeTier: Bool
            switch gpuTier {
            case .h200, .rtxpro6000: domeTier = true
            default: domeTier = false
            }
            var running = 0
            var own = false
            for job in node.jobs {
                if job.state == "RUNNING" { running += 1 }
                if !own && identity.isOwn(job.user) { own = true }
            }
            nodes[plot.id] = NodeMood(
                plotID: plot.id,
                nodeName: node.name,
                gpuTier: gpuTier,
                load: nodeLoad,
                utilization: utilization,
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
            cpuLoadByPlotID: cpuLoad
        )
    }

    static let calm = ClusterMood(
        load: 0,
        pendingGPU: 0,
        pendingCPU: 0,
        tier: .calm,
        wind: wind(tier: .calm, load: 0),
        nodesByPlotID: [:],
        cpuLoadByPlotID: [:]
    )

    var ownJobPlotIDs: [String] {
        sortedPlotIDs { $0.hasOwnJob }
    }

    /// GPU plots whose node has at least one RUNNING job.
    var activePlotIDs: [String] {
        nodesByPlotID.compactMap { id, mood in
            mood.runningJobs > 0 && cpuLoadByPlotID[id] == nil ? id : nil
        }.sorted()
    }

    var drainedPlotIDs: [String] {
        sortedPlotIDs { $0.isDrained }
    }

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

    /// Walk-speed addition the navigator maps into its 1.0x...1.6x range.
    /// Calm 0, active 0.35, surge 0.6, storm 1.
    var walkBriskness: Double {
        switch tier {
        case .calm: 0
        case .active: 0.35
        case .surge: 0.6
        case .storm: 1.0
        }
    }

    private func sortedPlotIDs(_ include: (NodeMood) -> Bool) -> [String] {
        nodesByPlotID.compactMap { include($0.value) ? $0.key : nil }.sorted()
    }

    /// Lit and half plots over lit, half, and vacant GPU plots. Closed and unknown plots are omitted.
    private static func allocationFraction(of scape: CityScape) -> Double {
        var total = 0
        var used = 0
        for plot in scape.plots where !plot.isCivic {
            if plot.mode == .vacant { total += 1 }
            guard plot.mode == .lit || plot.mode == .half else { continue }
            total += 1
            used += 1
        }
        guard total > 0 else { return 0 }
        return Double(used) / Double(total)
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

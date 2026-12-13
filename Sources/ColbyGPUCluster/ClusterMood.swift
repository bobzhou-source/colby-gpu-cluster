import Foundation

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

    fileprivate init(device: GPUDeviceTelemetry) {
        isDeviceReading = true
        deviceCount = 1
        utilizationPercent = device.utilizationPercent
        temperatureCelsius = device.temperatureCelsius
        powerDrawWatts = device.powerDrawWatts
        memoryUsedMiB = device.memoryUsedMiB
        memoryTotalMiB = device.memoryTotalMiB
    }

    fileprivate init(node: GPUNodeTelemetry) {
        isDeviceReading = false
        deviceCount = node.deviceCount
        utilizationPercent = node.utilizationPercent
        temperatureCelsius = node.temperatureCelsius
        powerDrawWatts = node.powerDrawWatts
        memoryUsedMiB = node.memoryUsedMiB
        memoryTotalMiB = node.memoryTotalMiB
    }
}

/// Per-plot reading of one scheduler node. Plots share the same aggregate readings,
/// but only the slot reading is narrowed to one device when the topology matches.
struct NodeMood: Sendable, Equatable {
    let plotID: String
    let nodeName: String
    let gpuTier: GPUTier
    /// Allocated GPU fraction for this node, or the civic CPU fraction. 0...1.
    let load: Double
    /// Fresh telemetry utilization in 0...1. Nil when the sample is missing or not fresh.
    let utilization: Double?
    let temperatureCelsius: Double?
    let powerDrawWatts: Double?
    let memoryUsedMiB: Double?
    let memoryTotalMiB: Double?
    fileprivate let slotTelemetry: SlotTelemetry?
    var powerWattsPerDevice: Double? { slotTelemetry?.powerWattsPerDevice }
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
            && lhs.temperatureCelsius == rhs.temperatureCelsius
            && lhs.powerDrawWatts == rhs.powerDrawWatts
            && lhs.memoryUsedMiB == rhs.memoryUsedMiB
            && lhs.memoryTotalMiB == rhs.memoryTotalMiB
            && lhs.slotTelemetry == rhs.slotTelemetry
            && lhs.hasOwnJob == rhs.hasOwnJob
            && lhs.isHot == rhs.isHot
            && lhs.isDrained == rhs.isDrained
            && lhs.hasDome == rhs.hasDome
            && lhs.runningJobs == rhs.runningJobs
    }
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
        let aggregates = readings.mapValues(SlotTelemetry.init(node:))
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
            let gpuTier: GPUTier = plot.isCivic ? .other : (GPUTier(rawValue: node.profile) ?? .other)
            let nodeLoad: Double
            if plot.isCivic {
                nodeLoad = clampedUnit(CivicActivity.fraction(for: node.cpu) ?? 0)
                cpuLoad[plot.id] = nodeLoad
            } else {
                nodeLoad = gpuAllocation(node)
            }
            let aggregate = aggregates[node.name]
            let utilization = telemetryUnit(aggregate?.utilizationPercent)
            let hot = !plot.isCivic && ((aggregate?.temperatureCelsius ?? 0) >= hotTemperatureCelsius
                || (utilization ?? 0) >= 0.85 || (aggregate == nil && nodeLoad >= 0.75))
            let slot: SlotTelemetry?
            if !plot.isCivic, let devices = readings[node.name]?.devices,
               devices.count == plot.gpuCount, devices.indices.contains(plot.gpuIndex - 1) {
                slot = SlotTelemetry(device: devices[plot.gpuIndex - 1])
            } else {
                slot = aggregate
            }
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
            if own { ownIDs.append(plot.id) }
            if running > 0 && !plot.isCivic { activeIDs.append(plot.id) }
            if node.status == .drain { drainedIDs.append(plot.id) }
            nodes[plot.id] = NodeMood(
                plotID: plot.id,
                nodeName: node.name,
                gpuTier: gpuTier,
                load: nodeLoad,
                utilization: utilization,
                temperatureCelsius: aggregate?.temperatureCelsius,
                powerDrawWatts: aggregate?.powerDrawWatts,
                memoryUsedMiB: aggregate?.memoryUsedMiB,
                memoryTotalMiB: aggregate?.memoryTotalMiB,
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

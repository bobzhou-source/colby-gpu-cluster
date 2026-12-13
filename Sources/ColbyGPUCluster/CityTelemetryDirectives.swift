import Foundation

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
    }

    struct Plot: Equatable, Sendable {
        var vramFraction: Double?
        var vramBand: VRAMBand? {
            vramFraction.map { $0 >= 0.90 ? .critical : $0 >= 0.60 ? .warm : .normal }
        }
        var utilizationPercent: Double?
        var temperatureCelsius: Double?
        var powerWattsPerDevice: Double?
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
    }

    let plots: [String: Plot]
    let links: [Link]
    /// Keys are scheduler job IDs, shared by queued vehicles and campers.
    let queue: [String: QueueCue]
    let nextLeaseExpiry: Date?

    static let empty = Self(plots: [:], links: [], queue: [:], nextLeaseExpiry: nil)

    subscript(plotID: String) -> Plot? { plots[plotID] }

    static func make(scape: CityScape, mood: ClusterMood, telemetry: GPUTelemetrySnapshot, date: Date,
                     observation: WorldObservation?, identity: ClusterIdentity) -> Self {
        guard !scape.plots.isEmpty || observation != nil else { return .empty }
        let freshness = telemetry.freshness(at: date)
        let plotsByNode = Dictionary(grouping: scape.plots, by: \.node.name)
        // Slurm reports node allocation, not the physical device assigned to a job.
        // Anchor each job/queue route once per host, preferring an occupied block.
        let anchorByNode = plotsByNode.compactMapValues { plots in
            plots.first(where: { $0.mode == .lit })?.id ?? plots.first?.id
        }
        var links: [Link] = []
        var runningNodesByID: [String: Set<String>] = [:]
        for job in scape.runningJobs where job.state == "RUNNING" {
            let hosts = SlurmParser.expandNodeList(job.nodeList)
            runningNodesByID[job.id] = hosts
            let ids = hosts.sorted().compactMap { anchorByNode[$0] }
            for (source, destination) in zip(ids, ids.dropFirst()) {
                links.append(.init(jobID: job.id, sourcePlotID: source, destinationPlotID: destination))
            }
        }
        // A publisher can attach running jobs to node rows without reporting a hostlist.
        for (node, plots) in plotsByNode {
            guard let representative = plots.first else { continue }
            for job in representative.node.jobs where job.state == "RUNNING" {
                runningNodesByID[job.id, default: []].insert(node)
            }
        }

        var queue: [String: QueueCue] = [:]
        if let snapshot = observation?.snapshot {
            for job in snapshot.gpuPending + snapshot.allCPUPending {
                let reasonKey = job.reason.trimmingCharacters(in: CharacterSet(charactersIn: " ()")).lowercased()
                let isQuota = reasonKey.hasPrefix("assocgrp") || reasonKey.hasPrefix("qosgrp")
                    || reasonKey.hasPrefix("assocmax") || reasonKey.hasPrefix("qosmax")
                guard let kind = queueKind(reasonKey, isQuota: isQuota) else { continue }
                var hosts = Set<String>()
                switch kind {
                case .dependency:
                    for parent in dependencyJobIDs(job.dependency ?? job.reason) {
                        if let assigned = runningNodesByID[parent] { hosts.formUnion(assigned) }
                    }
                case .reservation:
                    for name in job.reservation?.split(separator: ",") ?? [] {
                        if let assigned = snapshot.reservationNodes?[name.trimmingCharacters(in: .whitespaces)] {
                            hosts.formUnion(assigned)
                        }
                    }
                    if hosts.isEmpty, let assigned = job.nodeList { hosts = SlurmParser.expandNodeList(assigned) }
                case .blocked:
                    break
                }
                queue[job.id] = QueueCue(kind: kind, targetPlotIDs: hosts.sorted().compactMap { anchorByNode[$0] },
                                         reason: job.reason, isQuota: isQuota)
            }
        }

        let (leases, nextExpiry) = liveLeases(observation: observation, date: date, plotsByNode: plotsByNode,
                                               runningNodesByID: runningNodesByID)
        var soonestByNode: [String: Int] = [:]
        for node in observation?.snapshot.nodes ?? plotsByNode.values.compactMap({ $0.first?.node }) {
            soonestByNode[node.name] = node.jobs.lazy.filter(\.isFreeingSoon).compactMap(\.remainingSeconds).min()
        }
        var soonestByTier: [GPUTier: Int] = [:]
        for section in observation?.snapshot.tierSections ?? [] { soonestByTier[section.tier] = section.soonestFreeSeconds }
        let routes = Dictionary((observation?.router?.estimate.candidates ?? []).map {
            ($0.gpuProfile.lowercased(), $0)
        }, uniquingKeysWith: { first, _ in first })
        var plots: [String: Plot] = [:]
        plots.reserveCapacity(scape.plots.count)
        for plot in scape.plots {
            var reading = Plot()
            reading.leases = leases[plot.id] ?? []
            let ownsLease = reading.leases.contains { $0.owner.map(identity.isOwn) == true }
            reading.isOwn = (plot.mode == .lit || plot.isCivic) && (ownsLease || mood.nodesByPlotID[plot.id]?.hasOwnJob == true)
            if !plot.isCivic {
                let sample = telemetry.nodes[plot.node.name]
                reading.isStale = freshness == .stale && sample != nil
                if freshness == .fresh, let slot = mood.slotTelemetry(plotID: plot.id) {
                    reading.vramFraction = memoryFraction(used: slot.memoryUsedMiB, total: slot.memoryTotalMiB)
                    reading.temperatureCelsius = slot.temperatureCelsius
                    reading.utilizationPercent = slot.utilizationPercent
                    reading.powerWattsPerDevice = slot.powerWattsPerDevice
                    if plot.mode == .lit {
                        // An average across free devices must not accuse an allocated slot.
                        // When the per-slot binding is unavailable, require every physical reading to agree.
                        reading.isStalled = slot.isDeviceReading ? isLowUtilization(slot.utilizationPercent)
                            : plot.node.freeGPUCount == 0 && slot.utilizationPercent != nil
                            && sample?.devices.allSatisfy { isLowUtilization($0.utilizationPercent) } == true
                    }
                }
                if plot.mode == .lit {
                    reading.freeingSoonSeconds = soonestByNode[plot.node.name]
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

    private static func liveLeases(observation: WorldObservation?, date: Date, plotsByNode: [String: [CityPlot]],
                                   runningNodesByID: [String: Set<String>]) -> ([String: [Lease]], Date?) {
        guard let observation else { return ([:], nil) }
        let closed = Set((observation.snapshot.staleLeases ?? []).map(\.id))
            .union(observation.hubEvents.lazy.filter { $0.type == .leaseClosed }.compactMap(\.leaseID))
        var result: [String: [Lease]] = [:]
        var nextExpiry: Date?
        for row in HarnessLeaseRow.rows(leases: observation.harness, board: observation.board)
            where !row.isStale && !closed.contains(row.id) && row.expiresAt.map({ $0 > date }) != false {
            guard !inactiveLeaseStates.contains(row.state?.lowercased() ?? "") else { continue }
            let label = Lease(id: row.id, jobLabel: row.jobLabel, purpose: row.purpose, owner: row.owner)
            guard label.jobLabel != nil || label.purpose != nil || label.owner != nil else { continue }
            let knownHosts = row.node.map(SlurmParser.expandNodeList) ?? []
            let hosts = knownHosts.isEmpty ? row.jobID.flatMap { runningNodesByID[$0] } ?? [] : knownHosts
            for host in hosts {
                guard let plots = plotsByNode[host] else { continue }
                func matchesProfile(_ plot: CityPlot) -> Bool {
                    guard let profile = row.profile, let resource = plot.gres else { return true }
                    return profile.caseInsensitiveCompare(resource.profile) == .orderedSame
                        || profile.caseInsensitiveCompare(resource.gpuType) == .orderedSame
                }
                let matching = plots.filter { matchesProfile($0) && $0.mode == .lit }
                if matching.isEmpty {
                    guard let plot = plots.first(where: matchesProfile) else { continue }
                    result[plot.id, default: []].append(label)
                } else {
                    for plot in matching { result[plot.id, default: []].append(label) }
                }
                if let expiry = row.expiresAt { nextExpiry = min(nextExpiry ?? expiry, expiry) }
            }
        }
        return (result, nextExpiry)
    }

    private static let inactiveLeaseStates: Set<String> = [
        "closed", "completed", "expired", "failed", "cancelled", "canceled", "retired", "released", "terminal",
    ]

    private static func memoryFraction(used: Double?, total: Double?) -> Double? {
        guard let used, let total, used.isFinite, total.isFinite, used >= 0, total > 0 else { return nil }
        return min(1, used / total)
    }

    private static func isLowUtilization(_ utilization: Double?) -> Bool {
        guard let utilization else { return false }
        return 0 <= utilization && utilization < 10
    }

    private static func queueKind(_ key: String, isQuota: Bool) -> QueueCue.Kind? {
        if key.hasPrefix("dependency") { return .dependency }
        if key.hasPrefix("reservation") { return .reservation }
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

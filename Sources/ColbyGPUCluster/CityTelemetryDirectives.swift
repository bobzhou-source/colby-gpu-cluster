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
                     observation: WorldObservation?, identity: ClusterIdentity, stalledPlotIDs: Set<String> = []) -> Self {
        guard !scape.plots.isEmpty || observation != nil else { return .empty }
        let freshness = telemetry.freshness(at: date)
        let plotsByNode = Dictionary(grouping: scape.plots, by: \.node.name)
        // Only a host-level reservation needs a generic endpoint. Dependencies
        // and distributed jobs use their own allocation anchors.
        let anchorByNode = plotsByNode.compactMapValues { plots in
            plots.first(where: { $0.mode == .lit })?.id ?? plots.first?.id
        }
        var links: [Link] = []
        var runningAnchors: [String: [String]] = [:]
        for job in scape.runningJobs where job.state == "RUNNING" {
            let ids = scape.allocations.anchors(for: job.id)
            runningAnchors[job.id] = ids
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
                    for parent in dependencyJobIDs(job.dependency ?? job.reason) {
                        if let assigned = runningAnchors[parent] { targets.formUnion(assigned) }
                    }
                case .reservation:
                    var hosts = Set<String>()
                    for name in job.reservation?.split(separator: ",") ?? [] {
                        if let assigned = snapshot.reservationNodes?[name.trimmingCharacters(in: .whitespaces)] {
                            hosts.formUnion(assigned)
                        }
                    }
                    if hosts.isEmpty, let assigned = job.nodeList { hosts = SlurmParser.expandNodeList(assigned) }
                    targets.formUnion(hosts.compactMap { anchorByNode[$0] })
                case .blocked:
                    break
                }
                queue[job.id] = QueueCue(kind: kind, targetPlotIDs: targets.sorted(),
                                         reason: job.reason, isQuota: isQuota, startEstimate: job.startEstimate)
            }
        }

        let (leases, nextExpiry) = liveLeases(observation: observation, date: date, allocations: scape.allocations)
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

    private static func liveLeases(observation: WorldObservation?, date: Date,
                                   allocations: AllocationLedger) -> ([String: [Lease]], Date?) {
        guard let observation else { return ([:], nil) }
        let ledger = CityLeaseLedger(observation: observation, allocations: allocations, at: date)
        var result: [String: [Lease]] = [:]
        var nextExpiry: Date?
        for id in ledger.entries.keys.sorted() {
            guard let entry = ledger.entries[id], let plotID = entry.plotID else { continue }
            let row = entry.row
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

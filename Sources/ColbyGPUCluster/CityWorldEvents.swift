import Foundation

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
                    currentAllocations: AllocationLedger? = nil) -> [Self] {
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
            if let old = oldNodes[name], old.status != node.status || old.state != node.state || old.stateLabel != node.stateLabel {
                for id in CityAtlasLayout.plotIDs(for: node) {
                    events.append(.nodeStateChanged(plotID: id, from: old.status, to: node.status, stateLabel: node.stateLabel))
                }
            }
            if freshTelemetry, let telemetry = current.telemetry.nodes[name], node.kind == .gpu,
               !node.gres.contains(where: { $0.profile == "mig" }) {
                for (index, id) in CityAtlasLayout.plotIDs(for: node).enumerated() {
                    guard let device = telemetry.device(at: index), let temp = device.temperatureCelsius,
                          temp >= ClusterMood.hotTemperatureCelsius else { continue }
                    if previousHasReading, let prior = previous.telemetry.nodes[name]?.device(at: index)?.temperatureCelsius,
                       prior >= ClusterMood.hotTemperatureCelsius { continue }
                    events.append(.nodeThermalHot(plotID: id, tempC: temp, utilPct: device.utilizationPercent))
                }
            }
        }

        let before = CityLeaseLedger(observation: previous, allocations: oldLedger, at: priorDate)
        let after = CityLeaseLedger(observation: current, allocations: newLedger, at: date)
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

    /// Time-driven lease edges must still fire when no publisher changes at the boundary.
    static func nextLeaseBoundary(in observation: WorldObservation, after date: Date) -> Date? {
        let successors = CityLeaseLedger.successors(in: observation)
        return CityLeaseLedger.activeRows(in: observation, at: date).values.compactMap { row -> Date? in
            guard let expiry = row.expiresAt else { return nil }
            let warning = expiry.addingTimeInterval(-CityLeaseLedger.warningWindow)
            return warning > date && !successors.contains(row.id) ? warning : expiry
        }.min()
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

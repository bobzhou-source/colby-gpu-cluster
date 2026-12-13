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
    case nodeThermalHot(plotID: String, tempC: Double, utilPct: Double)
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
                     at date: Date, previousAt: Date? = nil) -> [Self] {
        guard let previous else { return [] }
        let oldSnapshot = previous.snapshot
        let snapshot = current.snapshot
        let oldPending = Set(oldSnapshot.pending.lazy.map(\.id)).union(oldSnapshot.cpuPending.lazy.map(\.id))
        let newPending = Set(snapshot.pending.lazy.map(\.id)).union(snapshot.cpuPending.lazy.map(\.id))
        let oldNodes = Self.nodes(in: oldSnapshot)
        let newNodes = Self.nodes(in: snapshot)
        let oldJobs = ObservedJobs(oldNodes)
        let newJobs = ObservedJobs(newNodes)
        var events: [Self] = []

        var queued = oldPending
        for job in snapshot.pending where queued.insert(job.id).inserted { events.append(.jobQueued(job: job)) }
        for job in snapshot.cpuPending where queued.insert(job.id).inserted { events.append(.jobQueued(job: job)) }

        for id in newJobs.jobs.keys.sorted() {
            guard let job = newJobs.jobs[id], job.state == "RUNNING", oldJobs.jobs[id]?.state != "RUNNING" else { continue }
            events.append(.jobStarted(job: job, plotIDs: newJobs.plotIDs(for: job, nodes: newNodes),
                                      fromQueue: oldPending.contains(id), isOwn: identity.isOwn(job.user)))
        }

        let canInferExit = !snapshot.hasMissingHubSchedulerData && snapshot.jobsScope == oldSnapshot.jobsScope
            && (snapshot.queuePublished || !oldSnapshot.queuePublished)
        var terminalByJob: [String: String]?
        for id in oldJobs.jobs.keys.sorted() where !newPending.contains(id) {
            guard let job = oldJobs.jobs[id], Self.terminalState(job.state) == nil,
                  newJobs.jobs[id] == nil || Self.terminalState(newJobs.jobs[id]?.state) != nil else { continue }
            if terminalByJob == nil { terminalByJob = Self.terminalStates(in: current) }
            let terminal = Self.terminalState(newJobs.jobs[id]?.state) ?? terminalByJob?[id]
            // Don't infer an exit from temporarily missing scheduler data or an unobserved node.
            guard terminal != nil || (canInferExit && (oldJobs.nodesByJob[id]?.allSatisfy { name in
                guard let node = newNodes[name] else { return false }
                return node.status != .unknown
            } ?? false)) else { continue }
            let plots = oldJobs.plotIDs(for: job, nodes: oldNodes)
            let isOwn = identity.isOwn(job.user)
            if let terminal, terminal != "COMPLETED" {
                events.append(.jobFailedOrCancelled(job: job, plotIDs: plots, state: terminal))
            } else {
                events.append(.jobCompleted(job: job, plotIDs: plots, confirmed: terminal == "COMPLETED", isOwn: isOwn,
                                            celebrate: terminal == "COMPLETED" || isOwn || (job.elapsedSeconds ?? 0) >= 600))
            }
        }

        let priorDate = previousAt ?? oldSnapshot.generatedAt
        let freshTelemetry = current.telemetry.freshness(at: date) == .fresh
        let previousHasReading = previous.telemetry.freshness(at: priorDate) != .unavailable
        for name in newNodes.keys.sorted() {
            guard let node = newNodes[name] else { continue }
            if let old = oldNodes[name], old.status != node.status || old.state != node.state || old.stateLabel != node.stateLabel {
                for id in CityAtlasLayout.plotIDs(for: node) {
                    events.append(.nodeStateChanged(plotID: id, from: old.status, to: node.status, stateLabel: node.stateLabel))
                }
            }
            if freshTelemetry, let telemetry = current.telemetry.nodes[name],
               let temp = telemetry.temperatureCelsius, temp >= ClusterMood.hotTemperatureCelsius,
               !previousHasReading || (previous.telemetry.nodes[name]?.temperatureCelsius ?? 0) < ClusterMood.hotTemperatureCelsius {
                for id in CityAtlasLayout.plotIDs(for: node) {
                    events.append(.nodeThermalHot(plotID: id, tempC: temp, utilPct: telemetry.utilizationPercent ?? 0))
                }
            }
        }

        let oldExpiring = Self.expiringLeases(in: previous, at: priorDate)
        let expiring = Self.expiringLeases(in: current, at: date)
        for id in expiring.keys.sorted() where oldExpiring[id] == nil {
            guard let lease = expiring[id] else { continue }
            let plotID = lease.node.flatMap { newNodes[$0] }.flatMap(CityAtlasLayout.firstPlotID(for:))
            events.append(.leaseExpiring(leaseID: id, plotID: plotID,
                                         remainingSeconds: Int(lease.expiry.timeIntervalSince(date))))
        }
        if previousTier != currentTier { events.append(.weatherTierChanged(from: previousTier, to: currentTier)) }
        return events
    }

    /// Time-driven lease edges must still fire when no publisher changes at the boundary.
    static func nextLeaseBoundary(in observation: WorldObservation, after date: Date) -> Date? {
        leasesWithoutSuccessors(in: observation, at: date).values.lazy
            .map { $0.expiry.addingTimeInterval(-leaseWarningWindow) }.filter { $0 > date }.min()
    }

    private static func nodes(in snapshot: ClusterSnapshot) -> [String: ClusterNode] {
        var nodes: [String: ClusterNode] = [:]
        for node in snapshot.nodes { nodes[node.name] = node }
        for node in snapshot.cpuNodes { nodes[node.name] = node }
        return nodes
    }

    private struct ObservedJobs {
        var jobs: [String: ClusterJob] = [:]
        var nodesByJob: [String: [String]] = [:]

        init(_ nodes: [String: ClusterNode]) {
            for node in nodes.values {
                for job in node.jobs {
                    jobs[job.id] = job
                    nodesByJob[job.id, default: []].append(node.name)
                }
            }
        }

        func plotIDs(for job: ClusterJob, nodes: [String: ClusterNode]) -> [String] {
            let assigned = SlurmParser.expandNodeList(job.nodeList).union(nodesByJob[job.id] ?? [])
            return assigned.sorted().flatMap { name in nodes[name].map(CityAtlasLayout.plotIDs(for:)) ?? [] }
        }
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
        for lease in observation.harness?.leases ?? [] { record(lease.jobID, lease.schedulerState) }
        for lease in observation.snapshot.leases ?? [] { record(lease.jobID, lease.jobState) }
        for lease in observation.snapshot.staleLeases ?? [] { record(lease.jobID, lease.jobState) }
        for event in observation.hubEvents where event.type == .jobTerminal { record(event.jobID, event.state) }
        return result
    }

    private static let leaseWarningWindow: TimeInterval = 1_800
    private static let closedLeaseStates: Set<String> = ["closed", "completed", "expired", "failed", "cancelled", "canceled", "retired", "released", "terminal"]

    private struct LeaseLane: Hashable {
        let node: String
        let profile: String
    }

    private struct LeaseExpiry {
        let node: String?
        let profile: String?
        let expiry: Date

        var lane: LeaseLane? {
            guard let node, let profile else { return nil }
            return LeaseLane(node: node, profile: profile)
        }
    }

    private static func expiringLeases(in observation: WorldObservation, at date: Date) -> [String: LeaseExpiry] {
        leasesWithoutSuccessors(in: observation, at: date).filter { $0.value.expiry.timeIntervalSince(date) <= leaseWarningWindow }
    }

    private static func leasesWithoutSuccessors(in observation: WorldObservation, at date: Date) -> [String: LeaseExpiry] {
        var leases: [String: LeaseExpiry] = [:]
        var inactive = Set<String>()
        var hasSuccessor = Set<String>()
        func close(_ id: String) {
            inactive.insert(id)
            leases.removeValue(forKey: id)
        }
        func record(_ id: String, node: String?, profile: String?, state: String?, expiry: Date?,
                    closed: Bool = false, successorJobID: String? = nil) {
            if closed || state.map({ closedLeaseStates.contains($0.lowercased()) }) == true || expiry.map({ $0 <= date }) == true {
                close(id)
                return
            }
            inactive.remove(id)
            if successorJobID != nil { hasSuccessor.insert(id) }
            let prior = leases[id]
            if let expiry = expiry ?? prior?.expiry {
                leases[id] = LeaseExpiry(node: node ?? prior?.node, profile: profile ?? prior?.profile, expiry: expiry)
            }
        }
        for lease in observation.board?.gpus ?? [] {
            record(lease.id, node: lease.node, profile: lease.profile, state: lease.leaseState, expiry: lease.expiresAt)
        }
        for lease in observation.harness?.leases ?? [] {
            record(lease.id, node: lease.node, profile: lease.profile, state: lease.state, expiry: lease.expiresAt,
                   closed: lease.isStale, successorJobID: lease.successorJobID)
        }
        for lease in observation.snapshot.leases ?? [] {
            record(lease.id, node: lease.node, profile: lease.profile, state: lease.state, expiry: lease.expiresAt,
                   successorJobID: lease.successorJobID)
        }
        for lease in observation.snapshot.staleLeases ?? [] { close(lease.id) }
        for event in observation.hubEvents {
            guard let id = event.leaseID else { continue }
            if event.type == .leaseClosed {
                close(id)
            } else if event.type == .leaseExpiring, leases[id] == nil, !inactive.contains(id) {
                let expiry = event.expiresAt ?? event.remainingSeconds.map { seconds in
                    (event.observedAt ?? observation.snapshot.generatedAt).addingTimeInterval(Double(seconds))
                }
                record(id, node: event.node, profile: event.profile, state: event.state, expiry: expiry)
            }
        }
        var latestByLane: [LeaseLane: Date] = [:]
        for lease in leases.values {
            guard let lane = lease.lane else { continue }
            if latestByLane[lane, default: .distantPast] < lease.expiry { latestByLane[lane] = lease.expiry }
        }
        return leases.filter { id, lease in
            guard !hasSuccessor.contains(id) else { return false }
            guard let lane = lease.lane, let latest = latestByLane[lane] else { return true }
            return latest == lease.expiry
        }
    }
}

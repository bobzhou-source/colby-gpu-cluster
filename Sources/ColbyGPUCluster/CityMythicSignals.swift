import CoreGraphics
import Foundation

/// The live cluster facts the fantasy vignettes answer to (Wave 11). Built
/// once per frame from the snapshot, mood and the simulation's mythic event
/// memory; the director never reads the clock alone to decide *whether*
/// something happens, only *how* it animates.
struct CityMythicSignals: Equatable, Sendable {
    enum FaultKind: String, Sendable, Equatable {
        case drained, down, maint, failedJob, lease, staleTelemetry
    }

    struct Fault: Equatable, Sendable {
        let kind: FaultKind
        /// The plot it concerns; nil for cluster-wide faults (leases, telemetry).
        let plotID: String?
        /// Short hover phrase, e.g. "n8 drained", "job 96199 FAILED", "lease exp 8m".
        let label: String
        /// When it began, if an event dated it.
        var at: Date?

        /// Faults that leave a node haunted on the ground.
        var haunts: Bool { kind == .drained || kind == .down || kind == .maint || kind == .failedJob }
    }

    struct HotGPU: Equatable, Sendable {
        let plotID: String
        let node: String
        let celsius: Double
    }

    struct JobBeat: Equatable, Sendable {
        let jobID: String
        let user: String
        let gpus: Int
        let own: Bool
        let plotIDs: [String]
        let at: Date
    }

    /// A failed job keeps the omen up this long.
    static let failureWindow: TimeInterval = 900
    /// Event memory the simulation keeps for the vignettes.
    static let memory: TimeInterval = 1_800

    var totalGPUs = 0
    var usedGPUs = 0
    var pendingGPU = 0
    var load = 0.0
    var tier: WeatherTier = .calm
    /// Mean fresh GPU utilization (0...1) over GPU nodes; nil without telemetry.
    var utilization: Double?
    /// Distinct running jobs owned by the viewer.
    var ownJobs = 0
    var hot: [HotGPU] = []
    var faults: [Fault] = []
    /// Most recent `jobStarted` / clean `jobCompleted` in memory.
    var started: JobBeat?
    var completed: JobBeat?
    /// Latest GPU `jobQueued`.
    var queuedAt: Date?
    /// Latest still-active expiring lease.
    var leaseMinutes: Int?
    var leaseAt: Date?
    /// Most recent node recovery (drain cleared).
    var recoveredAt: Date?

    var freeGPUs: Int { max(0, totalGPUs - usedGPUs) }
    var freeFraction: Double { totalGPUs > 0 ? Double(freeGPUs) / Double(totalGPUs) : 0 }
    var hottest: HotGPU? { hot.max { $0.celsius < $1.celsius } }

    /// Plots with a drain, outage or recent failure, in fault order, deduped.
    var hauntedPlotIDs: [String] {
        var seen = Set<String>()
        return faults.compactMap { fault in
            guard fault.haunts, let id = fault.plotID, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    var hasDrainOrFailure: Bool { faults.contains { $0.haunts } }

    /// Seconds until the latest job-failure omen lapses; nil when a standing
    /// node fault (drain/down/maint) keeps the ground haunted indefinitely.
    func hauntRemaining(at date: Date) -> TimeInterval? {
        if faults.contains(where: { $0.haunts && $0.kind != .failedJob }) { return nil }
        let latest = faults.filter { $0.kind == .failedJob }.compactMap(\.at).max()
        return latest.map { Self.failureWindow - date.timeIntervalSince($0) }
    }

    static func make(scape: CityScape, mood: ClusterMood, vitals: ClusterVitals, identity: ClusterIdentity,
                     telemetryStale: Bool, events: [StampedWorldEvent], date: Date) -> CityMythicSignals {
        var out = CityMythicSignals(totalGPUs: vitals.totalGPUs, usedGPUs: vitals.usedGPUs, pendingGPU: mood.pendingGPU,
                                    load: mood.load, tier: mood.tier)
        var utilSum = 0.0, utilCount = 0
        var ownJobs = Set<String>()
        var faultedNodes = Set<String>()
        for plot in scape.plots {
            let node = plot.node
            if !plot.isCivic {
                if let celsius = mood.slotTelemetry(plotID: plot.id)?.temperatureCelsius, celsius.isFinite,
                   celsius >= ClusterMood.hotTemperatureCelsius {
                    out.hot.append(HotGPU(plotID: plot.id, node: node.name, celsius: celsius))
                }
                if let mood = mood.nodesByPlotID[plot.id], let utilization = mood.utilization, utilization.isFinite {
                    utilSum += utilization
                    utilCount += 1
                }
                for job in node.jobs where job.state == "RUNNING" && identity.isOwn(job.user) { ownJobs.insert(job.id) }
            }
            guard faultedNodes.insert(node.name).inserted else { continue }
            let label = node.stateLabel.lowercased()
            if label.contains("down") || label.contains("not_responding") || label.contains("not responding")
                || (node.status == .unknown && CityVoxelRuins.affects(plot)) {
                out.faults.append(Fault(kind: .down, plotID: plot.id, label: "\(node.name) down"))
            } else if label.contains("maint") {
                out.faults.append(Fault(kind: .maint, plotID: plot.id, label: "\(node.name) in maintenance"))
            } else if node.status == .drain {
                let verb = label.contains("draining") || label.contains("drng") ? "draining" : "drained"
                out.faults.append(Fault(kind: .drained, plotID: plot.id, label: "\(node.name) \(verb)"))
            } else {
                faultedNodes.remove(node.name)
            }
        }
        if utilCount > 0 { out.utilization = utilSum / Double(utilCount) }
        out.ownJobs = ownJobs.count

        // Newest first: the latest edge for each plot wins.
        var settledPlots = Set<String>()
        var failedJobs = Set<String>()
        for stamped in events.reversed() {
            let age = date.timeIntervalSince(stamped.date)
            guard age >= 0, age <= memory else { continue }
            switch stamped.event {
            case let .jobStarted(job, plotIDs, _, isOwn) where out.started == nil:
                out.started = JobBeat(jobID: job.id, user: job.user, gpus: max(1, job.requestedGPUCount ?? plotIDs.count),
                                      own: isOwn, plotIDs: plotIDs, at: stamped.date)
            case let .jobCompleted(job, plotIDs, confirmed, isOwn, _) where out.completed == nil && confirmed:
                out.completed = JobBeat(jobID: job.id, user: job.user, gpus: max(1, job.requestedGPUCount ?? plotIDs.count),
                                        own: isOwn, plotIDs: plotIDs, at: stamped.date)
            case let .jobFailedOrCancelled(job, plotIDs, state):
                guard age <= failureWindow, failedJobs.insert(job.id).inserted else { break }
                out.faults.append(Fault(kind: .failedJob, plotID: plotIDs.first,
                                        label: "job \(job.id) \(state.uppercased())", at: stamped.date))
            case let .jobQueued(job) where out.queuedAt == nil && (job.requestedGPUCount ?? 0) > 0:
                out.queuedAt = stamped.date
            case let .leaseExpiring(_, plotID, remaining) where out.leaseAt == nil:
                let left = Double(remaining) - age
                guard left > 0 else { break }
                out.leaseAt = stamped.date
                out.leaseMinutes = max(1, Int((left / 60).rounded(.up)))
                out.faults.append(Fault(kind: .lease, plotID: plotID,
                                        label: "lease exp \(out.leaseMinutes!)m", at: stamped.date))
            case let .nodeStateChanged(plotID, _, _, _):
                guard settledPlots.insert(plotID).inserted else { break }
                let event = stamped.event
                if event.isRecovery {
                    if out.recoveredAt == nil { out.recoveredAt = stamped.date }
                } else if event.isDown || event.isMaint || event.isDrain {
                    // A current-state fault already covers it; otherwise the
                    // transition itself (e.g. a node that dropped off the list).
                    let name = scape.plots.first { $0.id == plotID }?.node.name
                    guard let name, !faultedNodes.contains(name) else { break }
                    faultedNodes.insert(name)
                    let kind: FaultKind = event.isDown ? .down : event.isMaint ? .maint : .drained
                    let verb = kind == .down ? "down" : kind == .maint ? "in maintenance" : "draining"
                    out.faults.append(Fault(kind: kind, plotID: plotID, label: "\(name) \(verb)", at: stamped.date))
                }
            default:
                break
            }
        }
        if telemetryStale {
            out.faults.append(Fault(kind: .staleTelemetry, plotID: nil, label: "telemetry stale"))
        }
        return out
    }
}

import Foundation

/// Binding refers to a job's placement, not the quality of an independent hardware sample.
enum BindingConfidence: Equatable, Sendable {
    case schedulerConfirmed, deterministicEstimate, hostOnly

    var label: String {
        switch self {
        case .schedulerConfirmed: "Scheduler confirmed"
        case .deterministicEstimate: "Estimated placement"
        case .hostOnly: "Host only"
        }
    }
}

/// One relationship per job and host. Plot IDs include estimated capacity; device
/// indices include only positively identified physical devices.
struct Allocation: Equatable, Sendable {
    let jobID: String
    let host: String
    let plotIDs: [String]
    let deviceIndices: [Int]
    let binding: BindingConfidence
}

struct AllocationLedger: Equatable, Sendable {
    struct Site: Equatable, Sendable {
        let jobs: [ClusterJob]
        let mode: CityMode
        let binding: BindingConfidence
    }

    private(set) var byJobID: [String: [Allocation]] = [:]
    private(set) var sites: [String: Site] = [:]
    private(set) var jobs: [ClusterJob] = []

    /// One event / link endpoint per assigned host, not per GPU in a request.
    func anchors(for jobID: String) -> [String] {
        byJobID[jobID]?.compactMap { $0.plotIDs.first } ?? []
    }

    func primaryPlotID(for jobID: String) -> String? {
        byJobID[jobID]?.first { !$0.plotIDs.isEmpty }?.plotIDs.first
    }

    init(snapshot: ClusterSnapshot, previous: AllocationLedger? = nil) {
        let nodes = (snapshot.nodes + snapshot.cpuNodes).sorted { $0.name < $1.name }
        var unique: [String: ClusterJob] = [:]
        var hosts: [String: Set<String>] = [:]
        for node in nodes {
            for job in node.jobs {
                if unique[job.id] == nil {
                    unique[job.id] = job
                    hosts[job.id] = SlurmParser.expandNodeList(job.nodeList)
                }
                hosts[job.id, default: []].insert(node.name)
            }
        }
        jobs = unique.values.filter(\.holdsAllocation).sorted { $0.id < $1.id }
        var assigned: [String: [ClusterJob]] = [:]
        for job in jobs {
            for host in hosts[job.id] ?? [] { assigned[host, default: []].append(job) }
        }
        for node in nodes {
            let ids = CityAtlasLayout.plotIDs(for: node)
            let active = assigned[node.name] ?? []
            if node.kind == .cpu, let id = ids.first {
                sites[id] = Site(jobs: active, mode: CivicActivity.mode(for: node), binding: .hostOnly)
                for job in active {
                    byJobID[job.id, default: []].append(Allocation(jobID: job.id, host: node.name, plotIDs: ids,
                                                                  deviceIndices: [], binding: .hostOnly))
                }
            } else {
                assign(node, ids: ids, jobs: active, previous: previous)
            }
        }
    }

    private struct Claim {
        let job: ClusterJob
        let type: String?
        let count: Int
    }

    private mutating func assign(_ node: ClusterNode, ids: [String], jobs: [ClusterJob], previous: Self?) {
        let resources = node.gres.indices.flatMap { repeatElement($0, count: max(0, node.gres[$0].count)) }
        var remaining = node.gres.map { min($0.count, max(0, $0.used ?? 0)) }
        var assignments: [Int: ClusterJob] = [:]
        var confirmed = Set<Int>()
        var exact: [Int: [ClusterJob]] = [:]
        var claims: [Claim] = []
        func matches(_ type: String?, _ index: Int) -> Bool {
            guard let type, !type.isEmpty else { return true }
            let resource = node.gres[resources[index]]
            return resource.gpuType.caseInsensitiveCompare(type) == .orderedSame
                || resource.profile.caseInsensitiveCompare(type) == .orderedSame
                || (resource.profile != "other" && resource.profile != "mig"
                    && GPUHardwareProfile.lookup(type).profile == resource.profile)
        }
        for job in jobs {
            if let devices = job.allocatedGPUs?[node.name] {
                for device in devices {
                    if let index = device.index {
                        if ids.indices.contains(index), matches(device.type, index) {
                            exact[index, default: []].append(job)
                        }
                    } else {
                        claims.append(Claim(job: job, type: device.type, count: 1))
                    }
                }
            } else if let requests = job.gpuRequests {
                for request in requests where request.count > 0 {
                    claims.append(Claim(job: job, type: request.type, count: request.count))
                }
            } else if job.queueKind == .gpu {
                // A host attachment gives the job one representative site, never
                // the entire host. Unaccounted-for capacity remains anonymous.
                claims.append(Claim(job: job, type: nil, count: 1))
            }
        }
        for (index, owners) in exact {
            let resource = resources[index]
            remaining[resource] -= 1
            // Conflicting physical claims still occupy capacity but identify no single owner.
            if owners.count == 1 {
                assignments[index] = owners[0]
                confirmed.insert(index)
            }
        }
        // Constrained requests get first choice. Keep surviving claims before
        // allocating free slots, even when the aggregate usage count shrinks.
        claims.sort { ($0.type == nil ? 1 : 0, $0.job.id, $0.type ?? "") < ($1.type == nil ? 1 : 0, $1.job.id, $1.type ?? "") }
        var needed = claims.map(\.count)
        for retaining in [true, false] {
            if retaining && previous == nil { continue }
            for (offset, claim) in claims.enumerated() where needed[offset] > 0 {
                for index in ids.indices {
                    let resource = resources[index]
                    guard remaining[resource] > 0, assignments[index] == nil, exact[index] == nil,
                          !retaining || previous?.sites[ids[index]]?.jobs.first?.id == claim.job.id,
                          matches(claim.type, index) else { continue }
                    assignments[index] = claim.job
                    remaining[resource] -= 1
                    needed[offset] -= 1
                    if needed[offset] == 0 { break }
                }
            }
        }
        var indicesByJob: [String: [Int]] = [:]
        for (index, id) in ids.enumerated() {
            let resource = resources[index]
            let job = assignments[index]
            if let job { indicesByJob[job.id, default: []].append(index) }
            let occupied = job != nil || exact[index] != nil || remaining[resource] > 0
            if job == nil, exact[index] == nil, occupied { remaining[resource] -= 1 }
            let mode: CityMode
            if node.status == .drain { mode = .closed }
            else if node.status == .unknown { mode = .unknown }
            else if occupied { mode = .lit }
            else { mode = node.gres[resource].used == nil ? .unknown : .vacant }
            let confidence: BindingConfidence = confirmed.contains(index) ? .schedulerConfirmed
                : job == nil ? .hostOnly : .deterministicEstimate
            sites[id] = Site(jobs: job.map { [$0] } ?? [], mode: mode, binding: confidence)
        }
        for job in jobs {
            let indices = indicesByJob[job.id] ?? []
            let devices = indices.filter(confirmed.contains)
            let confidence: BindingConfidence = indices.isEmpty ? .hostOnly
                : devices.count == indices.count ? .schedulerConfirmed : .deterministicEstimate
            byJobID[job.id, default: []].append(Allocation(jobID: job.id, host: node.name, plotIDs: indices.map { ids[$0] },
                                                          deviceIndices: devices, binding: confidence))
        }
    }
}

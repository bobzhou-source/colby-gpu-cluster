import Foundation

/// The same active row, placement and warning policy feed lifecycle, map and events.
struct CityLeaseLedger: Sendable {
    struct Entry: Sendable {
        let row: HarnessLeaseRow
        let plotID: String?
        let hasSuccessor: Bool

        var isAcquiring: Bool {
            switch row.state?.lowercased() {
            case "acquiring", "pending", "submitted": true
            default: false
            }
        }

        func warning(at date: Date) -> Date? {
            guard !hasSuccessor, let expiry = row.expiresAt,
                  expiry.timeIntervalSince(date) <= CityLeaseLedger.warningWindow else { return nil }
            return expiry
        }
    }

    static let warningWindow: TimeInterval = 1_800
    private(set) var entries: [String: Entry] = [:]
    private(set) var protectedPlotIDs: Set<String> = []

    private static let inactive: Set<String> = [
        "closed", "completed", "expired", "failed", "cancelled", "canceled", "retired", "released", "terminal",
    ]

    static func activeRows(in observation: WorldObservation, at date: Date) -> [String: HarnessLeaseRow] {
        var rows: [String: HarnessLeaseRow] = [:]
        var closed = Set((observation.snapshot.staleLeases ?? []).map(\.id))
        for row in HarnessLeaseRow.rows(leases: observation.harness, board: observation.board) {
            if row.isStale { closed.insert(row.id) }
            rows[row.id] = row
        }
        for lease in observation.snapshot.leases ?? [] {
            var row = rows[lease.id] ?? HarnessLeaseRow(id: lease.id)
            row.jobID = lease.jobID ?? row.jobID
            row.profile = lease.profile ?? row.profile
            row.node = lease.node ?? row.node
            row.state = lease.state
            row.expiresAt = lease.expiresAt ?? row.expiresAt
            rows[lease.id] = row
        }
        for event in observation.hubEvents {
            guard let id = event.leaseID else { continue }
            if event.type == .leaseClosed { closed.insert(id) }
            guard event.type == .leaseExpiring else { continue }
            var row = rows[id] ?? HarnessLeaseRow(id: id)
            row.node = row.node ?? event.node
            row.profile = row.profile ?? event.profile
            row.jobID = row.jobID ?? event.jobID
            row.state = row.state ?? event.state
            row.expiresAt = row.expiresAt ?? event.expiresAt ?? event.remainingSeconds.map {
                (event.observedAt ?? observation.snapshot.generatedAt).addingTimeInterval(Double($0))
            }
            rows[id] = row
        }
        return rows.filter { id, row in
            !closed.contains(id) && !inactive.contains(row.state?.lowercased() ?? "")
                && row.expiresAt.map { $0 > date } != false
        }
    }

    static func successors(in observation: WorldObservation) -> Set<String> {
        var ids = Set<String>()
        for lease in observation.snapshot.leases ?? [] where lease.successorJobID?.isEmpty == false { ids.insert(lease.id) }
        for lease in observation.harness?.leases ?? [] where lease.successorJobID?.isEmpty == false { ids.insert(lease.id) }
        return ids
    }

    init(observation: WorldObservation, allocations: AllocationLedger, at date: Date) {
        let rows = Self.activeRows(in: observation, at: date)
        guard !rows.isEmpty else { return }
        let successors = Self.successors(in: observation)
        var sitesByHost: [String: [(id: String, resource: GPUResource?)]] = [:]
        for node in observation.snapshot.nodes + observation.snapshot.cpuNodes {
            let ids = CityAtlasLayout.plotIDs(for: node)
            if node.kind == .cpu {
                sitesByHost[node.name] = ids.map { ($0, nil) }
            } else {
                let resources = node.gres.flatMap { repeatElement($0, count: max(0, $0.count)) }
                sitesByHost[node.name] = zip(ids, resources).map { ($0, $1) }
            }
        }
        // Job-backed rows reserve their actual sites first. Independent host-only
        // leases share neither a warning clock nor a placement if capacity permits.
        let ordered = rows.values.sorted {
            let left = $0.jobID.flatMap { allocations.primaryPlotID(for: $0) } != nil
            let right = $1.jobID.flatMap { allocations.primaryPlotID(for: $0) } != nil
            return left == right ? $0.id < $1.id : left
        }
        for row in ordered {
            let assigned = row.jobID.flatMap { allocations.byJobID[$0] } ?? []
            let known = row.node.map(SlurmParser.expandNodeList) ?? []
            let hosts = known.isEmpty ? Set(assigned.map(\.host)) : known
            let mapped = assigned.filter { hosts.isEmpty || hosts.contains($0.host) }.flatMap(\.plotIDs)
            var anchor = mapped.first
            if !mapped.isEmpty {
                protectedPlotIDs.formUnion(mapped)
            } else {
                let candidates = hosts.sorted().flatMap { sitesByHost[$0] ?? [] }.filter { site in
                    guard let profile = row.profile, let resource = site.resource else { return true }
                    return resource.profile.caseInsensitiveCompare(profile) == .orderedSame
                        || resource.gpuType.caseInsensitiveCompare(profile) == .orderedSame
                }
                let free = candidates.filter { !protectedPlotIDs.contains($0.id) }
                let options = free.isEmpty ? candidates : free
                anchor = options.first { allocations.sites[$0.id]?.mode == .lit && allocations.sites[$0.id]?.jobs.isEmpty == true }?.id
                    ?? options.first { allocations.sites[$0.id]?.mode == .vacant }?.id
                    ?? options.first?.id
                if let anchor { protectedPlotIDs.insert(anchor) }
            }
            entries[row.id] = Entry(row: row, plotID: anchor, hasSuccessor: successors.contains(row.id))
        }
    }
}

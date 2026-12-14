import CoreGraphics
import Foundation

/// One scheduler identity, even when several allocations each cover several sites.
struct Crew: Equatable, Sendable {
    let jobID: String
    let allocations: [Allocation]
    let members: [String]
    let own: Bool
}

enum CitizenLocation: Equatable, Sendable {
    case queued(String)
    case travelling(String)
    case walking(String)
    case working(RoomID)
    case cafe(String)
    case repairing(String)
    case sheltered(String)
    case departing
}

/// Reconciliation assigns entitlements; only transfers move people. A room is
/// reserved across a trip, but is occupied exclusively while its worker is in it.
final class CrewLedger {
    private(set) var crews: [String: Crew] = [:]
    private(set) var locations: [String: CitizenLocation] = [:]
    private(set) var occupiedRooms = Set<RoomID>()
    private(set) var arrivals = 0
    private(set) var departures = 0
    private(set) var anonymous: [String: [String]] = [:]

    private struct Party {
        let plot: String
        let members: [String]
    }
    private struct Landing {
        let dropoff: CityVehicleSystem.Dropoff
        var arrived = Set<String>()
        var blocked = Set<String>()
    }
    private var budgets: [String: (buildings: [BuildingSpec], district: CityDistrict, count: Int)] = [:]
    private var parties: [String: [Party]] = [:]
    private var queue: [PendingJob] = []
    private var posts: [String: CitizenLocation] = [:]
    private var siteMembers: [String: [String]] = [:]
    private var indoor: [String: [String]] = [:]
    private var ownMembers = Set<String>()
    private var outbound: [String: Crew] = [:]
    private var landings: [String: Landing] = [:]
    private var away = Set<String>()
    private var unavailable = Set<String>()
    private var inVehicles: [String: CitizenLocation] = [:]
    private var onFoot: [String: CitizenLocation] = [:]
    private var transfersDirty = true
    private weak var previousAgents: CityAgentSystem?

    /// Hamilton apportionment. Exact integer residuals avoid floating point
    /// ties changing with input order. IDs, never dictionary order, break ties.
    static func apportion(_ units: Int, weights: [String: Int]) -> [String: Int] {
        guard units > 0 else { return [:] }
        let total = weights.values.reduce(0) { $0 + max(0, $1) }
        guard total > 0 else { return [:] }
        var quotas: [String: Int] = [:]
        var residuals: [(id: String, remainder: Int)] = []
        var left = units
        for (id, weight) in weights where weight > 0 {
            let share = (units * weight).quotientAndRemainder(dividingBy: total)
            quotas[id] = share.quotient
            left -= share.quotient
            residuals.append((id, share.remainder))
        }
        if left > 0 {
            residuals.sort { $0.remainder == $1.remainder ? $0.id < $1.id : $0.remainder > $1.remainder }
            for item in residuals.prefix(left) { quotas[item.id, default: 0] += 1 }
        }
        return quotas
    }

    /// The completed design, not today's visible tier mask, defines a GPU's
    /// entitlement. Keep only the count; no second copy of its aperture mesh.
    private func capacity(_ plot: CityPlot, plans: [BuildingPlan]) -> Int {
        if plot.isCivic { return plans.reduce(0) { $0 + $1.rooms.count } }
        let district = CityAtlasLayout.kind(for: plot.node)
        if let cached = budgets[plot.id], cached.district == district, cached.buildings == plot.buildings { return cached.count }
        let count = BuildingPlan.completedRoomCount(for: plot, visible: plans)
        budgets[plot.id] = (plot.buildings, district, count)
        return count
    }

    func reconcile(scape: CityScape, plans: [String: [BuildingPlan]], pending: [PendingJob],
                   identity: ClusterIdentity = ClusterIdentity()) {
        let bindings = scape.allocations.byJobID
        let oldParties = parties
        let oldPosts = posts
        var quotas: [String: [String: Int]] = [:]
        var nextPosts: [String: CitizenLocation] = [:]
        var nextCrews: [String: Crew] = [:]
        anonymous.removeAll(keepingCapacity: true)
        parties.removeAll(keepingCapacity: true)
        ownMembers.removeAll(keepingCapacity: true)
        siteMembers.removeAll(keepingCapacity: true)
        indoor.removeAll(keepingCapacity: true)
        for plot in scape.plots {
            let id = plot.id
            let supplied = plans[id] ?? []
            var unidentified = 0
            if plot.isCivic {
                guard let total = plot.node.cpu?.total, total > 0,
                      let used = plot.node.cpu?.allocated, used > 0 else { continue }
                let units = Int((Double(capacity(plot, plans: supplied)) * Double(min(used, total)) / Double(total)).rounded())
                // A multi-host request's global CPU count is not a host share.
                // Unattributed cores participate in rounding as a single pool.
                var weights: [String: Int] = [:]
                for job in plot.node.jobs where bindings[job.id]?.count == 1 {
                    if let cores = job.cpus, cores > 0 { weights[job.id] = cores }
                }
                let reported = weights.values.reduce(0, +)
                if reported > used {
                    unidentified = units
                } else {
                    if reported < used { weights[""] = used - reported }
                    var split = Self.apportion(units, weights: weights)
                    unidentified = split.removeValue(forKey: "") ?? 0
                    for (job, count) in split where count > 0 { quotas[job, default: [:]][id] = count }
                }
            } else if plot.mode == .lit || plot.mode == .half || !plot.node.jobs.isEmpty {
                let units = capacity(plot, plans: supplied)
                if let job = plot.node.jobs.first, plot.node.jobs.count == 1 {
                    quotas[job.id, default: [:]][id] = units
                } else {
                    unidentified = units
                }
            }
            if unidentified > 0 {
                let members = (0..<unidentified).map { "capacity:\(id):\($0)" }
                anonymous[id] = members
                siteMembers[id] = members
            }
        }

        for running in scape.allocations.jobs {
            let job = running.id
            guard let allocations = bindings[job] else { continue }
            var remaining = quotas[job] ?? [:]
            let count = remaining.values.reduce(0, +)
            let members = (0..<count).map { "crew:\(job):\($0)" }
            let own = identity.isOwn(running.user)
            nextCrews[job] = Crew(jobID: job, allocations: allocations, members: members, own: own)
            if own { ownMembers.formUnion(members) }
            var unassigned = Set(members)
            var kept: [String: [String]] = [:]
            for party in oldParties[job] ?? [] {
                for member in party.members where (remaining[party.plot] ?? 0) > 0 && unassigned.remove(member) != nil {
                    kept[party.plot, default: []].append(member)
                    remaining[party.plot, default: 0] -= 1
                }
            }
            var available = members.lazy.filter { unassigned.contains($0) }.makeIterator()
            for plot in remaining.keys.sorted() {
                var party = kept[plot] ?? []
                for _ in 0..<(remaining[plot] ?? 0) {
                    if let member = available.next() { party.append(member) }
                }
                guard !party.isEmpty else { continue }
                parties[job, default: []].append(Party(plot: plot, members: party))
                siteMembers[plot, default: []].append(contentsOf: party)
            }
        }

        // Reserve surviving rooms first, before allowing anyone else to move in.
        for (plot, members) in siteMembers {
            let rooms = (plans[plot] ?? []).flatMap { $0.operationalRooms.map(\.id) }.sorted()
            var free = Set(rooms)
            for member in members {
                if case let .working(room)? = oldPosts[member], free.remove(room) != nil {
                    nextPosts[member] = .working(room)
                }
            }
            var openings = rooms.lazy.filter { free.contains($0) }.makeIterator()
            for member in members {
                if nextPosts[member] == nil {
                    nextPosts[member] = openings.next().map(CitizenLocation.working) ?? .sheltered(plot)
                }
                if case .working? = nextPosts[member] { indoor[plot, default: []].append(member) }
            }
        }

        queue.removeAll(keepingCapacity: true)
        for job in pending where nextCrews[job.id] == nil {
            let id = "crew:\(job.id):0"
            queue.append(job)
            nextCrews[job.id] = Crew(jobID: job.id, allocations: [], members: [id], own: identity.isOwn(job.user))
            nextPosts[id] = .queued(job.id)
        }
        for (id, crew) in crews where nextCrews[id] == nil { outbound[id] = crew }
        for id in nextCrews.keys { outbound[id] = nil }
        for crew in outbound.values {
            nextCrews[crew.jobID] = crew
            for id in crew.members { nextPosts[id] = .departing }
        }
        landings = landings.filter { bindings[$0.key] != nil }
        crews = nextCrews
        for id in locations.keys where nextPosts[id] == nil { departures += 1 }
        for id in nextPosts.keys where locations[id] == nil { arrivals += 1 }
        posts = nextPosts
        locations = nextPosts
        // Rebuild atomically: the new occupant of a room can precede the
        // displaced one in dictionary order.
        occupiedRooms.removeAll(keepingCapacity: true)
        for case let .working(room) in nextPosts.values { occupiedRooms.insert(room) }
        away.removeAll(keepingCapacity: true)
        unavailable.removeAll(keepingCapacity: true)
        transfersDirty = true
    }

    private func remove(_ id: String) {
        guard let previous = locations.removeValue(forKey: id) else { return }
        if case let .working(room) = previous { occupiedRooms.remove(room) }
        departures += 1
    }

    private func move(_ id: String, to destination: CitizenLocation) {
        let previous = locations[id]
        guard previous != destination else { return }
        if case let .working(room)? = previous { occupiedRooms.remove(room) }
        if case let .working(room) = destination { occupiedRooms.insert(room) }
        locations[id] = destination
    }

    func advance(vehicles: CityVehicleFrame, activities: [CityActivityCitizen], openCafes: Set<String>,
                 policy: CityWorldPolicy, population: CityPopulationConditions, agents: CityAgentSystem,
                 at date: Date) -> [CityActivityCitizen] {
        var busy = Set<String>()
        var visible: [CityActivityCitizen] = []
        var walkers = Set<String>()
        var transport: [String: CitizenLocation] = [:]
        var routes: [String: CitizenLocation] = [:]
        if agents !== previousAgents {
            for job in landings.keys { landings[job]?.blocked.removeAll() }
            previousAgents = agents
        }
        func free(_ id: String) -> Bool { !busy.contains(id) && !unavailable.contains(id) }
        func reserve(_ id: String, at location: CitizenLocation) {
            busy.insert(id)
            move(id, to: location)
        }
        for asset in vehicles.assets.values {
            guard let job = asset.jobID else { continue }
            switch asset.phase {
            case .driving, .departing:
                landings[job] = nil
                transport[job] = asset.phase == .driving ? .travelling(asset.id) : .departing
            case .queued:
                // A dispatched car waiting for a gap in traffic is no longer
                // a scheduler camper, but has not yet reached the building.
                if asset.plotID != nil { transport[job] = .queued(asset.id) }
            case .parked, .overflow: break
            }
        }
        for (job, crew) in outbound where transport[job] == nil {
            for id in crew.members { remove(id); posts[id] = nil }
            outbound[job] = nil
            crews[job] = nil
        }
        for stop in vehicles.recentDropoffs where stop.date <= date && parties[stop.jobID] != nil && transport[stop.jobID] == nil {
            if landings[stop.jobID]?.dropoff.date != stop.date {
                landings[stop.jobID] = Landing(dropoff: stop)
            }
        }
        for (job, landing) in landings {
            for party in parties[job] ?? [] where !landing.arrived.contains(party.plot) {
                guard let leader = party.members.first else { continue }
                let outcome = landing.blocked.contains(party.plot) ? CityAgentSystem.Handoff.noRoute
                    : agents.guideParty(id: leader, job: job, plot: party.plot, own: ownMembers.contains(leader),
                                        from: landing.dropoff.walkAccess, since: landing.dropoff.date)
                switch outcome {
                case .arrived: landings[job]?.arrived.insert(party.plot)
                case .walking:
                    walkers.insert(leader)
                    routes[leader] = .walking(leader)
                case .noRoute:
                    if !landing.blocked.contains(party.plot) { landings[job]?.blocked.insert(party.plot) }
                    routes[leader] = .sheltered(party.plot)
                }
            }
        }
        agents.retainParties(walkers)
        // A party's location is stable between handoffs. A street evacuation
        // does not empty intact rooms: those residents are already indoors.
        if transfersDirty || transport != inVehicles || routes != onFoot {
            for id in unavailable {
                if let post = posts[id] { move(id, to: post) }
            }
            unavailable.removeAll(keepingCapacity: true)
            func transfer(_ members: [String], to state: CitizenLocation) {
                for id in members where unavailable.insert(id).inserted { move(id, to: state) }
            }
            for (job, state) in transport {
                if let crew = crews[job] { transfer(crew.members, to: state) }
            }
            if !routes.isEmpty {
                for group in parties.values {
                    for party in group {
                        if let leader = party.members.first, let state = routes[leader] { transfer(party.members, to: state) }
                    }
                }
            }
            transfersDirty = false
            inVehicles = transport
            onFoot = routes
        }
        for request in activities where request.pose.opacity > 0 {
            // Street alerts clear unprotected stations, not a suspended
            // cradle. Work/weather interlocks already gate the hoist pose.
            guard !population.evacuating || request.pose.scaffoldLift != nil else { continue }
            if request.pose.kind == .worksQueue, let job = request.pose.jobID,
               let crew = crews[job], let id = crew.members.first, case .queued? = posts[id], free(id) {
                reserve(id, at: .queued(request.id))
                visible.append(.init(id: id, role: request.role, slot: request.slot, pose: request.pose))
            } else if let plot = request.pose.plotID, let members = siteMembers[plot],
                      let id = members.last(where: free) {
                let walking = request.pose.kind == .telemetry && request.pose.state == .walk
                reserve(id, at: walking ? .walking(request.id) : .repairing(request.id))
                visible.append(.init(id: id, role: request.role, slot: request.slot, pose: request.pose))
            }
        }
        if !population.evacuating {
            var seat = 0
            for job in queue {
                guard let crew = crews[job.id], let id = crew.members.first, free(id) else { continue }
                guard let citizen = agents.waitingCitizen(id, job: job, slot: seat, own: crew.own) else { break }
                reserve(id, at: .queued("camp:\(seat)"))
                visible.append(citizen)
                seat += 1
            }
            if policy.cafePatronOpacity > 0 {
                for plot in openCafes {
                    guard let seats = agents.cafeSeats[plot], let workers = indoor[plot] else { continue }
                    var candidates = workers.makeIterator()
                    for seat in seats {
                        var next = candidates.next()
                        while let id = next, !free(id) { next = candidates.next() }
                        guard let id = next else { break }
                        reserve(id, at: .cafe(seat.id))
                        var pose = seat.pose
                        pose.opacity = policy.cafePatronOpacity
                        visible.append(.init(id: id, role: ownMembers.contains(id) ? .own : .researcher,
                                             slot: seat.slot, pose: pose))
                    }
                }
            }
        }
        for id in away where free(id) {
            if let post = posts[id] { move(id, to: post) }
        }
        away = busy
        return visible
    }
}

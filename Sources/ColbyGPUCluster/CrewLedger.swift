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
        var complete = false
    }
    private var budgets: [String: (buildings: [BuildingSpec], district: CityDistrict, count: Int)] = [:]
    private var roomOrders: [String: (size: [(BuildingID, Int)], rooms: [RoomID])] = [:]
    private var parties: [String: [Party]] = [:]
    private var queue: [PendingJob] = []
    private var posts: [String: CitizenLocation] = [:]
    private var siteMembers: [String: [String]] = [:]
    private var indoor: [String: [String]] = [:]
    private var stallOperators = Set<String>()
    private struct BreakSite {
        let plot: String
        let member: String
        let phase: TimeInterval
        let interval: TimeInterval
    }
    private var breakSites: [BreakSite] = []
    private var onBreak: [String: String] = [:]
    private var nextBreakReview = Date.distantPast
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

    /// The age bands describe a busy device. A near-idle accelerator uses a
    /// small fraction of the band's lower edge, even when VRAM is still pinned.
    private static func roomShare(_ plot: CityPlot, reading: CityTelemetryDirectives.Plot?) -> Double {
        guard plot.mode != .vacant else { return 0 }
        if reading?.isStalled == true { return 0.18 }
        let compute = reading?.utilizationPercent.map { min(1, max(0, $0 / 100)) }
        let memory = reading?.vramFraction.map { min(1, max(0, $0)) }
        let load = compute.map { usage in memory.map { 0.8 * usage + 0.2 * $0 } ?? usage }
            ?? memory.map { $0 * 0.72 }
        var era = CityRuntimeEra(node: plot.node)
        if era == .idle {
            // Starting work and unbound devices with measured load can staff
            // a kickoff site; mere allocation/parked cars don't imply work.
            let starting = plot.node.jobs.contains { $0.state == "CONFIGURING" || $0.state == "STARTING" }
            guard starting || (plot.mode == .lit && (load ?? 0) >= 0.10) else { return 0 }
            era = .kickoff
        }
        let band: ClosedRange<Double>
        switch era {
        case .idle: return 0
        case .kickoff: band = 0.25...0.35
        case .settling: band = 0.45...0.60
        case .campus: band = 0.56...0.67
        case .thriving: band = 0.65...0.80
        case .citadel: band = 0.80...0.90
        }
        let demand = load ?? 0.825
        if demand < 0.65 { return band.lowerBound * (0.18 + 0.82 * demand / 0.65) }
        return band.lowerBound + (band.upperBound - band.lowerBound) * ((demand - 0.65) / 0.35)
    }

    private static func staffed(_ capacity: Int, share: Double) -> Int {
        guard capacity > 0, share > 0 else { return 0 }
        return max(1, Int((Double(capacity) * share).rounded()))
    }

    /// Light scattered windows across the block, not every aperture in the
    /// first building. Aperture topology is stable while room counts match.
    private func orderedRooms(_ plans: [BuildingPlan], plot: String) -> [RoomID] {
        if let cached = roomOrders[plot], cached.size.count == plans.count,
           zip(cached.size, plans).allSatisfy({ $0.0.0 == $0.1.id && $0.0.1 == $0.1.roomCapacity }) {
            return cached.rooms
        }
        let seed = UInt64(truncatingIfNeeded: cityStableByteHash(plot))
        let keyed = plans.lazy.filter(\.operational).flatMap { plan in
            plan.rooms.map { room -> (RoomID, UInt64) in
                var key = seed &+ (UInt64(room.id.building.slot) << 32) &+ UInt64(room.id.index)
                key = (key ^ (key >> 30)) &* 0xbf58476d1ce4e5b9
                key = (key ^ (key >> 27)) &* 0x94d049bb133111eb
                return (room.id, key ^ (key >> 31))
            }
        }
        let rooms = keyed.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.0)
        roomOrders[plot] = (plans.map { ($0.id, $0.roomCapacity) }, rooms)
        return rooms
    }

    func reconcile(scape: CityScape, plans: [String: [BuildingPlan]], pending: [PendingJob],
                   identity: ClusterIdentity = ClusterIdentity(), telemetry: CityTelemetryDirectives = .empty) {
        let bindings = scape.allocations.byJobID
        let oldParties = parties
        let oldPosts = posts
        var quotas: [String: [String: Int]] = [:]
        var roomLimits: [String: Int] = [:]
        var gpuPlots = Set<String>()
        var stalledPlots = Set<String>()
        var nextPosts: [String: CitizenLocation] = [:]
        var nextCrews: [String: Crew] = [:]
        anonymous.removeAll(keepingCapacity: true)
        parties.removeAll(keepingCapacity: true)
        ownMembers.removeAll(keepingCapacity: true)
        siteMembers.removeAll(keepingCapacity: true)
        indoor.removeAll(keepingCapacity: true)
        stallOperators.removeAll(keepingCapacity: true)
        breakSites.removeAll(keepingCapacity: true)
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
            } else {
                let reading = telemetry[id]
                let share = Self.roomShare(plot, reading: reading)
                guard share > 0 else { continue }
                let total = capacity(plot, plans: supplied)
                let units = Self.staffed(total, share: share)
                guard units > 0 else { continue }
                gpuPlots.insert(id)
                if reading?.isStalled == true { stalledPlots.insert(id) }
                roomLimits[id] = Self.staffed(supplied.reduce(0) { $0 + $1.roomCapacity }, share: share)
                // A stalled site has a technician even if a one-room shift
                // must keep its only operator at the console.
                let staffing = units + (reading?.isStalled == true && units == roomLimits[id] ? 1 : 0)
                if let job = plot.node.jobs.first, plot.node.jobs.count == 1 {
                    quotas[job.id, default: [:]][id] = staffing
                } else {
                    unidentified = staffing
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
            let rooms = orderedRooms(plans[plot] ?? [], plot: plot)
            let limit = min(rooms.count, roomLimits[plot] ?? rooms.count)
            var free = Set(rooms)
            var retained = 0
            for member in members where retained < limit {
                if case let .working(room)? = oldPosts[member], free.remove(room) != nil {
                    nextPosts[member] = .working(room)
                    retained += 1
                }
            }
            var openings = rooms.lazy.filter { free.contains($0) }.prefix(limit - retained).makeIterator()
            var workers: [String] = []
            workers.reserveCapacity(min(limit, members.count))
            for member in members {
                if nextPosts[member] == nil {
                    nextPosts[member] = openings.next().map(CitizenLocation.working) ?? .sheltered(plot)
                }
                if case .working? = nextPosts[member] { workers.append(member) }
            }
            indoor[plot] = workers
            if stalledPlots.contains(plot), let operatorID = workers.first { stallOperators.insert(operatorID) }
            if gpuPlots.contains(plot), !stalledPlots.contains(plot), workers.count >= 6, let member = workers.last {
                let interval: TimeInterval = workers.count >= 15 ? 56 : 84
                let phase = Double(cityStableByteHash(plot) & 255).truncatingRemainder(dividingBy: interval)
                breakSites.append(.init(plot: plot, member: member, phase: phase, interval: interval))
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
                 at date: Date, reduceMotion: Bool = false) -> [CityActivityCitizen] {
        var busy = Set<String>()
        var visible: [CityActivityCitizen] = []
        var walkers = Set<String>()
        var transport: [String: CitizenLocation] = [:]
        var routes: [String: CitizenLocation] = [:]
        var walkingParties: [String: ArraySlice<String>] = [:]
        if agents !== previousAgents {
            for job in landings.keys { landings[job]?.blocked.removeAll() }
            onBreak.removeAll(keepingCapacity: true)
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
        for (job, landing) in landings where !landing.complete {
            var complete = true
            var start = landing.dropoff.date
            let siteParties = parties[job] ?? []
            for party in siteParties {
                // A larger local crew can visibly send two or three
                // passengers; a split allocation sends one guide per site.
                let walkersAtSite = siteParties.count > 1 ? 1 : min(3, 1 + (party.members.count - 1) / 10)
                for (offset, member) in party.members.prefix(walkersAtSite).enumerated() {
                    let departure = start
                    start = start.addingTimeInterval(1.4)
                    guard !landing.arrived.contains(member) else { continue }
                    if offset == 0 { walkingParties[member] = party.members.dropFirst(walkersAtSite) }
                    if date < departure {
                        complete = false
                        routes[member] = .queued(member)
                        continue
                    }
                    let outcome = landing.blocked.contains(member) ? CityAgentSystem.Handoff.noRoute
                        : agents.guideParty(id: member, job: job, plot: party.plot, own: ownMembers.contains(member),
                                            from: landing.dropoff.walkAccess, since: departure)
                    switch outcome {
                    case .arrived: landings[job]?.arrived.insert(member)
                    case .walking:
                        complete = false
                        walkers.insert(member)
                        routes[member] = .walking(member)
                    case .noRoute:
                        complete = false
                        if !landing.blocked.contains(member) { landings[job]?.blocked.insert(member) }
                        routes[member] = .sheltered(party.plot)
                    }
                }
            }
            if complete { landings[job]?.complete = true }
        }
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
            for (member, state) in routes {
                if unavailable.insert(member).inserted { move(member, to: state) }
                if let rest = walkingParties[member] {
                    for id in rest where unavailable.insert(id).inserted { move(id, to: state) }
                }
            }
            transfersDirty = false
            inVehicles = transport
            onFoot = routes
        }
        let canTakeBreak = !reduceMotion && !population.evacuating && !population.dark && !policy.wet
        for (id, plot) in onBreak {
            if !reduceMotion, !population.evacuating, free(id), case let .working(room)? = posts[id], room.building.plotID == plot,
               agents.guideBreak(id: id, plot: plot, own: ownMembers.contains(id), at: date) == .walking {
                reserve(id, at: .walking(plot))
                walkers.insert(id)
            } else {
                onBreak[id] = nil
            }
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
                      let id = members.last(where: { free($0) && !stallOperators.contains($0) }) {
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
                    guard let seats = agents.cafeSeats[plot], let workers = indoor[plot], workers.count >= 4 else { continue }
                    var candidates = workers.makeIterator()
                    // A quiet shift leaves its few staff at their posts.
                    let count = min(workers.count - 1, (workers.count + 3) / 7)
                    for seat in seats.prefix(count) {
                        var next = candidates.next()
                        while let id = next, !free(id) || stallOperators.contains(id) { next = candidates.next() }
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
        if canTakeBreak && date >= nextBreakReview {
            nextBreakReview = date.addingTimeInterval(2)
            let time = date.timeIntervalSinceReferenceDate
            for site in breakSites where free(site.member) {
                let phase = (time + site.phase).truncatingRemainder(dividingBy: site.interval)
                guard phase >= 0 && phase < 2.5 else { continue }
                if agents.guideBreak(id: site.member, plot: site.plot, own: ownMembers.contains(site.member), at: date) == .walking {
                    onBreak[site.member] = site.plot
                    reserve(site.member, at: .walking(site.plot))
                    walkers.insert(site.member)
                }
            }
        }
        agents.retainParties(walkers)
        for id in away where free(id) {
            if let post = posts[id] { move(id, to: post) }
        }
        away = busy
        return visible
    }
}

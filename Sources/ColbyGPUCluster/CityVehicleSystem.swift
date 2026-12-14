import CoreGraphics
import Foundation
import SwiftUI

/// Ambient car count: quiet when the cluster is idle, bustling under load.
func ambientTrafficCount(runningJobs: [ClusterJob]) -> Int {
    runningJobs.isEmpty ? 0 : min(CityVehicleSystem.AmbientTraffic.maximumDrivers, 4 + runningJobs.count * 2)
}

/// Sixteen physical yaw bins in world space; the vehicle model's nose is +X.
struct CityVehicleHeading: Equatable, Sendable {
    let angle: Int

    init(direction: CGVector) {
        angle = CityVoxelStack.angleStep(heading: atan2(direction.dy, direction.dx))
    }

    var direction: CGVector { Self.directions[angle] }

    // Collision and berth footprints retain CGFloat precision, but decode
    // exactly the same bin as the voxel stamp (including exact cardinals).
    private static let directions = CityVoxelStack.directions.enumerated().map { angle, unit in
        let yaw = CityVoxelStack.heading(angleStep: angle)
        return CGVector(dx: unit.x == 0 ? 0 : cos(yaw), dy: unit.y == 0 ? 0 : sin(yaw))
    }
}

/// One posed world vehicle, from a persistent commuter trip or authored traffic.
struct CityVehicle: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case commute(RGB)
        case service(packing: Bool)
        case queued(RGB)
        case ambient(direction: CGVector, forward: Bool, brightness: Double)
        case ferry(ahead: CGPoint, behind: CGPoint, station: CGFloat)
    }

    let id: String
    let x: CGFloat
    let y: CGFloat
    var alongX: Bool = true
    let kind: Kind
    /// Continuous body heading, quantized only for the voxel model.
    var voxelDirection: CGVector? = nil
    var parked: Bool = false
    var reasonText: String = ""
    var pendingJobID: String? = nil
    var portCall: CityVehicleSystem.PortCall = .crossing

    var isDocked: Bool { if case .docked = portCall { return true }; return false }
    var remainingDockTime: TimeInterval {
        if case let .docked(remaining) = portCall { return remaining }
        return 0
    }
    /// Decelerating or held at a light, STOP bar, crosswalk or queue: the
    /// tail lamps glow brake-red.
    var braking: Bool = false

    var commuteStyleSeed: Int? = nil

    var worldPosition: CGPoint { CGPoint(x: x, y: y) }

    /// One design seed for the voxel body and occupancy.
    var roadStyleHash: Int {
        switch kind {
        case .queued, .commute: return commuteStyleSeed ?? 0
        case .service: return 9
        case .ambient: return cityStableByteHash(id) & Int.max
        case .ferry: preconditionFailure("The ferry is not a road vehicle")
        }
    }

    var roadStyle: CityScale.Vehicle { Self.roadStyle(forHash: roadStyleHash) }

    static func commuteSeed(jobID: String, slot: Int) -> Int {
        // Rotate three silhouettes over distinct berths while using the
        // job ID to keep each vehicle's trim stable across frames.
        let trimSeed = (cityStableByteHash(jobID) & Int.max) % 8
        let variant = switch slot % 3 { case 0: 0; case 1: 7; default: 9 }
        return trimSeed * 10 + variant
    }

    static func roadStyle(forHash hash: Int) -> CityScale.Vehicle {
        switch (hash & Int.max) % 10 {
        case 0...4: return .sedan
        case 5...6: return .taxi
        case 7...8: return .van
        default: return .serviceTruck
        }
    }

    var groundFootprint: CGRect {
        CityVoxelVehicles.footprint(center: worldPosition, heading: voxelHeading.direction, style: roadStyle)
    }

    var voxelHeading: CityVehicleHeading {
        let direction: CGVector
        if let voxelDirection {
            direction = voxelDirection
        } else if case let .ambient(ambientDirection, _, _) = kind {
            direction = ambientDirection
        } else {
            direction = alongX ? CGVector(dx: 1, dy: 0) : CGVector(dx: 0, dy: 1)
        }
        return CityVehicleHeading(direction: direction)
    }

    var voxelCenter: CGPoint { worldPosition }

    /// The roadway climbs onto the deck; the ferry passes underneath it.
    var surfaceZ: CGFloat {
        if case .ferry = kind { return 0 }
        return CityBridge.shared.surfaceZ(at: worldPosition)
    }

    /// Parking state, independent of the frame's light policy.
    var canRunLights: Bool {
        switch kind {
        case .ferry: return false
        case .commute, .service: return !parked
        case .queued, .ambient: return true
        }
    }
}

struct CityVehicleFrame: Sendable {
    let assets: [String: CityVehicleAsset]
    let commuteByPlotID: [String: [CityVehicle]]
    let queue: [CityVehicle]
    let ambient: [CityVehicle]
    let ferry: CityVehicle
    let recentDropoffs: [CityVehicleSystem.Dropoff]
    let repairDeployments: [String: CGPoint]
}

/// Trip lifecycles follow scheduler observations, never the camera.
struct CityVehicleSystem {
    struct CommuteCar: Equatable, Identifiable {
        enum Phase: Equatable {
            case arriving(start: Date)
            case parked
            case leaving(start: Date)

            var isLeaving: Bool {
                if case .leaving = self { return true }
                return false
            }
        }

        var id: String
        let jobID: String
        var plotID: String
        let colorToken: RGB
        let parkingSlot: Int
        var destination: String
        var phase: Phase
        fileprivate var origin: CityVehicle?
        fileprivate var spot: CityParkingSpot?
        fileprivate var overflow = false
        fileprivate var leaveOnArrival = false
        var styleSeed: Int
    }

    struct Dropoff: Equatable, Sendable {
        let jobID: String
        let plotID: String
        let position: CGPoint
        let walkAccess: CGPoint
        let date: Date
    }

    private struct QueueCar {
        let id: String
        let jobID: String
        let color: RGB
        let styleSeed: Int
        let reasonText: String
        var position: CGPoint?
        let to: CGPoint?

        func pose(at point: CGPoint, braking: Bool = false) -> CityVehicle {
            CityVehicle(id: id, x: point.x, y: point.y, alongX: false,
                        kind: .queued(color), voxelDirection: CityVehicleSystem.queueHeading,
                        reasonText: reasonText, pendingJobID: jobID, braking: braking, commuteStyleSeed: styleSeed)
        }
    }

    private static let queueShoulderX = CityBridge.centerX - CityRoadNetwork.bridgeQueueOffset
    private static let queueHeading = CGVector(dx: 0, dy: 1)
    private static let queueTailPitch = followingGap(leader: .serviceTruck, follower: .serviceTruck) + 0.10

    private var carsByPlotID: [String: [CommuteCar]] = [:]
    private var plotByJobID: [String: String] = [:]
    private(set) var economy = CityEconomy()
    var assets: [String: CityVehicleAsset] { economy.vehicles }
    private var parkingChanged = true
    private var queue: [QueueCar] = []
    private var queueJobs: [PendingJob] = []
    private var queueChange: (date: Date, reduceMotion: Bool)?
    private var activeQueueAnchors: [CGPoint] = []
    private var ferryClock: (date: Date, phase: TimeInterval, travel: TimeInterval)?
    private(set) var recentDropoffs: [Dropoff] = []
    private var drivers: [String: VehicleAgent] = [:]
    private var reservations = CityTrafficControl.Reservations()
    private var trafficClock: Date?
    private var trafficSignature: Int?
    private var roadClosureID: UUID?
    private var permittedAmbient: [Int]?
    private var reachableCommuteSpots: [String: [CityParkingSpot]]?
    private var reachableFleetSpots: [String: CityParkingSpot]?
    private(set) var lastTrafficSteps = 0
    private var ambientIDs: [String] = []
    private var pendingHandoffs = Set<String>()
    private var fleetRepairs: Set<String> = []
    private var fleet: [FleetTrip] = []
    private var fleetLayoutID: UUID?
    private var fleetRuins: [String: RuinTier] = [:]
    private var fleetFreeing: Set<String> = []
    private var rubble: [CityTrafficControl.Tile: [CGRect]] = [:]

    private struct FleetRequest {
        let plotID: String
        let ruin: RuinTier?
        let repair: Bool

        var packing: Bool { ruin == nil && !repair }
        var priority: Int { ruin.map { $0.rawValue + 1 } ?? (repair ? 1 : 0) }
    }

    private struct FleetTrip {
        enum Phase { case waiting, arriving, parked, leaving }

        let node: String
        let id: String
        let spot: CityParkingSpot
        var request: FleetRequest
        var phase: Phase = .waiting
        var requested = true
        var readyAt: Date
    }

    private struct StreetCautions {
        typealias Tile = CityTrafficControl.Tile
        let rubble: [Tile: [CGRect]]
        let fleeing: [Tile: [CGPoint]]

        init(rubble: [Tile: [CGRect]], fleeing: [CGPoint]) {
            self.rubble = rubble
            self.fleeing = Dictionary(grouping: fleeing, by: Tile.init)
        }

        func limit(_ decision: inout CityTrafficControl.Decision, for car: CityTrafficParticipant) {
            guard !rubble.isEmpty || !fleeing.isEmpty else { return }
            let cell = Tile(car.position)
            if decision.target > 1.4, rubble[cell]?.contains(where: { $0.contains(car.position) }) == true {
                decision.target = 1.4
                decision.reason = .rubble
            }
            guard !fleeing.isEmpty, decision.target > 0 else { return }
            let lookahead = CityTrafficControl.lookahead
            let halfLength = car.length / 2
            let halfWidth = car.width / 2
            let direction = car.cursor?.tangent ?? car.heading
            for y in (cell.y - 1)...(cell.y + 1) {
                for x in (cell.x - 1)...(cell.x + 1) {
                    guard let people = fleeing[Tile(x: x, y: y)] else { continue }
                    for person in people {
                        let dx = person.x - car.position.x, dy = person.y - car.position.y
                        let along = dx * direction.dx + dy * direction.dy
                        let lateral = abs(dx * direction.dy - dy * direction.dx)
                        guard along >= 0, along <= lookahead, lateral < halfWidth + 1.2 else { continue }
                        if lateral < halfWidth + 0.40 {
                            decision.stop(in: along - halfLength - 0.6, for: .pedestrian)
                        } else if decision.target > 1.65 {
                            decision.target = 1.65
                            decision.reason = .pedestrian
                        }
                    }
                }
            }
        }
    }

    static let trafficStep: TimeInterval = 1.0 / 30
    static let maxTrafficSteps = 8
    static let suspensionGap: TimeInterval = 1.25

    mutating func removePlot(_ id: String) {
        for car in commuters(in: id) {
            plotByJobID[car.jobID] = nil
            pendingHandoffs.remove(car.id)
            drivers[car.id] = nil
        }
        carsByPlotID[id] = nil
        parkingChanged = true
    }

    mutating func setQueue(_ jobs: [PendingJob], at date: Date, reduceMotion: Bool) {
        queueJobs = jobs
        queueChange = (date, reduceMotion)
    }

    private mutating func placeQueue(anchors: [CGPoint], date: Date) {
        let sameLayout = anchors == activeQueueAnchors
        guard !sameLayout || queueChange != nil else { return }
        let (start, reduceMotion) = queueChange ?? (date, true)
        queueChange = nil
        activeQueueAnchors = anchors
        let previous = Dictionary(uniqueKeysWithValues: queue.map { ($0.jobID, $0) })
        var occupiedIDs = Set(carsByPlotID.values.joined().map(\.id))
        // Keep offsite jobs in the same queue so dispatch never has to
        // reconstruct identity, paint or order from the visible prefix.
        let clearing = carsByPlotID.values.joined().compactMap { car -> CGPoint? in
            guard let origin = car.origin else { return nil }
            return drivers[car.id]?.position ?? origin.worldPosition
        }
        var nextAnchor = 0
        // A change in scheduler priority cannot make two cars swap bodies
        // on the shoulder. Survivors keep their physical order; selected
        // backfill jobs can pull out from any berth.
        let ranks = Dictionary(uniqueKeysWithValues: queue.enumerated().map { ($0.element.jobID, $0.offset) })
        let ordered = queueJobs.sorted { (ranks[$0.id] ?? .max) < (ranks[$1.id] ?? .max) }
        let occupied = Set(queue.compactMap { $0.position.map(SeatKey.init) })
        queue = ordered.enumerated().map { slot, job in
            let old = previous[job.id]
            if old?.position == nil {
                while nextAnchor + 1 < anchors.count, clearing.contains(where: {
                    hypot($0.x - anchors[nextAnchor].x, $0.y - anchors[nextAnchor].y) < Self.queueTailPitch - 0.01
                }) { nextAnchor += 1 }
            }
            let target = anchors.indices.contains(nextAnchor) ? anchors[nextAnchor] : nil
            nextAnchor += 1
            let base = "commuter-\(job.id)"
            var id = old?.id ?? base
            // A requeued job can return before its first car leaves town.
            var suffix = 1
            while !occupiedIDs.insert(id).inserted {
                id = "\(base)#\(suffix)"
                suffix += 1
            }
            let reason = job.reason.isEmpty ? "Waiting for resources" : job.reason
            let text = "Queued · \(job.id) · \(reason)"
            if let old, sameLayout, old.id == id, old.to == target, old.reasonText == text { return old }
            let from: CGPoint?
            if let target, sameLayout, !reduceMotion, old?.position == nil,
               occupied.contains(SeatKey(target)) || clearing.contains(where: { hypot($0.x - target.x, $0.y - target.y) < Self.queueTailPitch - 0.01 }) {
                from = nil
            } else {
                from = (sameLayout && !reduceMotion ? old?.position : nil) ?? target
            }
            let seed = old?.styleSeed ?? CityVehicle.commuteSeed(jobID: job.id, slot: slot)
            drivers[id] = nil
            if let from, let target, from != target {
                let route = CityWorldDirector.RouteMetrics([(from.x, from.y), (target.x, target.y)])
                drivers[id] = VehicleAgent(id: id, path: .init(route), style: CityVehicle.roadStyle(forHash: seed),
                                           cruise: 3.8, start: start, admitted: true, staging: true)
            }
            return QueueCar(id: id, jobID: job.id, color: carColorRGB(for: job.user), styleSeed: seed,
                            reasonText: text, position: target == nil ? nil : from, to: target)
        }
        let current = Set(queue.map(\.id))
        for car in previous.values where !current.contains(car.id) { drivers[car.id] = nil }
    }

    /// Backfill can start a job behind the head; consume that job's own car.
    mutating func promoteQueuedCars(for events: [ClusterWorldEvent], scape: CityScape, at date: Date,
                                    reduceMotion: Bool) -> [String: [String: CityVehicle]] {
        guard !queue.isEmpty else { return [:] }
        var origins: [String: [String: CityVehicle]] = [:]
        for case let .jobStarted(job, plots, true, _) in events {
            guard let index = queue.firstIndex(where: { $0.jobID == job.id }) else { continue }
            let car = queue.remove(at: index)
            drivers[car.id] = nil
            queueJobs.removeAll { $0.id == job.id }
            guard let plotID = scape.allocations.primaryPlotID(for: job.id), plots.contains(plotID) else { continue }
            origins[plotID, default: [:]][job.id] = car.pose(at: car.position ?? CityRoadNetwork.commuteLaneEntry)
        }
        return origins
    }

    func commuters(in plotID: String) -> [CommuteCar] { carsByPlotID[plotID] ?? [] }

    static func occupiesCurb(_ job: ClusterJob) -> Bool {
        job.holdsAllocation
    }

    /// An allocation moving to another device changes the destination, not
    /// the physical car. Keep its route, paint and stall, even if the former
    /// plot was reconciled first and marked it for departure this poll.
    private mutating func transfer(job: ClusterJob, to plot: CityPlot) -> CommuteCar? {
        guard let key = plotByJobID[job.id], key != plot.id,
              let index = carsByPlotID[key]?.firstIndex(where: { $0.jobID == job.id }),
              var car = carsByPlotID[key]?.remove(at: index) else { return nil }
        if carsByPlotID[key]?.isEmpty == true { carsByPlotID[key] = nil }
        car.plotID = plot.id
        car.destination = "\(plot.node.name) · \(job.id) · \(job.user)"
        car.leaveOnArrival = false
        if car.phase.isLeaving, drivers[car.id] == nil { car.phase = .parked }
        if case .arriving = car.phase { pendingHandoffs.insert(car.id) }
        return car
    }

    mutating func reconcile(plot: CityPlot, previous: Set<String>, current: Set<String>,
                            queuedOrigins: [String: CityVehicle], endedJobs: Set<String>, date: Date, animate: Bool) {
        let id = plot.id
        guard plot.mode != .unknown else { removePlot(id); return }
        let eligible = plot.mode == .lit || plot.mode == .half
        let old = commuters(in: id)
        parkingChanged = true
        var next: [CommuteCar] = []
        if eligible {
            let oldByJob = Dictionary(uniqueKeysWithValues: old.map { ($0.jobID, $0) })
            var occupied = Set(old.lazy.map(\.parkingSlot))
            var freeSlot = 0
            func takeParkingSlot() -> Int {
                while occupied.contains(freeSlot) { freeSlot += 1 }
                occupied.insert(freeSlot)
                return freeSlot
            }
            for job in plot.node.jobs.sorted(by: { $0.id < $1.id }) where current.contains(job.id) && !endedJobs.contains(job.id) {
                let transferred = oldByJob[job.id] == nil ? transfer(job: job, to: plot) : nil
                var car: CommuteCar
                if let existing = oldByJob[job.id] ?? transferred {
                    car = existing
                } else {
                    let slot = takeParkingSlot()
                    car = CommuteCar(id: "\(id)|\(job.id)", jobID: job.id, plotID: id, colorToken: carColorRGB(for: job.user),
                                     parkingSlot: slot, destination: "\(plot.node.name) · \(job.id) · \(job.user)", phase: .parked,
                                     styleSeed: CityVehicle.commuteSeed(jobID: job.id, slot: max(0, plot.gpuIndex - 1) + slot))
                }
                let origin = queuedOrigins[job.id]
                if let origin {
                    drivers[car.id] = nil
                    car.id = origin.id
                    car.styleSeed = origin.roadStyleHash
                    car.origin = origin.worldPosition == CityRoadNetwork.commuteLaneEntry ? nil : origin
                }
                if !animate {
                    car.phase = .parked
                    if origin != nil { pendingHandoffs.insert(car.id) }
                } else if origin != nil || (transferred == nil && !previous.contains(job.id)) || car.phase.isLeaving {
                    drivers[car.id] = nil
                    car.leaveOnArrival = false
                    car.phase = .arriving(start: date)
                    pendingHandoffs.insert(car.id)
                }
                next.append(car)
            }
        }
        if animate {
            for car in old where !eligible || !current.contains(car.jobID) || endedJobs.contains(car.jobID) {
                var departing = car
                if case .leaving = car.phase {
                    next.append(car)
                    continue
                }
                pendingHandoffs.remove(car.id)
                if car.overflow { continue }
                // Let an interrupted trip reach its berth before exiting.
                // Reversing in place put its nose in the oncoming lane.
                if case .arriving = car.phase {
                    departing.leaveOnArrival = true
                } else {
                    departing.phase = .leaving(start: date)
                }
                next.append(departing)
            }
        }
        let live = Set(next.map(\.id))
        for car in old where !live.contains(car.id) {
            plotByJobID[car.jobID] = nil
            drivers[car.id] = nil
            pendingHandoffs.remove(car.id)
        }
        for car in next { plotByJobID[car.jobID] = id }
        carsByPlotID[id] = next.isEmpty ? nil : next.sorted { $0.jobID < $1.jobID }
    }

    static func followingGap(leader: CityScale.Vehicle, follower: CityScale.Vehicle) -> CGFloat {
        CityTrafficControl.followingGap(leaderLength: leader.length, followerLength: follower.length)
    }

    /// Only real arrivals publish handoffs. A scheduler poll must never
    /// advance an active trip or consume an event before the world frame.
    mutating func settle(at date: Date, reduceMotion: Bool) {
        guard reduceMotion else { return }
        for id in carsByPlotID.keys {
            let old = commuters(in: id)
            for car in old {
                drivers[car.id] = nil
                if car.phase.isLeaving || car.leaveOnArrival { plotByJobID[car.jobID] = nil }
            }
            carsByPlotID[id] = old.compactMap { car in
                guard !car.phase.isLeaving, !car.leaveOnArrival else { return nil }
                var settled = car
                settled.phase = .parked
                return settled
            }
        }
    }

    private mutating func reconcileFleet(scape: CityScape, spots: [String: CityParkingSpot], layoutID: UUID?,
                                         ruinTiers: [String: RuinTier], telemetry: CityTelemetryDirectives,
                                         date: Date, reduceMotion: Bool, repairPlots: Set<String>, roadsChanged: Bool) {
        let freeing = Set(telemetry.plots.lazy.filter { $0.value.freeingSoonSeconds != nil }.map(\.key))
        let newLayout = fleetLayoutID != layoutID
        if newLayout || roadsChanged {
            fleet.removeAll()
            fleetLayoutID = layoutID
        }
        if newLayout || roadsChanged || fleetRuins != ruinTiers || fleetFreeing != freeing || fleetRepairs != repairPlots {
            fleetRepairs = repairPlots
            fleetRuins = ruinTiers
            fleetFreeing = freeing
            rubble.removeAll(keepingCapacity: true)
            var requests: [String: FleetRequest] = [:]
            for plot in scape.plots {
                let ruin = ruinTiers[plot.id]
                if ruin == .collapsed, !plot.isCivic {
                    let caution = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -4.2, dy: -4.2)
                    CityTrafficControl.Tile.covering(caution) { rubble[$0, default: []].append(caution) }
                }
                let node = plot.node.name
                let repair = repairPlots.contains(plot.id)
                guard repair || ruin != nil || freeing.contains(plot.id), spots[node] != nil else { continue }
                let candidate = FleetRequest(plotID: plot.id, ruin: ruin, repair: repair)
                if let known = requests[node], known.priority > candidate.priority
                    || (known.priority == candidate.priority && known.plotID < plot.id) { continue }
                requests[node] = candidate
            }
            for index in fleet.indices {
                let request = requests.removeValue(forKey: fleet[index].node)
                fleet[index].requested = request != nil
                if let request { fleet[index].request = request }
            }
            for (node, request) in requests {
                guard let spot = spots[node] else { continue }
                fleet.append(FleetTrip(node: node, id: "fleet-\(node)", spot: spot, request: request, readyAt: date))
            }
            // Repairs get the shared bridge entry before loading pickups.
            fleet.sort {
                $0.request.priority == $1.request.priority
                    ? $0.node < $1.node : $0.request.priority > $1.request.priority
            }
        }
        for trip in fleet where !trip.requested && (trip.phase == .waiting || reduceMotion) { drivers[trip.id] = nil }
        fleet.removeAll { !$0.requested && ($0.phase == .waiting || reduceMotion) }
        for index in fleet.indices {
            if reduceMotion {
                fleet[index].phase = .parked
                drivers[fleet[index].id] = nil
            } else if fleet[index].phase == .parked && !fleet[index].requested {
                fleet[index].phase = .leaving
                fleet[index].readyAt = date
            }
        }
    }

    private struct SeatKey: Hashable {
        let x: CGFloat
        let y: CGFloat
        init(_ point: CGPoint) { x = point.x; y = point.y }
    }

    /// Keep an existing reservation through the entire departure. First
    /// allocate local capacity, then lend unused slots to oversubscribed
    /// sites in a stable order. A full city uses offsite park-and-ride.
    private mutating func assignSpots(_ pools: [String: [CityParkingSpot]], reset: Bool) {
        guard parkingChanged || reset else { return }
        parkingChanged = false
        let ids = carsByPlotID.keys.sorted()
        var taken = Set<SeatKey>()
        for id in ids {
            guard var cars = carsByPlotID[id] else { continue }
            for i in cars.indices {
                if reset { cars[i].spot = nil; cars[i].overflow = false }
                if let spot = cars[i].spot { taken.insert(SeatKey(spot.center)) }
            }
            carsByPlotID[id] = cars
        }
        var overflow: [(String, Int)] = []
        for id in ids {
            guard var cars = carsByPlotID[id] else { continue }
            let local = pools[id] ?? []
            var next = 0
            for i in cars.indices where cars[i].spot == nil && !cars[i].overflow {
                while next < local.count, taken.contains(SeatKey(local[next].center)) { next += 1 }
                if next < local.count {
                    cars[i].spot = local[next]
                    taken.insert(SeatKey(local[next].center))
                    next += 1
                } else { overflow.append((id, i)) }
            }
            carsByPlotID[id] = cars
        }
        guard !overflow.isEmpty else { return }
        var available = pools.keys.sorted().lazy.flatMap { pools[$0] ?? [] }.filter { !taken.contains(SeatKey($0.center)) }.makeIterator()
        for (id, i) in overflow {
            if let spot = available.next() {
                carsByPlotID[id]?[i].spot = spot
            } else {
                carsByPlotID[id]?[i].overflow = true
                carsByPlotID[id]?[i].phase = .parked
            }
        }
    }

    private mutating func prepareDrivers(scape: CityScape, date: Date, reduceMotion: Bool, closures: CityRoadClosures) {
        let graph = CityMobilityGraph(network: scape.roadNetwork, closures: closures)
        for cars in carsByPlotID.values {
            for car in cars where drivers[car.id] == nil {
                guard let spot = car.spot else { continue }
                let start: Date
                switch car.phase {
                case .parked: continue
                case let .arriving(t), let .leaving(t): start = t
                }
                guard let lane = graph.parkingPath(spot, departing: car.phase.isLeaving, from: car.origin?.worldPosition) else { continue }
                drivers[car.id] = VehicleAgent(id: car.id, path: lane, style: CityVehicle.roadStyle(forHash: car.styleSeed),
                                              cruise: CityTrafficControl.commuteCruise, start: start,
                                              admitted: car.phase.isLeaving || car.origin != nil)
            }
        }
        for i in fleet.indices where fleet[i].phase != .parked && drivers[fleet[i].id] == nil {
            let trip = fleet[i]
            guard let lane = graph.parkingPath(trip.spot, departing: trip.phase == .leaving, from: nil) else { continue }
            drivers[trip.id] = VehicleAgent(id: trip.id, path: lane, style: .serviceTruck, cruise: 4.8,
                                            start: trip.readyAt, admitted: trip.phase == .leaving)
            fleet[i].phase = trip.phase == .leaving ? .leaving : .arriving
        }
        let ambient = scape.ambientTraffic
        let count = min(permittedAmbient?.count ?? ambient.driverCount, ambientTrafficCount(runningJobs: scape.runningJobs))
        while ambientIDs.count > count { drivers[ambientIDs.removeLast()] = nil }
        while ambientIDs.count < count {
            let slot = ambientIDs.count
            let index = permittedAmbient?[slot] ?? slot
            var driver = ambient.agent(index, at: date, reduceMotion: reduceMotion)
            if slot.isMultiple(of: 2) {
                scape.trafficControl.seedApproach(&driver, ordinal: slot / 2)
            }
            // A cold start seeds free, non-conflicting pavement analytically,
            // rather than running half a minute of synthetic traffic.
            for _ in 0..<32 {
                let pose = driver.position
                let clear = !drivers.values.contains {
                    let other = $0.position
                    return hypot(pose.x - other.x, pose.y - other.y) < Self.followingGap(leader: $0.style, follower: driver.style) + 0.4
                }
                if clear && scape.trafficControl.canPauseForUFO(driver.participant) {
                    driver.admitted = true
                    break
                }
                driver.advance(2.65)
            }
            ambientIDs.append(driver.id)
            drivers[driver.id] = driver
        }
    }

    private mutating func advanceTraffic(to date: Date, control: CityTrafficControl, walkers: [CGPoint],
                                         ufo: CityUFOGroundNotice?, cautions: StreetCautions, reduceMotion: Bool) {
        let previous = trafficClock ?? min(date, drivers.values.lazy.map(\.start).min() ?? date)
        let elapsed = date.timeIntervalSince(previous)
        trafficClock = date
        lastTrafficSteps = 0
        let ids = drivers.keys.sorted()
        guard !ids.isEmpty else { reservations = .init(); return }
        if reduceMotion || elapsed > Self.suspensionGap || elapsed < 0 {
            reservations = .init()
            for id in ids {
                guard var car = drivers[id], !car.path.loops else { continue }
                let available = max(0, date.timeIntervalSince(max(car.start, previous)))
                let travel = reduceMotion ? car.path.length : CGFloat(available) * car.cruise
                if travel > 0 {
                    car.advance(travel)
                    // Re-admit partially completed trips against the current
                    // live bodies, not against a stale pre-suspension convoy.
                    car.admitted = false
                    car.memory = .init()
                    car.v = 0
                    drivers[id] = car
                }
            }
        }
        // A short hitch gets a bounded number of larger substeps; a pause
        // settles expired transitions without replay or time-dilated tickets.
        let duration = reduceMotion || elapsed > Self.suspensionGap ? 0 : max(0, elapsed)
        let steps = min(Self.maxTrafficSteps, Int(ceil(duration / Self.trafficStep)))
        lastTrafficSteps = steps
        let occupied = control.crosswalkOccupancy(walkers)
        let dt = steps > 0 ? duration / Double(steps) : 0
        for tick in 0..<max(1, steps) {
            let time = date.addingTimeInterval(-dt * Double(steps - tick - 1))
            var participants: [CityTrafficParticipant] = []
            var nearby = CityTrafficControl.Neighborhood()
            participants.reserveCapacity(ids.count)
            for id in ids {
                guard let driver = drivers[id], driver.admitted, !driver.finished, driver.start <= time else { continue }
                nearby.insert(participants.count, at: driver.position)
                participants.append(driver.participant)
            }
            for id in ids {
                guard var car = drivers[id], !car.admitted, !car.finished, car.start <= time else { continue }
                let p = car.position
                let h = CityVehicleHeading(direction: car.heading).direction
                let blocked = nearby.contains(near: p, radius: 3) { index in
                    let other = participants[index]
                    if other.laneID == car.lane.id {
                        let gap = CityTrafficControl.followingGap(leaderLength: other.length, followerLength: car.style.length)
                        return abs(other.station - car.lane.origin - car.s) < gap + 0.10
                    }
                    let heading = CityVehicleHeading(direction: other.heading).direction
                    return CityTrafficControl.bodiesOverlap(p, h, car.style.length, car.style.width,
                                                            other.position, heading, other.length, other.width, margin: 0.02)
                }
                guard !blocked else { continue }
                car.admitted = true
                drivers[id] = car
                nearby.insert(participants.count, at: p)
                participants.append(car.participant)
            }
            guard dt > 0, !participants.isEmpty else { continue }
            var memory = participants.map { $0.cursor!.memory }
            var decisions = control.decisions(for: participants, memory: &memory, reservations: &reservations,
                                              occupied: occupied, date: time, dt: dt, neighborhood: nearby)
            // Commit in deterministic order. Check the exact rendered body
            // against already committed poses and the old poses of cars
            // still to move, including a yaw change at a tight corner.
            var committed = participants.map {
                (position: $0.position, heading: CityVehicleHeading(direction: $0.heading).direction)
            }
            // A staging follower entering the vacated bay must not get
            // between the turning car and the rest of its sweep.
            var merging = [CGFloat]()
            if participants.contains(where: { $0.cursor?.staging == true }) {
                for p in participants {
                    if let driver = p.cursor, let end = driver.path.entryManeuverEnd, driver.distance < end {
                        merging.append(driver.path.edges[0].start.y)
                    }
                }
            }
            for (index, participant) in participants.enumerated() {
                var car = participant.cursor!
                let delta = min(dt, time.timeIntervalSince(car.start))
                guard delta > 0 else { continue }
                if car.staging {
                    for berth in merging where berth > car.position.y && berth <= car.path.edges.last!.end.y {
                        decisions[index].stop(in: berth - car.position.y - Self.queueTailPitch, for: .leader)
                    }
                }
                cautions.limit(&decisions[index], for: participant)
                if let ufo, ufo.contains(car.position), control.canPauseForUFO(participant) {
                    decisions[index].stop(in: 0, for: .ufo)
                }
                car.v = CityTrafficControl.apply(decisions[index], speed: car.v, memory: &memory[index], dt: delta)
                car.memory = memory[index]
                car.advance(car.v * CGFloat(delta), dt: CGFloat(delta))
                if car.distance != participant.cursor!.distance {
                    let p = car.position
                    let h = CityVehicleHeading(direction: car.heading).direction
                    let span = CityScale.Vehicle.maximumTurningRadius * 2 + 0.004
                    let blocked = nearby.contains(near: p, radius: 4) { j in
                        guard j != index else { return false }
                        let other = committed[j]
                        guard abs(other.position.x - p.x) < span, abs(other.position.y - p.y) < span else { return false }
                        if car.staging || participants[j].cursor?.staging == true {
                            let own = CityVoxelVehicles.footprint(center: p, heading: h, style: car.style)
                            let their = CityVoxelVehicles.footprint(center: other.position, heading: other.heading,
                                                                   style: participants[j].cursor!.style)
                            return own.intersects(their)
                        }
                        return CityTrafficControl.bodiesOverlap(p, h, car.style.length, car.style.width,
                                                                other.position, other.heading, participants[j].length,
                                                                participants[j].width, margin: 0.002)
                    }
                    if blocked {
                        car = participant.cursor!
                        car.v = 0
                        car.memory.braking = true
                        car.memory.brakeHold = 0.25
                    } else {
                        committed[index] = (p, h)
                    }
                }
                drivers[car.id] = car
            }
        }
    }

    private mutating func finishTrips(scape: CityScape, date: Date) {
        recentDropoffs.removeAll { date.timeIntervalSince($0.date) > 4 }
        for i in queue.indices {
            guard let driver = drivers[queue[i].id] else { continue }
            queue[i].position = driver.admitted || driver.finished ? driver.position : nil
            if driver.finished { drivers[driver.id] = nil }
        }
        for i in queue.indices where queue[i].position == nil && queue[i].to != nil && drivers[queue[i].id] == nil {
            guard let target = queue[i].to else { continue }
            let clear = !queue.contains { seat in
                guard let p = seat.position else { return false }
                return hypot(p.x - target.x, p.y - target.y) < Self.queueTailPitch - 0.01
            } && !drivers.values.contains {
                let p = $0.position
                return $0.admitted && abs(p.x - target.x) < CityScale.Vehicle.serviceTruck.width
                    && abs(p.y - target.y) < Self.queueTailPitch - 0.01
            }
            if clear { queue[i].position = target }
        }
        for id in carsByPlotID.keys.sorted() {
            guard var cars = carsByPlotID[id] else { continue }
            var changed = false
            for i in cars.indices.reversed() {
                let car = cars[i]
                if let driver = drivers[car.id], driver.finished {
                    drivers[car.id] = nil
                    changed = true
                    if car.phase.isLeaving || (car.leaveOnArrival && driver.unusedTravel >= (car.spot?.route.outbound.length ?? 0)) {
                        plotByJobID[car.jobID] = nil
                        cars.remove(at: i)
                        continue
                    }
                    cars[i].phase = car.leaveOnArrival ? .leaving(start: date) : .parked
                    cars[i].origin = nil
                }
                guard cars[i].phase == .parked, pendingHandoffs.remove(car.id) != nil else { continue }
                let walk = car.spot?.walkAccess ?? scape.plots.first(where: { $0.id == id }).map {
                    CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.d + 0.4)
                } ?? CityBridge.join
                recentDropoffs.append(.init(jobID: car.jobID, plotID: id, position: car.spot?.center ?? walk,
                                            walkAccess: walk, date: date))
            }
            if changed { carsByPlotID[id] = cars.isEmpty ? nil : cars }
        }
        for i in fleet.indices.reversed() {
            let trip = fleet[i]
            guard let driver = drivers[trip.id], driver.finished else { continue }
            let unused = driver.unusedTravel
            drivers[trip.id] = nil
            if !trip.requested && (trip.phase == .leaving || unused >= trip.spot.route.outbound.length) {
                fleet.remove(at: i)
                continue
            }
            if trip.phase == .leaving { fleet[i].phase = .waiting }
            else { fleet[i].phase = trip.requested ? .parked : .leaving }
            fleet[i].readyAt = date
        }
    }

    private func pose(id: String, spot: CityParkingSpot, parked: Bool,
                      kind: CityVehicle.Kind, reason: String, seed: Int? = nil) -> CityVehicle? {
        var position = spot.center, direction = spot.heading
        var braking = false
        if !parked {
            guard let driver = drivers[id], driver.admitted else { return nil }
            position = driver.position
            direction = driver.heading
            braking = driver.memory.braking
        }
        return CityVehicle(id: id, x: position.x, y: position.y, alongX: abs(direction.dx) >= abs(direction.dy),
                           kind: kind, voxelDirection: direction, parked: parked, reasonText: reason,
                           braking: braking, commuteStyleSeed: seed)
    }

    mutating func frame(scape: CityScape, placement: CityPlacementPlan, date: Date, reduceMotion: Bool,
                        riverTempo: Double, walkers: [CGPoint] = [], ufoNotice: CityUFOGroundNotice? = nil,
                        ferry: CityVehicle? = nil, ruinTiers: [String: RuinTier] = [:],
                        telemetry: CityTelemetryDirectives = .empty, fleeing: [CGPoint] = [],
                        layoutID: UUID? = nil, repairPlots: Set<String> = [],
                        roadClosures: CityRoadClosures = .empty) -> CityVehicleFrame {
        let signature = scape.ambientTraffic.signature
        let roadsChanged = roadClosureID != roadClosures.id
        let reset = trafficSignature != signature || fleetLayoutID != layoutID || roadsChanged
        if reset {
            roadClosureID = roadClosures.id
            if roadClosures.isEmpty {
                permittedAmbient = nil
                reachableCommuteSpots = nil
                reachableFleetSpots = nil
            } else {
                let graph = CityMobilityGraph(network: scape.roadNetwork, closures: roadClosures)
                permittedAmbient = scape.ambientTraffic.driverIndices(permittedBy: graph)
                reachableCommuteSpots = placement.commuteSpots.mapValues { $0.filter { graph.permits($0.route) } }
                reachableFleetSpots = placement.fleetSpots.filter { graph.permits($0.value.route) }
            }
            drivers.removeAll(keepingCapacity: true)
            ambientIDs.removeAll(keepingCapacity: true)
            trafficClock = nil
            reservations = .init()
            trafficSignature = signature
        }
        placeQueue(anchors: placement.queueAnchors, date: date)
        assignSpots(reachableCommuteSpots ?? placement.commuteSpots, reset: reset)
        reconcileFleet(scape: scape, spots: reachableFleetSpots ?? placement.fleetSpots, layoutID: layoutID, ruinTiers: ruinTiers,
                       telemetry: telemetry, date: date, reduceMotion: reduceMotion, repairPlots: repairPlots,
                       roadsChanged: roadsChanged)
        prepareDrivers(scape: scape, date: date, reduceMotion: reduceMotion, closures: roadClosures)
        advanceTraffic(to: date, control: scape.trafficControl, walkers: walkers, ufo: ufoNotice,
                       cautions: StreetCautions(rubble: rubble, fleeing: fleeing), reduceMotion: reduceMotion)
        finishTrips(scape: scape, date: date)
        var ledger: [String: CityVehicleAsset] = [:]
        var commute: [String: [CityVehicle]] = [:]
        for (id, cars) in carsByPlotID {
            for car in cars {
                let parked = car.phase == .parked, leaving = car.phase.isLeaving
                let trip = parked ? "Parked at" : leaving ? "Leaving" : "Arriving at"
                let vehicle = car.spot.flatMap {
                    pose(id: car.id, spot: $0, parked: parked, kind: .commute(car.colorToken),
                         reason: "\(trip) \(car.destination)", seed: car.styleSeed)
                }
                if let vehicle { commute[id, default: []].append(vehicle) }
                let phase: CityVehicleAsset.Phase = car.overflow ? .overflow : parked ? .parked : leaving ? .departing
                    : vehicle == nil ? .queued : .driving
                ledger[car.id] = .init(id: car.id, jobID: car.jobID, plotID: id, phase: phase,
                                       position: vehicle?.worldPosition, spot: car.spot)
            }
        }
        var deployments: [String: CGPoint] = [:]
        for trip in fleet {
            let id = trip.request.plotID, parked = trip.phase == .parked, leaving = trip.phase == .leaving
            let task = trip.request.packing ? (parked ? "Loading at the reserved berth" : "Dispatch pickup")
                : (parked ? "Repair crew deployed" : "Repair crew en route")
            let vehicle = pose(id: trip.id, spot: trip.spot, parked: parked,
                               kind: .service(packing: trip.request.packing),
                               reason: "\(leaving ? "Returning to depot" : task) · \(trip.node)")
            if let vehicle { commute[id, default: []].append(vehicle) }
            ledger[trip.id] = .init(id: trip.id, jobID: nil, plotID: id,
                                    phase: parked ? .parked : leaving ? .departing : vehicle == nil ? .queued : .driving,
                                    position: vehicle?.worldPosition, spot: trip.spot)
            if parked, !trip.request.packing { deployments[id] = trip.spot.walkAccess }
        }
        for car in queue {
            ledger[car.id] = .init(id: car.id, jobID: car.jobID, plotID: nil, phase: .queued, position: car.position, spot: nil)
        }
        var ambient: [CityVehicle] = []
        for (i, id) in ambientIDs.enumerated() {
            guard let driver = drivers[id] else { continue }
            if driver.admitted { ambient.append(scape.ambientTraffic.vehicle(permittedAmbient?[i] ?? i, agent: driver)) }
            ledger[id] = .init(id: id, jobID: nil, plotID: nil, phase: driver.admitted ? .driving : .queued,
                               position: driver.admitted ? driver.position : nil, spot: nil)
        }
        economy.vehicles = ledger
        let staged = queue.compactMap { car in
            car.position.map { car.pose(at: $0, braking: drivers[car.id]?.memory.braking == true) }
        }
        return CityVehicleFrame(assets: ledger, commuteByPlotID: commute, queue: staged, ambient: ambient,
                                ferry: ferry ?? sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo),
                                recentDropoffs: recentDropoffs, repairDeployments: deployments)
    }

    func ambientSpeed(_ index: Int) -> CGFloat? {
        guard ambientIDs.indices.contains(index) else { return nil }
        return drivers[ambientIDs[index]]?.v
    }

    /// The front is downstream. A gap closes in the same direction as the
    /// active lane; no car has to reverse through a queue or a signal.
    static let queueHead = CGPoint(x: queueShoulderX, y: CityRoadNetwork.commuteEntry.y - queueTailPitch)

    static func queueAnchors(count: Int) -> [CGPoint] {
        (0..<max(0, count)).map { CGPoint(x: queueShoulderX, y: queueHead.y - CGFloat($0) * queueTailPitch) }
    }

    static func validatedQueueAnchors(occupancy: CityOccupancy) -> [CGPoint] {
        let pavement = occupancy.footprints.compactMap { footprint -> CGRect? in
            switch footprint.tag {
            case .avenue, .road, .bridge: footprint.rect
            default: nil
            }
        }
        let blockers: Set<CityOccupancy.Tag> = [.prop, .fixture, .parkedCar, .lamp, .building, .shop, .tree, .plot]
        let obstacles = occupancy.footprints.filter { blockers.contains($0.tag) }.map(\.rect)
        let intersections = occupancy.polygons.filter { blockers.contains($0.tag) }
        let merge = CityRoadNetwork.commuteLaneEntry
        let largest = CityScale.Vehicle.serviceTruck
        var anchors: [CGPoint] = []
        func parkedFootprint(_ p: CGPoint) -> CGRect {
            CityVoxelVehicles.footprint(center: p, heading: queueHeading, style: largest)
        }
        func clear(_ rect: CGRect) -> Bool {
            !obstacles.contains { $0.intersects(rect) }
                && !intersections.contains { $0.intersects(rect: rect) }
                && pavementCovers(rect, pavement)
        }
        func consider(_ point: CGPoint) {
            let footprint = parkedFootprint(point)
            guard !anchors.contains(where: { parkedFootprint($0).insetBy(dx: -0.08, dy: -0.12).intersects(footprint) }),
                  clear(footprint)
            else { return }
            // The shoulder and its entire merge corridor must be paved.
            guard clear(footprint.union(parkedFootprint(merge))) else { return }
            anchors.append(point)
        }

        let usable = queueHead.y - (CityBridge.deck.minY + largest.length / 2)
        for anchor in queueAnchors(count: 1 + Int(floor(usable / queueTailPitch))) { consider(anchor) }
        return anchors
    }

    /// Test full coverage, including a car straddling two adjoining road
    /// rectangles. Looking only at the center or corners permits gaps.
    private static func pavementCovers(_ rect: CGRect, _ pavement: [CGRect]) -> Bool {
        if pavement.contains(where: { $0.contains(rect) }) { return true }
        let clips = pavement.compactMap { road -> CGRect? in
            let clip = road.intersection(rect)
            return clip.isEmpty ? nil : clip
        }
        guard clips.count > 1 else { return false }
        let edges = Set(clips.flatMap { [$0.minX, $0.maxX] }).sorted()
        guard edges.first == rect.minX, edges.last == rect.maxX else { return false }
        let vertical = clips.sorted { $0.minY < $1.minY }
        for (left, right) in zip(edges, edges.dropFirst()) {
            var top = rect.minY
            for clip in vertical where clip.minX <= left && clip.maxX >= right {
                if clip.minY > top { break }
                top = max(top, clip.maxY)
                if top >= rect.maxY { break }
            }
            if top < rect.maxY { return false }
        }
        return true
    }

    struct FerryDock: Sendable {
        /// Lateral distance from the bank line to the moored ferry's center.
        /// It clears the 2-unit voxel shore bevel plus the timber landing stage.
        static let mooringInset: CGFloat = 4.0

        let station: CGFloat
        let side: CGFloat
        let shoreline: CGFloat

        var anchor: CGPoint {
            let point = CityScape.riverPoint(station, lateral: side * (shoreline + 0.15))
            return CGPoint(x: point.x, y: point.y)
        }

        var mooring: CGPoint {
            let point = CityScape.riverPoint(station, lateral: side * (shoreline - Self.mooringInset))
            return CGPoint(x: point.x, y: point.y)
        }
    }

    // The approach lies upstream of the bridge and clear of the island lens.
    static let ferryDock = FerryDock(station: 0.28, side: 1, shoreline: CityScape.riverHalfWidth(0.28))
    static let ferryDockPause: TimeInterval = 3.5

    enum PortCall: Equatable, Sendable {
        case crossing
        case docked(remaining: TimeInterval)
        case diverted
    }

    private static let ferryLower: CGFloat = 0.06
    private static let ferryUpper: CGFloat = 0.94

    static func ferry(date: Date, reduceMotion: Bool, speedMultiplier: Double = 1) -> CityVehicle {
        let travel = 20 / max(0.1, speedMultiplier)
        return ferry(phase: reduceMotion ? 0 : date.timeIntervalSinceReferenceDate, travel: travel)
    }

    /// Retime travel only. Polls that change the load must neither jump the
    /// ferry to a new point nor truncate an in-progress mooring pause.
    mutating func sampleFerry(date: Date, reduceMotion: Bool, speedMultiplier: Double) -> CityVehicle {
        let travel = 20 / max(0.1, speedMultiplier)
        guard let clock = ferryClock else {
            let phase = Self.ferryPhase(date.timeIntervalSinceReferenceDate, travel: travel)
            ferryClock = (date, phase, travel)
            return Self.ferry(phase: reduceMotion ? 0 : phase, travel: travel)
        }
        let elapsed = Self.ferryPhase(clock.phase + date.timeIntervalSince(clock.date), travel: clock.travel)
        guard travel != clock.travel else { return Self.ferry(phase: reduceMotion ? 0 : elapsed, travel: travel) }

        let oldLeg = clock.travel + Self.ferryDockPause
        let returning = elapsed >= oldLeg
        let withinLeg = returning ? elapsed - oldLeg : elapsed
        let toDock = Self.ferryApproachFraction(from: returning ? Self.ferryUpper : Self.ferryLower) * clock.travel
        let dwell = min(Self.ferryDockPause, max(0, withinLeg - toDock))
        let phase = (withinLeg - dwell) * travel / clock.travel + dwell
            + (returning ? travel + Self.ferryDockPause : 0)
        ferryClock = (date, phase, travel)
        return Self.ferry(phase: reduceMotion ? 0 : phase, travel: travel)
    }

    private static func ferryPhase(_ t: TimeInterval, travel: TimeInterval) -> TimeInterval {
        CityWorldDirector.positiveRemainder(t, 2 * (travel + ferryDockPause))
    }

    private static func ferryApproachFraction(from: CGFloat) -> Double {
        Double(abs(ferryDock.station - from) / (ferryUpper - ferryLower))
    }

    private static func ferry(phase elapsedTotal: TimeInterval, travel: TimeInterval) -> CityVehicle {
        let dock = ferryDock.station
        let leg = travel + ferryDockPause
        let phase = ferryPhase(elapsedTotal, travel: travel)
        let forward = phase < leg
        let elapsed = forward ? phase : phase - leg
        let from = forward ? ferryLower : ferryUpper
        let to = forward ? ferryUpper : ferryLower
        let approachTime = travel * ferryApproachFraction(from: from)
        let station: CGFloat
        let docked: Bool
        if elapsed < approachTime {
            station = from + (dock - from) * ease(CGFloat(elapsed / approachTime))
            docked = false
        } else if elapsed < approachTime + ferryDockPause {
            station = dock
            docked = true
        } else {
            let run = (elapsed - approachTime - ferryDockPause) / (travel - approachTime)
            station = dock + (to - dock) * ease(CGFloat(run))
            docked = false
        }
        let direction: CGFloat = forward ? 1 : -1
        let point = ferryPath(station)
        let ahead = ferryPath(station + 0.016 * direction)
        let behind = ferryPath(station - 0.016 * direction)
        return CityVehicle(id: "river-ferry", x: point.x, y: point.y,
                           kind: .ferry(ahead: ahead, behind: behind, station: station),
                           reasonText: docked ? "Moored at the dock" : "Crossing the river",
                           portCall: docked ? .docked(remaining: approachTime + ferryDockPause - elapsed) : .crossing)
    }

    static func divertFerry(_ ferry: CityVehicle, around avoidance: CityRiverAvoidance?) -> CityVehicle {
        guard let avoidance, !ferry.isDocked,
              case let .ferry(ahead, behind, station) = ferry.kind else { return ferry }
        let center = avoidance.position(ferry.worldPosition, bankClearance: FerryDock.mooringInset)
        guard center != ferry.worldPosition else { return ferry }
        return CityVehicle(id: ferry.id, x: center.x, y: center.y,
                           kind: .ferry(ahead: avoidance.position(ahead, bankClearance: FerryDock.mooringInset),
                                        behind: avoidance.position(behind, bankClearance: FerryDock.mooringInset),
                                        station: station),
                           reasonText: "Steering clear of the lagoon", portCall: .diverted)
    }

    /// Near the dock the route holds the mooring inset from the local bank,
    /// so the hull never cuts into the shore bevel as the river narrows.
    static func ferryPath(_ station: CGFloat) -> CGPoint {
        let dock = ferryDock
        if station == dock.station { return dock.mooring }
        let blend = ease(1 - abs(station - dock.station) / 0.11)
        let inset = CityScape.riverHalfWidth(station) - FerryDock.mooringInset
        let p = CityScape.riverPoint(station, lateral: dock.side * inset * blend)
        return CGPoint(x: p.x, y: p.y)
    }

    /// Route geometry and deterministic driving parameters are prepared at
    /// world build time, not reconstructed from strings on every clock tick.
    struct AmbientTraffic: Sendable {
        private struct Driver: Sendable {
            let id: String
            let routeIndex: Int
            let speed: Double
            let start: Double
            let forward: Bool
            let brightness: Double
        }

        let routes: [CityRoadNetwork.DrivingPath]
        private let lanes: [(inbound: CityMobilityGraph.Path, outbound: CityMobilityGraph.Path)]
        private let drivers: [Driver]
        let signature: Int
        static let maximumDrivers = 40

        /// Routes whose first point equals their last are closed loops and
        /// wrap seamlessly. Cars are dealt round-robin, one per route per
        /// pass in a hashed order, so any rendered prefix spreads across the
        /// whole network instead of crowding the first routes.
        init(routes: [[(CGFloat, CGFloat)]], network: CityRoadNetwork) {
            self.routes = routes.map { network.drivingPath($0.map { CGPoint(x: $0.0, y: $0.1) }) }
            lanes = self.routes.map { (.init($0.inbound, loops: true), .init($0.outbound, loops: true)) }
            let counts = self.routes.map { $0.length > 0 ? min(3, max(1, Int($0.length / 50))) : 0 }
            var drivers: [Driver] = []
            drivers.reserveCapacity(Self.maximumDrivers)
            for carIndex in 0..<(counts.max() ?? 0) {
                let pass = self.routes.indices
                    .filter { counts[$0] > carIndex }
                    .sorted {
                        let lhs = CityWorldDirector.unitSeed("far-traffic-order:\(carIndex):\($0)")
                        let rhs = CityWorldDirector.unitSeed("far-traffic-order:\(carIndex):\($1)")
                        return lhs != rhs ? lhs < rhs : $0 < $1
                    }
                for routeIndex in pass where drivers.count < Self.maximumDrivers {
                    let length = self.routes[routeIndex].length
                    let prefix = "far-traffic:\(routeIndex):\(carIndex)"
                    drivers.append(Driver(
                        id: "far-traffic-\(drivers.count)", routeIndex: routeIndex,
                        speed: 2.2 + CityWorldDirector.unitSeed("\(prefix):speed") * 2,
                        start: CityWorldDirector.unitSeed("\(prefix):start") * Double(length),
                        forward: CityWorldDirector.unitSeed("\(prefix):direction") >= 0.5,
                        brightness: 0.4 + CityWorldDirector.unitSeed("\(prefix):brightness") * 0.6
                    ))
                }
            }
            self.drivers = drivers
            var hash = drivers.count &* 1_000_003 &+ self.routes.count
            for route in self.routes {
                for segment in route.inbound.segments {
                    hash = hash &* 31 &+ Int((segment.startX * 1000).rounded())
                    hash = hash &* 31 &+ Int((segment.startY * 1000).rounded())
                    hash = hash &* 31 &+ Int((segment.length * 1000).rounded())
                }
            }
            signature = hash
        }

        func lanePosition(routeIndex: Int, distance: CGFloat, forward: Bool) -> CGPoint {
            let route = routes[routeIndex]
            let lane = forward ? lanes[routeIndex].inbound : lanes[routeIndex].outbound
            return lane.position(at: station(distance, routeLength: route.length, on: lane, forward: forward))
        }

        /// Free-flow sample of the same directed edge cursors used in town.
        func sample(at date: Date, reduceMotion: Bool, count: Int = .max) -> [CityVehicle] {
            drivers.indices.prefix(count).map { vehicle($0, agent: agent($0, at: date, reduceMotion: reduceMotion)) }
        }

        var driverCount: Int { drivers.count }

        func driverIndices(permittedBy graph: CityMobilityGraph) -> [Int] {
            let allowed = routes.map(graph.permits)
            return drivers.indices.filter { allowed[drivers[$0].routeIndex] }
        }

        private func station(_ distance: CGFloat, routeLength: CGFloat, on path: CityMobilityGraph.Path, forward: Bool) -> CGFloat {
            guard routeLength > 0 else { return 0 }
            let fraction = distance / routeLength
            return (forward ? fraction : 1 - fraction) * path.length
        }

        func distance(of index: Int, at seconds: Double) -> Double {
            let driver = drivers[index]
            return CityWorldDirector.positiveRemainder(
                driver.start + (driver.forward ? driver.speed * seconds : -driver.speed * seconds),
                Double(routes[driver.routeIndex].length)
            )
        }

        func agent(_ index: Int, at date: Date, reduceMotion: Bool) -> VehicleAgent {
            let descriptor = drivers[index]
            let route = routes[descriptor.routeIndex]
            let lane = lanes[descriptor.routeIndex]
            let path = descriptor.forward ? lane.inbound : lane.outbound
            let speed = CGFloat(descriptor.speed)
            var car = VehicleAgent(id: descriptor.id, path: path, style: CityVehicle.roadStyle(forHash: cityStableByteHash(descriptor.id)),
                                   cruise: speed, start: date, v: speed)
            let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            car.advance(station(CGFloat(distance(of: index, at: seconds)), routeLength: route.length, on: path, forward: descriptor.forward))
            return car
        }

        func vehicle(_ index: Int, agent: VehicleAgent) -> CityVehicle {
            let driver = drivers[index]
            return CityVehicle(id: driver.id, x: agent.position.x, y: agent.position.y,
                               kind: .ambient(direction: agent.heading, forward: driver.forward, brightness: driver.brightness),
                               braking: agent.memory.braking)
        }

    }

    private static func ease(_ fraction: CGFloat) -> CGFloat {
        let t = max(0, min(1, fraction))
        return t * t * (3 - 2 * t)
    }
}

/// Small painted metal vehicles, built nose-first along +X. Keep the geometry
/// and emitter sockets in the same texel space so lights follow the actual turn.
enum CityVoxelVehicles {
    private static let texelsPerWorldUnit = CityScale.groundTexelsPerWorldUnit
    /// The voxel ferry's bow lantern as a world light.
    static func ferryLantern(for ferry: CityVehicle, night: Double) -> CityPixelLight? {
        guard night > 0.25 else { return nil }
        let unit = Float(texelsPerWorldUnit)
        let p = CityVoxelWatercraft.ferryLanternPoint(ferry)
        return CityPixelLight(position: SIMD3(Float(p.x), Float(p.y), Float(p.z)) * unit,
                              color: CityVoxelWatercraft.ferryLanternColor, radius: 4.2 * unit, intensity: 1.25)
    }
    private static let undercarriage: UInt32 = 0x303139
    private static let rubber: UInt32 = 0x25272d
    private static let chrome: UInt32 = 0x97a0a3
    private static let glass: UInt32 = 0x41616d
    private static let brass: UInt32 = 0xcbb477
    private static let headlight: UInt32 = 0xffe6af
    private static let taillight: UInt32 = 0xff3028
    private static let amberLight: UInt32 = 0xffad47

    private static let townCoats: [UInt32] = [
        0x508b8c, 0xb85e51, 0xc49b4f, 0xd4ccba, 0x65799e, 0x6a8262,
    ]

    private struct Profile {
        let style: CityScale.Vehicle

        // The published envelopes include the two-texel overhang of the
        // bumper plates and the outermost wheel hubs/mirrors on each side.
        var halfLength: Int { style.lengthTexels / 2 - 2 }
        var halfWidth: Int { style.widthTexels / 2 - 2 }
        var tireRadius: Int { style.wheelDiameterTexels / 2 }
        var axle: Int { (style.lengthTexels * 8 + 12) / 25 }
        var lampY: Int { halfWidth - 4 }
        var lampZ: Int { tireRadius + 6 }
    }

    fileprivate struct LampState: OptionSet {
        let rawValue: UInt8
        static let running = Self(rawValue: 1)
        static let hazard = Self(rawValue: 2)
        static let brake = Self(rawValue: 4)
    }

    struct Appearance {
        fileprivate let style: CityScale.Vehicle
        fileprivate let paint: UInt32
        fileprivate let lamps: LampState
        fileprivate let packing: Bool

        var cacheKey: String { "road-vehicle.\(style.rawValue).\(paint).\(lamps.rawValue)\(packing ? ".cargo" : "")" }

        func build() -> CityVoxelStack {
            let profile = Profile(style: style)
            var stack = CityVoxelStack()
            CityVoxelVehicles.wheelsAndChassis(&stack, profile: profile, paint: paint)
            switch style {
            case .sedan, .taxi:
                CityVoxelVehicles.sedan(&stack, paint: paint, profile: profile, lamps: lamps)
            case .van:
                CityVoxelVehicles.van(&stack, paint: paint, profile: profile)
            case .serviceTruck:
                CityVoxelVehicles.serviceTruck(&stack, paint: paint, profile: profile, lamps: lamps, packing: packing)
            }
            CityVoxelVehicles.lampsAndBumpers(&stack, profile: profile, lamps: lamps)
            return stack
        }
    }

    private static let brakeLight: UInt32 = 0xff1a14

    static func appearance(for car: CityVehicle, headlightsOn: Bool = false, hazardOn: Bool = false,
                           braking: Bool = false) -> Appearance {
        let hash = car.roadStyleHash
        let style = CityVehicle.roadStyle(forHash: hash)
        let paint: UInt32
        var packing = false
        switch car.kind {
        case let .commute(color), let .queued(color):
            paint = coat(CityParkingGeometry.commuterPaint(color, seed: hash))
        case let .service(loading):
            packing = loading
            paint = loading ? 0xc8aa63 : 0x829b6b
        case .ambient: paint = townCoats[(hash / 10) % townCoats.count]
        case .ferry: preconditionFailure("The ferry is not a road vehicle")
        }
        var lamps: LampState = []
        if car.canRunLights {
            if headlightsOn { lamps.insert(.running) }
            if hazardOn { lamps.insert(.hazard) }
            if braking { lamps.insert(.brake) }
        }
        let body = style == .taxi ? mix(0xdca746, paint, 0.16) : paint
        return Appearance(style: style, paint: body, lamps: lamps, packing: packing)
    }

    static func hazardIsOn(at date: Date, reduceMotion: Bool, index: Int) -> Bool {
        if reduceMotion { return true }
        let seconds = date.timeIntervalSinceReferenceDate + Double(index) * 0.17
        return CityWorldDirector.positiveRemainder(seconds, 0.7) < 0.32
    }

    /// Visitors receive world-space positions and world-unit radii. The frame
    /// light grid does the conversion to anchor-relative texels for shading.
    static func forEachLight(
        for car: CityVehicle, headlightsOn: Bool, hazardOn: Bool = false,
        _ visit: (SIMD3<Float>, UInt32, Float, Float, Int?) -> Void
    ) {
        guard car.canRunLights, headlightsOn || hazardOn || car.braking else { return }
        let style = car.roadStyle
        let profile = Profile(style: style)
        let center = car.voxelCenter
        let heading = car.voxelHeading
        let direction = heading.direction
        let dx = Float(direction.dx), dy = Float(direction.dy)
        let x = Float(center.x), y = Float(center.y)
        let scale = Float(texelsPerWorldUnit)
        let ambientStrength: Float
        if case let .ambient(_, _, brightness) = car.kind {
            ambientStrength = 0.55 + 0.45 * Float(brightness)
        } else {
            ambientStrength = 1
        }
        let surface = Float(car.surfaceZ)
        func socket(_ f: Float, _ z: Float, _ color: UInt32, _ radius: Float, _ strength: Float, beam: Int? = nil) {
            visit(SIMD3(x + f * dx / scale, y + f * dy / scale, z / scale + surface),
                  color, radius, strength * ambientStrength, beam)
        }
        let front = Float(profile.halfLength) + 0.5
        let height = Float(profile.lampZ) + 1.5
        if headlightsOn {
            socket(front, height, 0xffce83, 4.2, 1.42, beam: heading.angle)
        }
        if headlightsOn || car.braking {
            socket(-front - 1, height, car.braking ? brakeLight : taillight,
                   car.braking ? 1.05 : 0.75, car.braking ? 0.58 : 0.34, beam: (heading.angle + 8) & 15)
        }
        if headlightsOn {
            if style == .serviceTruck {
                socket(Float(profile.axle - 11), Float(style.heightTexels - 1), amberLight, 0.52, 0.38)
            } else if style == .taxi {
                socket(-2, Float(style.heightTexels - 2), headlight, 0.42, 0.28)
            }
        }
        if hazardOn {
            socket(front, height, amberLight, 0.90, 0.75)
            socket(-front, height, amberLight, 0.90, 0.75)
        }
    }

    static func footprint(center: CGPoint, heading: CGVector, style: CityScale.Vehicle) -> CGRect {
        let dx = abs(heading.dx), dy = abs(heading.dy)
        let width = dx * style.length + dy * style.width, depth = dy * style.length + dx * style.width
        return CGRect(x: center.x - width / 2, y: center.y - depth / 2, width: width, height: depth)
    }

    static func depthBox(for car: CityVehicle) -> CityWorldBox {
        let style = car.roadStyle
        let footprint = car.groundFootprint
        return CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height,
                            z0: car.surfaceZ, z1: car.surfaceZ + style.height)
    }

    static func projectedBounds(for car: CityVehicle) -> CGRect {
        let style = car.roadStyle
        let direction = car.voxelHeading.direction
        let center = car.voxelCenter
        let anchor = IsoProjection.project(center.x, center.y, car.surfaceZ)
        let slope = abs(direction.dx + direction.dy), rise = abs(direction.dx - direction.dy)
        let x = (rise * style.length + slope * style.width) * IsoProjection.s / 2
        let y = (slope * style.length + rise * style.width) * IsoProjection.fy / 2
        let h = style.height * IsoProjection.fz
        let pixel = IsoProjection.s / texelsPerWorldUnit
        return CGRect(x: anchor.x - x, y: anchor.y - y - h, width: x * 2, height: y * 2 + h)
            .insetBy(dx: -pixel, dy: -pixel)
    }

    private static func coat(_ token: RGB) -> UInt32 {
        let color = UInt32(token.r.rounded()) << 16 | UInt32(token.g.rounded()) << 8 | UInt32(token.b.rounded())
        return mix(color, 0x827d73, 0.37)
    }

    private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: Int) -> UInt32 {
            let start = Double((a >> shift) & 0xff), end = Double((b >> shift) & 0xff)
            return UInt32((start + (end - start) * t).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    /// Horizontal beveled panel. The inset noses and successive tiers give the
    /// hood and roof distinct silhouettes without leaving a grid of brick seams.
    private static func shell(
        _ stack: inout CityVoxelStack, x0: Int, x1: Int, halfWidth: Int, z: Int, h: Int, bevel: Int, paint: UInt32
    ) {
        stack.box(x0 + bevel, -halfWidth, z, x1 - x0 - bevel * 2, halfWidth * 2, h, paint, material: .metal)
        stack.box(x0, -halfWidth + bevel, z, bevel, (halfWidth - bevel) * 2, h, paint, material: .metal)
        stack.box(x1 - bevel, -halfWidth + bevel, z, bevel, (halfWidth - bevel) * 2, h, paint, material: .metal)
    }

    private static func wheelsAndChassis(_ stack: inout CityVoxelStack, profile: Profile, paint: UInt32) {
        let end = profile.halfLength, width = profile.halfWidth, axle = profile.axle, radius = profile.tireRadius
        let tread = mix(rubber, 0x686571, 0.23)
        // A shallow center pan instead of a full-width skirt leaves all four
        // wheel wells open under the fender line.
        stack.box(-end + 3, -width + 4, radius - 2, (end - 3) * 2, (width - 4) * 2, 6, undercarriage, material: .metal)
        for side in 0..<2 {
            let sign = side == 0 ? -1 : 1
            let runnerY = side == 0 ? -width : width - 2
            let between = axle - radius
            stack.box(-between, runnerY, radius + 1, between * 2, 2, 3, mix(paint, undercarriage, 0.43), material: .metal)
            let outerY = (width + 1) * sign
            for ax in 0..<2 {
                let centerX = ax == 0 ? -axle : axle
                let wheelY = side == 0 ? outerY : outerY - 4
                let hubY = side == 0 ? outerY - 1 : outerY
                disk(&stack, x: centerX, y: wheelY, z: radius, radius: radius, width: 4, coat: rubber)
                disk(&stack, x: centerX, y: hubY, z: radius, radius: radius - 1, width: 1, coat: tread)
                // The small cross-shaped alloy plate picks out the hub.
                stack.box(centerX - 2, hubY, radius - 1, 4, 1, 2, chrome, material: .metal)
                stack.box(centerX - 1, hubY, radius - 2, 2, 1, 4, chrome, material: .metal)
            }
        }
        shell(&stack, x0: -end, x1: end, halfWidth: width, z: radius * 2 - 1, h: 4, bevel: 2, paint: paint)
        shell(&stack, x0: -end + 1, x1: end - 1, halfWidth: width, z: radius * 2 + 3, h: 2, bevel: 2,
              paint: mix(paint, 0xf2dfbc, 0.18))
    }

    private static func disk(
        _ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, radius: Int, width: Int, coat: UInt32
    ) {
        func span(_ row: Int) -> Int {
            let dy = Double(row) + 0.5
            return Int((sqrt(Double(radius * radius) - dy * dy) + 0.5).rounded(.down))
        }
        var first = -radius
        var half = span(first)
        for row in (-radius + 1)...radius {
            let next = row == radius ? 0 : span(row)
            guard next != half else { continue }
            stack.box(x - half, y, z + first, half * 2, width, row - first, coat, ao: 21)
            first = row
            half = next
        }
    }

    /// Narrow stepped panes with dark edges, a side divider and a raked
    /// windscreen; only the glass front/rear panels use tilted normals.
    private static func cab(
        _ stack: inout CityVoxelStack, rear: Int, front: Int, base: Int, steps: Int,
        halfWidth: Int, paint: UInt32, rearRake: Bool, pillars: Bool
    ) {
        let shadowGlass = mix(glass, 0x202e3c, 0.30)
        let windshield = mix(glass, 0xa1bab9, 0.18)
        let roofPaint = mix(paint, 0xf6e2b7, 0.21)
        let frame = mix(paint, undercarriage, 0.46)
        for step in 0..<steps {
            let x0 = rear + (rearRake ? step : 0)
            let x1 = front - step * 2
            let z = base + step * 2
            let w = halfWidth - (step == steps - 1 ? 1 : 0)
            let mullion = (x0 + x1) / 2
            stack.box(x0 + 1, -w + 1, z, x1 - x0 - 2, (w - 1) * 2, 2, shadowGlass, material: .glass)
            stack.box(x0, -w + 1, z, 1, (w - 1) * 2, 2, rearRake ? shadowGlass : frame, material: rearRake ? .glass : .metal,
                      normal: rearRake ? SIMD3<Float>(-0.86, 0, 0.51) : nil)
            stack.box(x1 - 1, -w + 1, z, 1, (w - 1) * 2, 2, windshield, material: .glass, normal: SIMD3<Float>(0.71, 0, 0.71))
            for side in 0..<2 {
                let y = side == 0 ? -w : w - 1
                let shade = side == 0 ? shadowGlass : glass
                stack.box(x0, y, z, 1, 1, 2, frame, material: .metal)
                stack.box(x1 - 1, y, z, 1, 1, 2, frame, material: .metal)
                if pillars {
                    stack.box(x0 + 1, y, z, mullion - x0 - 1, 1, 2, shade, material: .glass)
                    stack.box(mullion, y, z, 1, 1, 2, frame, material: .metal)
                    stack.box(mullion + 1, y, z, x1 - mullion - 2, 1, 2, shade, material: .glass)
                } else {
                    stack.box(x0 + 1, y, z, x1 - x0 - 2, 1, 2, shade, material: .glass)
                }
            }
            if step == steps - 1 {
                // A short off-center reflection, with the lower edge left dark.
                stack.box(x1, -w + 2, z + 1, 1, 3, 1, 0x94b2b3, material: .glass, normal: SIMD3<Float>(0.71, 0, 0.71))
                shell(&stack, x0: x0, x1: x1, halfWidth: w, z: z + 2, h: 1, bevel: 1, paint: roofPaint)
                stack.box(x0 + 2, -w + 1, z + 3, x1 - x0 - 4, (w - 1) * 2, 1,
                          mix(roofPaint, 0xf3e3bf, 0.13), material: .metal)
            }
        }
        for side in 0..<2 {
            let y = side == 0 ? -halfWidth - 3 : halfWidth + 1
            stack.box(front - 4, y, base + 1, 3, 2, 2, frame, material: .metal)
            stack.box(front - 4, y, base + 2, 2, 2, 1, chrome, material: .metal)
            stack.box(front - 4, side == 0 ? -halfWidth - 1 : halfWidth, base + 1,
                      1, 1, 1, frame, material: .metal)
        }
    }

    private static func sedan(_ stack: inout CityVoxelStack, paint: UInt32, profile: Profile, lamps: LampState) {
        let taxi = profile.style == .taxi
        let roofZ = profile.style.heightTexels - (taxi ? 4 : 0)
        let highlight = mix(paint, 0xe9d5b9, 0.26)
        let end = profile.halfLength, flank = profile.halfWidth
        shell(&stack, x0: 1 - end, x1: -14, halfWidth: flank - 1, z: 14, h: 2, bevel: 2, paint: highlight)
        shell(&stack, x0: 12, x1: end - 2, halfWidth: flank - 1, z: 14, h: 2, bevel: 2, paint: highlight)
        stack.box(16, -5, 16, end - 22, 10, 1, mix(highlight, paint, 0.38), material: .metal)
        cab(&stack, rear: -21, front: 20, base: roofZ - 8, steps: 3, halfWidth: flank - 3,
            paint: paint, rearRake: true, pillars: true)
        for side in 0..<2 {
            let y = side == 0 ? -flank - 1 : flank
            let seam = mix(paint, undercarriage, 0.40)
            stack.box(-2, y, 11, 1, 1, 3, seam, material: .metal)
            stack.box(-13, y, 13, 3, 1, 1, brass, material: .metal)
            stack.box(4, y, 13, 3, 1, 1, brass, material: .metal)
            if taxi {
                for x in stride(from: 4 - end, through: end - 6, by: 4) {
                    stack.box(x, y, 11, 2, 1, 1, undercarriage, material: .metal)
                    stack.box(x + 2, y, 12, 2, 1, 1, undercarriage, material: .metal)
                }
            }
        }
        if taxi {
            stack.box(-7, -3, roofZ, 10, 6, 1, undercarriage, material: .metal)
            stack.box(-6, -2, roofZ + 1, 8, 4, 2, 0xf1d692, material: .glass, emission: lamps.contains(.running) ? 160 : 0)
            stack.box(-5, -1, roofZ + 3, 6, 2, 1, 0xffeac2, material: .metal)
        }
    }

    private static func van(_ stack: inout CityVoxelStack, paint: UInt32, profile: Profile) {
        let roofZ = profile.style.heightTexels
        let end = profile.halfLength, rear = -end, flank = profile.halfWidth
        let warmPanel = mix(paint, 0xece2c8, 0.72)
        let darker = mix(paint, 0x34343c, 0.40)
        shell(&stack, x0: rear, x1: 6, halfWidth: flank, z: 14, h: 5, bevel: 2, paint: paint)
        shell(&stack, x0: rear, x1: 6, halfWidth: flank, z: 19, h: roofZ - 22, bevel: 2, paint: warmPanel)
        shell(&stack, x0: rear + 1, x1: 7, halfWidth: flank - 1, z: roofZ - 3, h: 2, bevel: 2,
              paint: mix(warmPanel, 0xf5efd9, 0.45))
        stack.box(rear + 3, 6 - flank, roofZ - 1, 1 - rear, 2 * (flank - 6), 1, warmPanel, material: .metal)
        shell(&stack, x0: 5, x1: end - 2, halfWidth: flank - 1, z: 14, h: 3, bevel: 2, paint: paint)
        cab(&stack, rear: 5, front: end - 5, base: 17, steps: 4, halfWidth: flank - 2,
            paint: paint, rearRake: false, pillars: false)
        for side in 0..<2 {
            let y = side == 0 ? -flank - 1 : flank
            // Sliding-door track and the courier's painted stripe.
            stack.box(rear + 4, y, 17, end, 1, 1, darker, material: .metal)
            stack.box(rear + 7, y, 19, end - 6, 1, 2, paint, material: .metal)
            stack.box(-6, y, 21, 1, 1, 6, mix(warmPanel, darker, 0.40), material: .metal)
            stack.box(-3, y, 22, 4, 1, 1, brass, material: .metal)
            stack.box(-19, y, 23, 6, 1, 2, mix(warmPanel, paint, 0.68), material: .metal)
        }
        stack.box(rear - 1, -9, 20, 1, 18, 7, mix(warmPanel, paint, 0.20), material: .metal)
        stack.box(rear - 2, -1, 20, 1, 1, 7, darker, material: .metal)
        stack.box(rear - 2, -5, 22, 1, 3, 1, brass, material: .metal)
    }

    private static func serviceTruck(_ stack: inout CityVoxelStack, paint: UInt32, profile: Profile,
                                     lamps: LampState, packing: Bool) {
        let roofZ = profile.style.heightTexels - 2
        let sage = mix(paint, 0x62715b, 0.45)
        let wood: UInt32 = 0x9f7652
        let cap: UInt32 = 0xceba8c
        let end = profile.halfLength, flank = profile.halfWidth
        let beacon = profile.axle - 11
        shell(&stack, x0: 1, x1: end - 2, halfWidth: flank, z: 16, h: 3, bevel: 2, paint: sage)
        cab(&stack, rear: 2, front: end - 9, base: roofZ - 10, steps: 4, halfWidth: flank - 2,
            paint: sage, rearRake: false, pillars: false)
        stack.box(beacon - 5, -4, roofZ, 10, 8, 1, undercarriage, material: .metal)
        stack.box(beacon - 4, -3, roofZ + 1, 8, 6, 1, amberLight, material: .glass, emission: lamps.contains(.running) ? 202 : 0)
        let rear = 2 - end, rail = flank - 3
        stack.box(rear, -rail - 2, 15, 1 - rear, 2 * (rail + 2), 2, undercarriage, material: .metal)
        // Open utility bed with laid boards, rails and a strapped toolbox.
        for plank in 0..<4 {
            stack.box(rear + 1, -rail + 6 * plank, 17, -rear - 1, 5, 1, wood, material: .wood)
        }
        stack.box(rear + 1, -rail, 18, -rear - 3, 2, 3, wood, material: .wood)
        stack.box(rear + 1, rail - 2, 18, -rear - 3, 2, 3, wood, material: .wood)
        stack.box(rear, -rail, 18, 2, 2 * rail, 4, sage, material: .metal)
        stack.box(-2, -rail, 18, 2, 2 * rail, 5, sage, material: .metal)
        if packing {
            CityVoxelProps.packedCrate(&stack, x: rear + 5, y: -7, z: 18, size: 12)
            CityVoxelProps.packedCrate(&stack, x: -13, y: 1, z: 18, size: 8)
        } else {
            stack.box(-16, -7, 18, 13, 14, 4, mix(sage, undercarriage, 0.22), material: .metal)
            stack.box(-17, -7, 22, 14, 14, 1, cap, material: .metal)
            stack.box(-14, -8, 19, 2, 1, 3, brass, material: .metal)
            stack.box(rear + 12, 0, 18, 8, 6, 4, undercarriage, material: .metal)
            stack.box(rear + 13, 1, 22, 6, 4, 1, wood, material: .wood)
        }
        for side in 0..<2 {
            let y = side == 0 ? -rail - 1 : rail - 1
            stack.box(rear, y, 17, 2, 2, 5, undercarriage, material: .metal)
            stack.box(rear / 2, y, 17, 2, 2, 5, undercarriage, material: .metal)
            stack.box(-2, y, 17, 2, 2, 5, undercarriage, material: .metal)
            let doorY = side == 0 ? -flank - 1 : flank
            stack.box(7, doorY, 17, end - 15, 1, 2, cap, material: .metal)
            stack.box(8, doorY, 19, 3, 1, 1, brass, material: .metal)
        }
        for y in stride(from: -rail + 1, to: rail, by: 4) {
            stack.box(rear - 1, y, 18, 1, 2, 2, cap, material: .metal)
        }
    }

    private static func lampsAndBumpers(_ stack: inout CityVoxelStack, profile: Profile, lamps: LampState) {
        let end = profile.halfLength, width = profile.halfWidth, y = profile.lampY
        let running = lamps.contains(.running), hazard = lamps.contains(.hazard), brake = lamps.contains(.brake)
        for face in 0..<2 {
            let front = face == 0
            let x = front ? end : -end - 1
            let z = profile.lampZ
            let lens = front ? headlight : (brake ? brakeLight : taillight)
            // Brake lenses burn by day too; tails glow only with the headlights.
            let lit = front ? running : running || brake
            let trim: UInt32 = front ? 0xb8b4a2 : 0x9e685f
            stack.box(x, -width + 2, z - 4, 1, (width - 2) * 2, 2, chrome, material: .metal)
            stack.box(x, -4, z, 1, 8, 2, undercarriage, material: .metal)
            stack.box(x + (front ? 1 : -1), -2, z - 3, 1, 4, 1, 0xc9c4ad, material: .metal)
            for side in 0..<2 {
                let lampY = side == 0 ? -y - 2 : y - 2
                let markerY = side == 0 ? -width : width - 2
                stack.box(x, lampY, z, 1, 4, 3, lit ? lens : trim, material: .glass,
                          emission: lit ? (front || brake ? 255 : 220) : 0)
                stack.box(x, markerY, z, 1, 2, 1, hazard ? amberLight : 0xb98347, material: .glass,
                          emission: hazard ? 235 : 0)
            }
        }
    }
}

extension CityRenderer {
    func enqueueCommuteCars(queue: inout CityLiveQueue, plan: CityRenderPlan, chasm: CGRect?,
                            frame: CityFrameState, sample: CityPalette.Sample, band: ZoomBand,
                            date: Date, hitSink: CitySceneHitSink?) {
        guard !frame.vehicles.commuteByPlotID.isEmpty else { return }
        let caster = shadowPainter(voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm))
        let cull = plan.visibleRect.insetBy(dx: -19, dy: -19)
        let headlightsOn = frame.policy.vehicleHeadlightsOn
        for plot in scape.sortedPlots {
            guard let cars = frame.vehicles.commuteByPlotID[plot.id] else { continue }
            for car in cars where cull.contains(IsoProjection.project(car.x, car.y, car.surfaceZ)) {
                guard chasm?.contains(car.worldPosition) != true else { continue }
                queue.shadows.add(on: car.surfaceZ > 0 ? CityBridgeArtwork.receiverID : nil) { ctx in
                    caster.drawVehicle(context: &ctx, car: car, sample: sample)
                }
                let box = vehicleDepthBox(car)
                let sort = IsoProjection.sortKey(x: car.x, y: car.y)
                let pickup = band != .province && car.kind == .service(packing: true)
                let hit = hitSink.map { _ in
                    CitySceneEntity(id: "car-\(car.id)", anchor: .init(x: car.x, y: car.y, z: car.surfaceZ),
                                    sortKey: sort, box: box, projectedVisualBounds: pickup ? nil : vehicleVisualBounds(car),
                                    hitTarget: .commuteCar(car.id))
                }
                queue.enqueue(pickup ? .init(sortKey: sort, box: box) : hit ?? .init(sortKey: sort, box: box)) { [self] context in
                    drawVehicle(context: &context, car: car, sample: sample, headlightsOn: headlightsOn,
                                hitSink: pickup ? hitSink : nil, hit: hit, locator: pickup && car.parked ? .pickup : nil)
                }
                if let progress = CityWorldSimulation.eventProgress(since: frame.carHonks[car.id],
                                                                     duration: CityWorldSimulation.carHonkDuration, at: date) {
                    enqueueHonk(queue: &queue, id: car.id, x: car.x, y: car.y, alongX: car.alongX, progress: progress, surfaceZ: car.surfaceZ)
                }
            }
        }
    }

    func ferryVisualBounds(for ferry: CityVehicle) -> CGRect {
        CityVoxelWatercraft.ferryBox(center: ferry.worldPosition, angle: CityVoxelWatercraft.ferryAngle(ferry))
            .projectedBounds.insetBy(dx: -1, dy: -1)
    }

    func drawFerryFX(context: inout GraphicsContext, lantern: CGPoint, horn: Date?, celebration: Double,
                     celebrationElapsed: TimeInterval?, date: Date, sample: CityPalette.Sample) {
        let whistle = CGPoint(x: lantern.x, y: lantern.y - 4)
        func toot(_ progress: Double, intensity: Double, offset: CGFloat = 0, in draw: inout GraphicsContext) {
            let t = reduceMotion ? 0.3 : progress
            let source = CGPoint(x: whistle.x + offset, y: whistle.y)
            draw.opacity *= intensity
            for i in 0..<4 {
                let lag = max(0, t - Double(i) * 0.07)
                let x = source.x + Double(i - 1) * lag * 6
                let y = source.y - lag * 21
                let spread = 1.3 + lag * 3
                var steam = Path()
                CityPixelGrid.detail.addDisc(&steam, at: CGPoint(x: x, y: y), rx: spread, ry: spread, fringe: true)
                draw.fill(steam, with: .color(Color.white.opacity((0.46 - Double(i) * 0.07) * (1 - t))))
            }
            CityWeatherFX.drawHornSpark(context: &draw, at: source, progress: t)
        }
        if let manual = CityWorldSimulation.eventProgress(since: horn, duration: 1.2, at: date) {
            var draw = context
            toot(manual, intensity: 1, in: &draw)
        } else if let age = celebrationElapsed, celebration > 0.12, (0..<1.25).contains(age) {
            if age < 0.8 {
                var draw = context
                toot(age / 0.8, intensity: celebration, in: &draw)
            }
            if age >= 0.55 {
                var draw = context
                toot((age - 0.55) / 0.7, intensity: celebration, offset: 2.5, in: &draw)
            }
        }
    }
}

import CoreGraphics
import Foundation

/// Ambient car count: quiet when the cluster is idle, bustling under load.
func ambientTrafficCount(runningJobs: [ClusterJob]) -> Int {
    runningJobs.isEmpty ? 0 : min(18, 4 + runningJobs.count * 2)
}

/// Sixteen physical yaw bins in world space; the vehicle model's nose is +X.
struct CityVehicleHeading: Equatable, Sendable {
    let angle: Int

    init(direction: CGVector) {
        angle = Int((atan2(direction.dy, direction.dx) * (8 / .pi)).rounded()) & 15
    }

    var direction: CGVector { Self.directions[angle] }

    private static let directions: [CGVector] = (0..<16).map { angle in
        switch angle {
        case 0: return CGVector(dx: 1, dy: 0)
        case 4: return CGVector(dx: 0, dy: 1)
        case 8: return CGVector(dx: -1, dy: 0)
        case 12: return CGVector(dx: 0, dy: -1)
        default:
            let radians = CGFloat(angle) * .pi / 8
            return CGVector(dx: cos(radians), dy: sin(radians))
        }
    }
}

/// One posed world vehicle, from a persistent commuter trip or authored traffic.
struct CityVehicle: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case curb(plotID: String, hash: Int)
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
    /// Real travel direction, independent of the legacy atlas's two poses.
    var voxelDirection: CGVector? = nil
    var parked: Bool = false
    var reasonText: String = ""
    var pendingJobID: String? = nil
    var isDocked: Bool = false
    var remainingDockTime: TimeInterval = 0
    var isDiverted: Bool = false

    var portCall: CityVehicleSystem.PortCall {
        if isDiverted { return .diverted }
        return isDocked ? .docked(remaining: remainingDockTime) : .crossing
    }
    /// Decelerating or held at a light, STOP bar, crosswalk or queue: the
    /// tail lamps glow brake-red.
    var braking: Bool = false

    var commuteStyleSeed: Int? = nil

    var worldPosition: CGPoint { CGPoint(x: x, y: y) }

    /// One design seed for the voxel body, atlas, fallback and occupancy.
    var roadStyleHash: Int {
        switch kind {
        case let .curb(_, hash): return hash & Int.max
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
        CityActorFootprints.roadVehicleBounds(center: worldPosition, heading: voxelHeading.direction, style: roadStyle)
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
        return CityBridge.deck.contains(worldPosition) ? CityBridge.deckZ : 0
    }

    /// Parking state, independent of the frame's light policy.
    var canRunLights: Bool {
        switch kind {
        case .curb, .ferry: return false
        case .commute, .service: return !parked
        case .queued, .ambient: return true
        }
    }
}

struct CityVehicleFrame: Sendable {
    let commuteByPlotID: [String: [CityVehicle]]
    let queue: [CityVehicle]
    let ambient: [CityVehicle]
    let ferry: CityVehicle
    let recentDropoffs: [CityVehicleSystem.Dropoff]
    let repairDeployments: [String: CGPoint]
}

/// Trip lifecycles follow scheduler observations, never the camera. Frame
/// sampling can omit distant vehicles without changing their state.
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
        let plotID: String
        let colorToken: RGB
        let parkingSlot: Int
        let arrivalText: String
        let parkedText: String
        let departureText: String
        var phase: Phase
        fileprivate var queueApproach: QueueApproach?
        fileprivate var leaveOnArrival = false
        fileprivate var dispatchedStyleSeed: Int?

        var styleSeed: Int { dispatchedStyleSeed ?? CityVehicle.commuteSeed(jobID: jobID, slot: parkingSlot) }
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
        let route: CityWorldDirector.RouteMetrics
        let to: CGPoint
        let start: Date

        func pose(at date: Date, reduceMotion: Bool) -> CityVehicle {
            let t = reduceMotion ? 1 : CityVehicleSystem.easedProgress(since: start, at: date, duration: 0.62)
            let position = route.sample(progress: t)
            return CityVehicle(id: id, x: position.x, y: position.y, alongX: false,
                               kind: .queued(color), voxelDirection: CityVehicleSystem.queueHeading,
                               reasonText: reasonText, pendingJobID: jobID, commuteStyleSeed: styleSeed)
        }
    }

    fileprivate struct QueueApproach: Equatable {
        let origin: CityVehicle
        let target: CGPoint
        let route: CityWorldDirector.RouteMetrics

        init(origin: CityVehicle, target: CGPoint) {
            self.origin = origin
            self.target = target
            route = CityVehicleSystem.queueRoute(from: origin.worldPosition, to: target)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.origin == rhs.origin && lhs.target == rhs.target
        }
    }

    private struct DropoffTicket {
        let plotID: String
        let jobID: String
        let carID: String
        let date: Date
    }

    struct Seat {
        let x: CGFloat
        let y: CGFloat
        let alongX: Bool
        let direction: CGVector
    }

    static let commuteDuration: TimeInterval = 2.4
    private static let mergeDuration: TimeInterval = 0.48
    private static let queueShoulderX = CityBridge.deck.minX + CityScale.Vehicle.serviceTruck.width / 2 + 0.12
    private static let queueHeading = CGVector(dx: 0, dy: 1)
    private static let queueTailPitch = CityScale.Vehicle.serviceTruck.length + 0.4

    private var carsByPlotID: [String: [CommuteCar]] = [:]
    private var movingPlots: Set<String> = []
    private var queue: [QueueCar] = []
    private var queueJobs: [PendingJob] = []
    private var queueChange: (date: Date, reduceMotion: Bool)?
    private var activeQueueAnchors: [CGPoint] = []
    private var commuteSpots: [String: [CityParkingSpot]] = [:]
    private var dropoffTickets: [DropoffTicket] = []
    private var ferryClock: (date: Date, phase: TimeInterval, travel: TimeInterval)?
    private(set) var recentDropoffs: [Dropoff] = []
    private var traffic = TrafficState()
    private var fleet: [FleetTrip] = []
    private var fleetLayoutID: UUID?
    private var fleetRuins: [String: RuinTier] = [:]
    private var fleetFreeing: Set<String> = []
    private var rubble: [StreetCell: [CGRect]] = [:]

    private struct FleetRequest {
        let plotID: String
        let ruin: RuinTier?

        var packing: Bool { ruin == nil }
        var priority: Int { ruin.map { $0.rawValue + 1 } ?? 0 }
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
        var station: CGFloat = 0
        var speed: CGFloat = 0

        var lane: CityWorldDirector.RouteMetrics { phase == .leaving ? spot.route.outbound : spot.route.inbound }

        func participant() -> CityTrafficParticipant {
            let lane = lane
            let style = CityScale.Vehicle.serviceTruck
            let seat = CityVehicleSystem.roadSeat(lane, distance: station)
            let ahead = CityVehicleSystem.roadSeat(lane, distance: station + max(1, speed) * CityTrafficControl.conflictHorizon)
            // Ease through the turnout and stop well inside the parking lines.
            let cruise = min(4.8, max(0.6, (lane.length - station) * 1.5))
            return CityTrafficParticipant(id: id, position: CGPoint(x: seat.x, y: seat.y), heading: seat.direction,
                                          length: style.length, speed: speed, cruise: cruise, width: style.width,
                                          ahead: (CGPoint(x: ahead.x, y: ahead.y), ahead.direction))
        }

        func renderSeat() -> Seat {
            if phase == .parked {
                return Seat(x: spot.center.x, y: spot.center.y, alongX: spot.heading.dx != 0, direction: spot.heading)
            }
            let seat = CityVehicleSystem.roadSeat(lane, distance: station)
            // Nose-in stalls back into the aisle without flipping in place.
            // The right-of-way model still uses the direction of travel.
            if phase == .leaving, station < (lane.segments.first?.length ?? 0),
               seat.direction.dx * spot.heading.dx + seat.direction.dy * spot.heading.dy < -0.5 {
                return Seat(x: seat.x, y: seat.y, alongX: spot.heading.dx != 0, direction: spot.heading)
            }
            return seat
        }

        func vehicle(braking: Bool) -> CityVehicle {
            let parked = phase == .parked
            let seat = renderSeat()
            let task = request.packing
                ? (parked ? "Loading at the reserved berth" : "Dispatch pickup")
                : (parked ? "Repair crew deployed" : "Repair crew en route")
            return CityVehicle(id: id, x: seat.x, y: seat.y, alongX: seat.alongX,
                               kind: .service(packing: request.packing), voxelDirection: seat.direction,
                               parked: parked, reasonText: "\(phase == .leaving ? "Returning to depot" : task) · \(node)",
                               braking: braking)
        }
    }

    /// Sparse 8-wu tiles: town traffic only inspects rubble and fleeing
    /// people within the few cells it can reach before braking.
    private struct StreetCell: Hashable {
        static let size: CGFloat = 8
        let x: Int
        let y: Int

        init(x: Int, y: Int) { self.x = x; self.y = y }

        init(_ point: CGPoint) {
            self.init(x: Int(floor(point.x / Self.size)), y: Int(floor(point.y / Self.size)))
        }
    }

    private struct StreetCautions {
        let rubble: [StreetCell: [CGRect]]
        let fleeing: [StreetCell: [CGPoint]]

        init(rubble: [StreetCell: [CGRect]], fleeing: [CGPoint]) {
            self.rubble = rubble
            self.fleeing = Dictionary(grouping: fleeing, by: StreetCell.init)
        }

        func limit(_ decision: inout CityTrafficControl.Decision, for car: CityTrafficParticipant) {
            guard !rubble.isEmpty || !fleeing.isEmpty else { return }
            let cell = StreetCell(car.position)
            if decision.target > 1.4, rubble[cell]?.contains(where: { $0.contains(car.position) }) == true {
                decision = .init(target: 1.4, reason: .rubble)
            }
            guard !fleeing.isEmpty, decision.target > 0 else { return }
            let lookahead = CityTrafficControl.lookahead
            let halfLength = car.length / 2
            let halfWidth = car.width / 2
            for y in (cell.y - 1)...(cell.y + 1) {
                for x in (cell.x - 1)...(cell.x + 1) {
                    guard let people = fleeing[StreetCell(x: x, y: y)] else { continue }
                    for person in people {
                        let dx = person.x - car.position.x, dy = person.y - car.position.y
                        let along = dx * car.heading.dx + dy * car.heading.dy
                        let lateral = abs(dx * car.heading.dy - dy * car.heading.dx)
                        guard along >= 0, along <= lookahead, lateral < halfWidth + 1.2 else { continue }
                        let safe = lateral < halfWidth + 0.40
                            ? CityTrafficControl.safeSpeed(distance: along - halfLength - 0.6)
                            : CGFloat(1.65)
                        if safe < decision.target { decision = .init(target: safe, reason: .pedestrian) }
                    }
                }
            }
        }
    }

    /// Stateful right-of-way simulation shared by ambient and commute cars.
    /// Ambient drivers carry their own route distance and speed. Commute cars
    /// keep their eased trips but run on a dilated clock: each holds a real
    /// speed (capped at `CityTrafficControl.commuteCruise`, so it can always
    /// stop for a light it sees), and the trip clock slows to match it.
    private struct TrafficState {
        var signature = 0
        var clock: Date?
        var distances: [Double] = []
        var speeds: [CGFloat] = []
        var styles: [CityScale.Vehicle] = []
        var memory: [String: CityTrafficMemory] = [:]
        var commuteSpeeds: [String: CGFloat] = [:]
    }

    static let trafficStep: TimeInterval = 1.0 / 30
    /// A cold start (first frame, a jump in time, a new map) replays this much
    /// driving from the parametric layout so queues look natural immediately.
    static let trafficWarmup: TimeInterval = 30
    static let trafficResetGap: TimeInterval = 5

    mutating func removePlot(_ id: String) {
        carsByPlotID[id] = nil
        movingPlots.remove(id)
        dropoffTickets.removeAll { $0.plotID == id }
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
        // Placement already includes safe overflow seats. An excess job keeps
        // waiting in the scheduler, but cannot spawn a car on unvalidated land.
        queue = zip(queueJobs, anchors).enumerated().map { slot, seat in
            let (job, target) = seat
            let old = previous[job.id]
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
            let from = (sameLayout ? old?.pose(at: start, reduceMotion: reduceMotion).worldPosition : nil) ?? target
            let seed = old?.styleSeed ?? CityVehicle.commuteSeed(jobID: job.id, slot: slot)
            return QueueCar(id: id, jobID: job.id, color: carColorRGB(for: job.user), styleSeed: seed,
                            reasonText: text, route: Self.queueRoute(from: from, to: target), to: target, start: start)
        }
    }

    private static func queueRoute(from: CGPoint, to: CGPoint) -> CityWorldDirector.RouteMetrics {
        CityWorldDirector.RouteMetrics([(from.x, from.y), (to.x, to.y)])
    }

    /// Backfill can start a job behind the head; consume that job's own car.
    mutating func promoteQueuedCars(for events: [ClusterWorldEvent], scape: CityScape, at date: Date,
                                    reduceMotion: Bool) -> [String: [String: CityVehicle]] {
        guard !queue.isEmpty else { return [:] }
        var origins: [String: [String: CityVehicle]] = [:]
        for case let .jobStarted(job, plots, true, _) in events {
            guard let index = queue.firstIndex(where: { $0.jobID == job.id }) else { continue }
            let car = queue.remove(at: index)
            guard !reduceMotion, let plotID = plots.first(where: { id in
                scape.plots.contains { $0.id == id && ($0.mode == .lit || $0.mode == .half) }
            }) else { continue }
            origins[plotID, default: [:]][job.id] = car.pose(at: date, reduceMotion: false)
        }
        return origins
    }

    func commuters(in plotID: String) -> [CommuteCar] { carsByPlotID[plotID] ?? [] }

    static func occupiesCurb(_ job: ClusterJob) -> Bool {
        switch job.state {
        case "RUNNING", "COMPLETING", "SUSPENDED": true
        default: false
        }
    }

    mutating func reconcile(plot: CityPlot, previous: Set<String>, current: Set<String>,
                            queuedOrigins: [String: CityVehicle], endedJobs: Set<String>, date: Date, animate: Bool) {
        let id = plot.id
        guard plot.mode != .unknown else { removePlot(id); return }
        let eligible = plot.mode == .lit || plot.mode == .half
        let old = commuters(in: id)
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
            for job in plot.node.jobs where current.contains(job.id) && !endedJobs.contains(job.id) {
                var car = oldByJob[job.id] ?? CommuteCar(
                    id: "\(id)|\(job.id)", jobID: job.id, plotID: id,
                    colorToken: carColorRGB(for: job.user), parkingSlot: takeParkingSlot(),
                    arrivalText: "Arriving at \(plot.node.name) · \(job.id) · \(job.user)",
                    parkedText: "Parked at \(plot.node.name) · \(job.id) · \(job.user)",
                    departureText: "Leaving \(plot.node.name) · \(job.id) · \(job.user)", phase: .parked
                )
                let origin = queuedOrigins[job.id]
                if !animate {
                    car.phase = .parked
                } else if origin != nil || !previous.contains(job.id) || car.phase.isLeaving {
                    car.queueApproach = nil
                    if let origin {
                        car.id = origin.id
                        car.dispatchedStyleSeed = origin.roadStyleHash
                        car.queueApproach = QueueApproach(origin: origin, target: CityRoadNetwork.commuteLaneEntry)
                    }
                    car.leaveOnArrival = false
                    car.phase = .arriving(start: date)
                    dropoffTickets.append(DropoffTicket(plotID: id, jobID: job.id, carID: car.id,
                                                        date: date.addingTimeInterval(Self.commuteDuration)))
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
                dropoffTickets.removeAll { $0.carID == car.id && $0.date > date }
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
        setCommuters(next.sorted { $0.jobID < $1.jobID }, in: id)
    }

    private mutating func setCommuters(_ cars: [CommuteCar], in plotID: String) {
        carsByPlotID[plotID] = cars.isEmpty ? nil : cars
        if cars.contains(where: { $0.phase != .parked }) { movingPlots.insert(plotID) }
        else { movingPlots.remove(plotID) }
    }

    mutating func settle(at date: Date, reduceMotion: Bool) {
        for plotID in movingPlots {
            let old = commuters(in: plotID)
            guard old.contains(where: { Self.effectivePhase($0, at: date, reduceMotion: reduceMotion) != $0.phase }) else { continue }
            let next = old.compactMap { car -> CommuteCar? in
                guard let phase = Self.effectivePhase(car, at: date, reduceMotion: reduceMotion) else { return nil }
                var resolved = car
                resolved.phase = phase
                if phase == .parked { resolved.queueApproach = nil }
                return resolved
            }
            setCommuters(next, in: plotID)
        }
    }

    private static func effectivePhase(_ car: CommuteCar, at date: Date, reduceMotion: Bool) -> CommuteCar.Phase? {
        switch car.phase {
        case let .arriving(start) where reduceMotion || date.timeIntervalSince(start) >= commuteDuration:
            if car.leaveOnArrival {
                let turn = start.addingTimeInterval(commuteDuration)
                return reduceMotion || date.timeIntervalSince(turn) >= commuteDuration ? nil : .leaving(start: turn)
            }
            return .parked
        case let .leaving(start) where reduceMotion || date.timeIntervalSince(start) >= commuteDuration:
            return nil
        default:
            return car.phase
        }
    }

    private struct CommuteTrip {
        let plotID: String
        let id: String
        let style: CityScale.Vehicle
        let lane: CityWorldDirector.RouteMetrics
        let approach: QueueApproach?
        let elapsed: TimeInterval

        var mergeTime: TimeInterval { approach == nil ? 0 : CityVehicleSystem.mergeDuration }
        var firstStation: CGFloat { -(approach?.route.length ?? 0) }

        // Staging is the negative extension of the inbound lane, with zero
        // at the merge. Every plot therefore uses the same bridge station.
        func station(at elapsed: TimeInterval) -> CGFloat {
            if let approach, elapsed < mergeTime {
                return (CityVehicleSystem.ease(CGFloat(elapsed / mergeTime)) - 1) * approach.route.length
            }
            return CityVehicleSystem.ease(CGFloat((elapsed - mergeTime) / (CityVehicleSystem.commuteDuration - mergeTime))) * lane.length
        }

        func seat(at station: CGFloat) -> Seat {
            if let approach, station < 0 {
                return CityVehicleSystem.queueSeat(approach, progress: 1 + station / approach.route.length)
            }
            return CityVehicleSystem.roadSeat(lane, distance: station)
        }

        func travelHeading(at station: CGFloat, seat: Seat) -> CGVector {
            if let approach, station < 0 {
                // The nose stays pointed north while the car reverses into the
                // merge. Right-of-way uses travel direction, not that pose.
                return CityVehicleSystem.routeDirection(approach.route, distance: station - firstStation)
            }
            return seat.direction
        }

        func elapsed(at station: CGFloat) -> TimeInterval {
            var lo = 0.0, hi = elapsed
            for _ in 0..<14 {
                let midpoint = (lo + hi) / 2
                if self.station(at: midpoint) <= station { lo = midpoint } else { hi = midpoint }
            }
            return lo
        }
    }

    private struct CommutePosition {
        let trip: CommuteTrip
        let seat: Seat
        let station: CGFloat
        let elapsed: TimeInterval
        let heading: CGVector
        let footprint: CGRect
    }

    /// Reserve the physical lanes once for the whole map. Plot IDs identify
    /// destinations, not lanes: different plots share both bridge approaches
    /// and can also meet where an aisle crosses the opposite roadway.
    private func spacedCarPositions(scape: CityScape, date: Date)
        -> (placed: [CommutePosition], waiting: [CommuteTrip]) {
        var trips: [(trip: CommuteTrip, station: CGFloat)] = []
        for plotID in movingPlots {
            let spots = commuteSpots[plotID] ?? []
            for car in commuters(in: plotID) {
                let start: Date
                let arriving: Bool
                switch Self.effectivePhase(car, at: date, reduceMotion: false) {
                case let .arriving(s): start = s; arriving = true
                case let .leaving(s): start = s; arriving = false
                default: continue
                }
                let elapsed = date.timeIntervalSince(start)
                guard elapsed >= 0 else { continue }
                let spot = spots.indices.contains(car.parkingSlot) ? spots[car.parkingSlot] : nil
                guard let route = spot?.route ?? scape.entryRouteMetrics(for: plotID) else { continue }
                let lane = arriving ? route.inbound : route.outbound
                guard lane.length > 0 else { continue }
                let approach = arriving ? car.queueApproach.flatMap { $0.route.length > 0 ? $0 : nil } : nil
                let trip = CommuteTrip(plotID: plotID, id: car.id, style: CityVehicle.roadStyle(forHash: car.styleSeed),
                                       lane: lane, approach: approach, elapsed: elapsed)
                trips.append((trip, trip.station(at: elapsed)))
            }
        }
        trips.sort {
            $0.station == $1.station ? $0.trip.id < $1.trip.id : $0.station > $1.station
        }
        var placed: [CommutePosition] = []
        placed.reserveCapacity(trips.count)
        var waiting: [CommuteTrip] = []
        // Reserve the rendered body with a little clearance, not a full
        // following gap on both axes: an adjacent lane remains independent.
        let clearance: CGFloat = 0.015
        let truckStyle = CityScale.Vehicle.serviceTruck
        let movingTrucks = fleet.compactMap { truck -> (center: CGPoint, heading: CGVector, bounds: CGRect)? in
            guard truck.phase == .arriving || truck.phase == .leaving else { return nil }
            let seat = truck.renderSeat()
            let center = CGPoint(x: seat.x, y: seat.y)
            let heading = CityVehicleHeading(direction: seat.direction).direction
            let bounds = CityActorFootprints.roadVehicleBounds(center: center, heading: heading, style: truckStyle)
            return (center, heading, bounds)
        }
        for (trip, desired) in trips {
            var station = desired
            while true {
                let seat = trip.seat(at: station)
                let center = CGPoint(x: seat.x, y: seat.y)
                let heading = CityVehicleHeading(direction: seat.direction).direction
                let bounds = CityActorFootprints.roadVehicleBounds(center: center, heading: heading, style: trip.style)
                    .insetBy(dx: -clearance, dy: -clearance)
                func overlaps(_ point: CGPoint, direction: CGVector, style: CityScale.Vehicle, rect: CGRect) -> Bool {
                    bounds.intersects(rect) && CityTrafficControl.bodiesOverlap(
                        center, heading, trip.style.length, trip.style.width,
                        point, direction, style.length, style.width, margin: clearance)
                }
                let otherCar = placed.first {
                    overlaps(CGPoint(x: $0.seat.x, y: $0.seat.y), direction: $0.heading,
                             style: $0.trip.style, rect: $0.footprint)
                }.map { (center: CGPoint(x: $0.seat.x, y: $0.seat.y), style: $0.trip.style) }
                let blocker = otherCar ?? movingTrucks.first {
                    overlaps($0.center, direction: $0.heading, style: truckStyle, rect: $0.bounds)
                }.map { (center: $0.center, style: truckStyle) }
                if let blocker {
                    guard station > trip.firstStation else {
                        waiting.append(trip)
                        break
                    }
                    let separation = hypot(seat.x - blocker.center.x, seat.y - blocker.center.y)
                    let gap = Self.followingGap(leader: blocker.style, follower: trip.style)
                    station = max(trip.firstStation, station - max(0.08, (gap - separation) / 2))
                } else {
                    let elapsed = station == desired ? trip.elapsed : trip.elapsed(at: station)
                    placed.append(CommutePosition(trip: trip, seat: seat, station: station,
                                                  elapsed: elapsed, heading: heading, footprint: bounds))
                    break
                }
            }
        }
        return (placed, waiting)
    }

    static func followingGap(leader: CityScale.Vehicle, follower: CityScale.Vehicle) -> CGFloat {
        (leader.length + follower.length) / 2 + 0.3
    }

    private static func queueSeat(_ approach: QueueApproach, progress: CGFloat) -> Seat {
        let point = approach.route.sample(progress: progress)
        // Reversing out of the staging line does not flip the vehicle.
        return Seat(x: point.x, y: point.y, alongX: false, direction: queueHeading)
    }

    private static func roadSeat(_ route: CityWorldDirector.RouteMetrics, distance: CGFloat) -> Seat {
        let point = route.sample(distance: distance)
        let direction = routeDirection(route, distance: distance)
        return Seat(x: point.x, y: point.y, alongX: abs(direction.dx) >= abs(direction.dy), direction: direction)
    }

    private func commuteSeats(scape: CityScape, date: Date, reduceMotion: Bool) -> [String: Seat] {
        guard !reduceMotion, !movingPlots.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: spacedCarPositions(scape: scape, date: date).placed.map { ($0.trip.id, $0.seat) })
    }

    func commuteFrames(plotID: String, scape: CityScape, spots: [CityParkingSpot], date: Date, reduceMotion: Bool) -> [CityVehicle] {
        let spaced = commuteSeats(scape: scape, date: date, reduceMotion: reduceMotion)
        return commuteFrames(plotID: plotID, spots: spots, date: date, reduceMotion: reduceMotion, spaced: spaced)
    }

    private func commuteFrames(plotID: String, spots: [CityParkingSpot], date: Date, reduceMotion: Bool,
                               spaced: [String: Seat]) -> [CityVehicle] {
        commuters(in: plotID).compactMap { car in
            func movingCar(_ seat: Seat, reason: String) -> CityVehicle {
                CityVehicle(id: car.id, x: seat.x, y: seat.y, alongX: seat.alongX,
                            kind: .commute(car.colorToken), voxelDirection: seat.direction, reasonText: reason,
                            braking: !reduceMotion && traffic.memory[car.id]?.braking == true, commuteStyleSeed: car.styleSeed)
            }
            switch Self.effectivePhase(car, at: date, reduceMotion: reduceMotion) {
            case .parked:
                guard spots.indices.contains(car.parkingSlot) else { return nil }
                let spot = spots[car.parkingSlot]
                return CityVehicle(id: car.id, x: spot.center.x, y: spot.center.y, alongX: spot.heading.dx != 0,
                                   kind: .commute(car.colorToken), voxelDirection: spot.heading, parked: true,
                                   reasonText: car.parkedText, commuteStyleSeed: car.styleSeed)
            case .arriving:
                return spaced[car.id].map { movingCar($0, reason: car.arrivalText) }
            case .leaving:
                return spaced[car.id].map { movingCar($0, reason: car.departureText) }
            case nil:
                return nil
            }
        }
    }

    private mutating func publishDropoffs(at date: Date, placement: CityPlacementPlan) {
        if let oldest = recentDropoffs.first, date.timeIntervalSince(oldest.date) > 4 {
            recentDropoffs.removeAll { date.timeIntervalSince($0.date) > 4 }
        }
        guard dropoffTickets.contains(where: { $0.date <= date }) else { return }
        for ticket in dropoffTickets where ticket.date <= date && date.timeIntervalSince(ticket.date) <= 4 {
            guard let car = commuters(in: ticket.plotID).first(where: { $0.id == ticket.carID && !$0.phase.isLeaving }) else { continue }
            let spots = placement.commuteSpots[ticket.plotID] ?? []
            guard spots.indices.contains(car.parkingSlot) else { continue }
            let spot = spots[car.parkingSlot]
            recentDropoffs.append(Dropoff(jobID: ticket.jobID, plotID: ticket.plotID,
                                          position: spot.center, walkAccess: spot.walkAccess, date: ticket.date))
        }
        dropoffTickets.removeAll { $0.date <= date }
    }

    private mutating func reconcileFleet(scape: CityScape, placement: CityPlacementPlan, layoutID: UUID?,
                                         ruinTiers: [String: RuinTier], telemetry: CityTelemetryDirectives,
                                         date: Date, reduceMotion: Bool) {
        let freeing = Set(telemetry.plots.lazy.filter { $0.value.freeingSoonSeconds != nil }.map(\.key))
        let newLayout = fleetLayoutID != layoutID
        if newLayout {
            fleet.removeAll()
            fleetLayoutID = layoutID
        }
        if newLayout || fleetRuins != ruinTiers || fleetFreeing != freeing {
            fleetRuins = ruinTiers
            fleetFreeing = freeing
            rubble.removeAll(keepingCapacity: true)
            var requests: [String: FleetRequest] = [:]
            for plot in scape.plots {
                let ruin = ruinTiers[plot.id]
                if ruin == .collapsed, !plot.isCivic {
                    let caution = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -4.2, dy: -4.2)
                    let lo = StreetCell(CGPoint(x: caution.minX, y: caution.minY))
                    let hi = StreetCell(CGPoint(x: caution.maxX, y: caution.maxY))
                    for y in lo.y...hi.y {
                        for x in lo.x...hi.x { rubble[StreetCell(x: x, y: y), default: []].append(caution) }
                    }
                }
                let node = plot.node.name
                guard ruin != nil || freeing.contains(plot.id), placement.fleetSpots[node] != nil else { continue }
                let candidate = FleetRequest(plotID: plot.id, ruin: ruin)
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
                guard let spot = placement.fleetSpots[node] else { continue }
                fleet.append(FleetTrip(node: node, id: "fleet-\(node)", spot: spot, request: request, readyAt: date))
            }
            // Repairs get the shared bridge entry before loading pickups.
            fleet.sort {
                $0.request.priority == $1.request.priority
                    ? $0.node < $1.node : $0.request.priority > $1.request.priority
            }
        }
        fleet.removeAll { !$0.requested && ($0.phase == .waiting || reduceMotion) }
        for index in fleet.indices {
            if reduceMotion {
                fleet[index].phase = .parked
                fleet[index].speed = 0
            } else if fleet[index].phase == .parked && !fleet[index].requested {
                fleet[index].phase = .leaving
                fleet[index].station = 0
                fleet[index].readyAt = date
            }
        }
    }

    /// Walkers occupying a marked crossing hold traffic at the bar; fleeing
    /// people also get right-of-way wherever they spill into a lane.
    mutating func frame(scape: CityScape, placement: CityPlacementPlan, date: Date, reduceMotion: Bool,
                        drawsQueue: Bool, drawsCommute: Bool, riverTempo: Double,
                        walkers: [CGPoint] = [], ufoNotice: CityUFOGroundNotice? = nil,
                        ferry: CityVehicle? = nil, ruinTiers: [String: RuinTier] = [:],
                        telemetry: CityTelemetryDirectives = .empty, fleeing: [CGPoint] = [],
                        layoutID: UUID? = nil) -> CityVehicleFrame {
        placeQueue(anchors: placement.queueAnchors, date: date)
        commuteSpots = placement.commuteSpots
        reconcileFleet(scape: scape, placement: placement, layoutID: layoutID, ruinTiers: ruinTiers,
                       telemetry: telemetry, date: date, reduceMotion: reduceMotion)
        let activeAmbient = min(scape.ambientTraffic.driverCount, ambientTrafficCount(runningJobs: scape.runningJobs))
        if !reduceMotion {
            advanceTraffic(to: date, scape: scape, walkers: walkers, active: activeAmbient, ufoNotice: ufoNotice,
                           cautions: StreetCautions(rubble: rubble, fleeing: fleeing))
        }
        publishDropoffs(at: date, placement: placement)
        var commute: [String: [CityVehicle]] = [:]
        if drawsCommute {
            let spaced = commuteSeats(scape: scape, date: date, reduceMotion: reduceMotion)
            for plotID in carsByPlotID.keys {
                commute[plotID] = commuteFrames(plotID: plotID, spots: placement.commuteSpots[plotID] ?? [],
                                                date: date, reduceMotion: reduceMotion, spaced: spaced)
            }
        }
        var repairDeployments: [String: CGPoint] = [:]
        for trip in fleet where trip.phase != .waiting {
            let plotID = trip.request.plotID
            commute[plotID, default: []].append(trip.vehicle(braking: traffic.memory[trip.id]?.braking == true))
            if trip.phase == .parked, !trip.request.packing { repairDeployments[plotID] = trip.spot.walkAccess }
        }
        return CityVehicleFrame(
            commuteByPlotID: commute, queue: drawsQueue ? queue.map { $0.pose(at: date, reduceMotion: reduceMotion) } : [],
            ambient: reduceMotion ? scape.ambientTraffic.sample(at: date, reduceMotion: true, count: activeAmbient)
                : ambientVehicles(scape.ambientTraffic, active: activeAmbient, at: date),
            ferry: ferry ?? sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo),
            recentDropoffs: recentDropoffs, repairDeployments: repairDeployments
        )
    }

    // MARK: - Right-of-way stepping

    private mutating func advanceTraffic(to date: Date, scape: CityScape, walkers: [CGPoint], active: Int,
                                         ufoNotice: CityUFOGroundNotice?, cautions: StreetCautions) {
        let ambient = scape.ambientTraffic
        let signature = ambient.signature
        if traffic.signature != signature || traffic.clock.map({ date < $0 || date.timeIntervalSince($0) > Self.trafficResetGap }) ?? true {
            let start = date.addingTimeInterval(-Self.trafficWarmup)
            let seconds = start.timeIntervalSinceReferenceDate
            let count = ambient.driverCount
            traffic = TrafficState(
                signature: signature, clock: start,
                distances: (0..<count).map { ambient.distance(of: $0, at: seconds) },
                speeds: (0..<count).map { ambient.cruiseSpeed(of: $0) },
                styles: (0..<count).map { CityVehicle.roadStyle(forHash: cityStableByteHash(ambient.driverID($0)) & Int.max) },
                memory: [:], commuteSpeeds: traffic.commuteSpeeds
            )
        }
        guard var clock = traffic.clock, clock.addingTimeInterval(Self.trafficStep) <= date else { return }
        let occupied = scape.trafficControl.crosswalkOccupancy(walkers)
        // Walkers and commuters are only known for "now"; replayed warm-up
        // seconds drive the ambient fleet alone.
        let liveFrom = date.addingTimeInterval(-Self.trafficResetGap)
        while clock.addingTimeInterval(Self.trafficStep) <= date {
            clock = clock.addingTimeInterval(Self.trafficStep)
            let live = clock > liveFrom
            let current = clock > date.addingTimeInterval(-1)
            stepTraffic(at: clock, dt: Self.trafficStep, scape: scape, active: active,
                        occupied: current ? occupied : [], includeCommute: live,
                        ufoNotice: current ? ufoNotice : nil, cautions: current ? cautions : nil)
        }
        traffic.clock = clock
        if traffic.memory.count > active + movingPlots.count + fleet.count + 24 {
            let present = Set((0..<active).map(ambient.driverID))
                .union(movingPlots.flatMap { commuters(in: $0).map(\.id) }).union(fleet.map(\.id))
            traffic.memory = traffic.memory.filter { present.contains($0.key) }
            traffic.commuteSpeeds = traffic.commuteSpeeds.filter { present.contains($0.key) }
        }
    }

    private mutating func stepTraffic(at time: Date, dt: TimeInterval, scape: CityScape, active: Int,
                                      occupied: [(crosswalk: Int, walker: CGPoint)], includeCommute: Bool,
                                      ufoNotice: CityUFOGroundNotice?, cautions: StreetCautions?) {
        let ambient = scape.ambientTraffic
        let control = scape.trafficControl
        var participants: [CityTrafficParticipant] = []
        participants.reserveCapacity(active + 4)
        for index in 0..<active {
            let pose = ambient.pose(of: index, distance: traffic.distances[index])
            participants.append(CityTrafficParticipant(
                id: ambient.driverID(index), position: pose.position, heading: pose.heading,
                length: traffic.styles[index].length, speed: traffic.speeds[index], cruise: ambient.cruiseSpeed(of: index),
                width: traffic.styles[index].width,
                ahead: ambient.pose(of: index, distance: ambient.advance(
                    index, distance: traffic.distances[index],
                    by: Double(max(traffic.speeds[index], 1) * CityTrafficControl.conflictHorizon)))
            ))
        }
        var commuting: [(position: CommutePosition, free: CGFloat)] = []
        if includeCommute && !movingPlots.isEmpty {
            let spacing = spacedCarPositions(scape: scape, date: time)
            for trip in spacing.waiting {
                // The road entrance is occupied: keep the trip off-map and
                // at the start of its clock instead of jumping into a stall.
                delayCommute(trip.id, in: trip.plotID, by: trip.elapsed + dt)
            }
            let probe: TimeInterval = 0.05
            for position in spacing.placed {
                let seat = position.seat
                let trip = position.trip
                let id = trip.id
                let next = trip.seat(at: trip.station(at: position.elapsed + probe))
                let free = hypot(next.x - seat.x, next.y - seat.y) / CGFloat(probe)
                let speed = min(traffic.commuteSpeeds[id] ?? 0, free)
                let horizon = CityTrafficControl.conflictHorizon
                let future = min(trip.station(at: position.elapsed + Double(horizon)),
                                 position.station + max(speed, 1) * horizon)
                let ahead = trip.seat(at: future)
                participants.append(CityTrafficParticipant(
                    id: id, position: CGPoint(x: seat.x, y: seat.y),
                    heading: trip.travelHeading(at: position.station, seat: seat),
                    length: trip.style.length, speed: speed,
                    cruise: min(free, CityTrafficControl.commuteCruise), width: trip.style.width,
                    ahead: (CGPoint(x: ahead.x, y: ahead.y), trip.travelHeading(at: future, seat: ahead))
                ))
                commuting.append((position, free))
            }
        }
        let fleetStart = participants.count
        var driving: [Int] = []
        if includeCommute, !fleet.isEmpty {
            for index in fleet.indices where fleet[index].readyAt <= time
                && (fleet[index].phase == .arriving || fleet[index].phase == .leaving) {
                driving.append(index)
                participants.append(fleet[index].participant())
            }
            if let index = fleet.firstIndex(where: { $0.phase == .waiting && $0.readyAt <= time }) {
                let truck = fleet[index].participant()
                let clear = !participants.contains {
                    let reach = Self.followingGap(leader: .serviceTruck, follower: .serviceTruck) + $0.speed * 0.2
                    return abs($0.position.x - truck.position.x) < 1.2 && abs($0.position.y - truck.position.y) < reach
                }
                if clear {
                    fleet[index].phase = .arriving
                    traffic.memory[truck.id] = nil
                    driving.append(index)
                    participants.append(truck)
                }
            }
        }
        let clock = time.timeIntervalSinceReferenceDate
        var decisions: [CityTrafficControl.Decision] = []
        decisions.reserveCapacity(participants.count)
        for index in participants.indices {
            let car = participants[index]
            var memory = traffic.memory[car.id] ?? CityTrafficMemory()
            var decision = control.decide(index, among: participants, memory: &memory,
                                          occupiedCrosswalks: occupied, date: time, clock: clock, dt: dt)
            cautions?.limit(&decision, for: car)
            if let ufoNotice, ufoNotice.contains(car.position), control.canPauseForUFO(car) {
                decision = .init(target: 0, reason: .ufo)
            }
            decisions.append(decision)
            traffic.memory[car.id] = memory
        }
        for index in 0..<active {
            let id = participants[index].id
            var memory = traffic.memory[id] ?? CityTrafficMemory()
            let speed = CityTrafficControl.apply(decisions[index], speed: traffic.speeds[index], memory: &memory, dt: dt)
            traffic.memory[id] = memory
            traffic.speeds[index] = speed
            traffic.distances[index] = ambient.advance(index, distance: traffic.distances[index], by: Double(speed) * dt)
        }
        for (offset, car) in commuting.enumerated() {
            let trip = car.position.trip
            let decision = decisions[active + offset]
            var memory = traffic.memory[trip.id] ?? CityTrafficMemory()
            let speed = CityTrafficControl.apply(decision, speed: participants[active + offset].speed, memory: &memory, dt: dt)
            traffic.memory[trip.id] = memory
            traffic.commuteSpeeds[trip.id] = speed
            // Retain any setback from the lane reservation in the actual
            // trip clock, then apply the right-of-way throttle.
            let throttle = decision.reason == .ufo && speed == 0 ? 0 : (car.free > 0.05 ? min(1, speed / car.free) : 1)
            let delay = min(trip.elapsed, (trip.elapsed - car.position.elapsed) + dt * Double(1 - throttle))
            if delay > 0 { delayCommute(trip.id, in: trip.plotID, by: delay) }
        }
        var completed = false
        for (offset, index) in driving.enumerated() {
            let id = fleet[index].id
            var memory = traffic.memory[id] ?? CityTrafficMemory()
            let speed = CityTrafficControl.apply(decisions[fleetStart + offset], speed: fleet[index].speed,
                                                 memory: &memory, dt: dt)
            traffic.memory[id] = memory
            fleet[index].speed = speed
            fleet[index].station += speed * CGFloat(dt)
            guard fleet[index].station >= fleet[index].lane.length else { continue }
            fleet[index].speed = 0
            fleet[index].station = 0
            traffic.memory[id] = nil
            if fleet[index].phase == .arriving, fleet[index].requested {
                fleet[index].phase = .parked
            } else if fleet[index].phase == .arriving {
                fleet[index].phase = .leaving
            } else {
                fleet[index].phase = .waiting
                completed = true
            }
        }
        if completed { fleet.removeAll { $0.phase == .waiting && !$0.requested } }
    }

    /// Holds one commuter's eased trip in place by pushing its clock back.
    private mutating func delayCommute(_ carID: String, in plotID: String, by delay: TimeInterval) {
        guard var cars = carsByPlotID[plotID], let index = cars.firstIndex(where: { $0.id == carID }) else { return }
        switch cars[index].phase {
        case let .arriving(start): cars[index].phase = .arriving(start: start.addingTimeInterval(delay))
        case let .leaving(start): cars[index].phase = .leaving(start: start.addingTimeInterval(delay))
        case .parked: return
        }
        carsByPlotID[plotID] = cars
        for ticket in dropoffTickets.indices where dropoffTickets[ticket].carID == carID {
            let old = dropoffTickets[ticket]
            dropoffTickets[ticket] = DropoffTicket(plotID: old.plotID, jobID: old.jobID, carID: old.carID,
                                                   date: old.date.addingTimeInterval(delay))
        }
    }

    private func ambientVehicles(_ ambient: AmbientTraffic, active: Int, at date: Date) -> [CityVehicle] {
        let remainder = traffic.clock.map { max(0, date.timeIntervalSince($0)) } ?? 0
        return (0..<active).map { index in
            let speed = traffic.speeds.indices.contains(index) ? traffic.speeds[index] : 0
            let distance = ambient.advance(index, distance: traffic.distances[index], by: Double(speed) * remainder)
            return ambient.vehicle(index, distance: distance,
                                   braking: traffic.memory[ambient.driverID(index)]?.braking == true)
        }
    }

    /// Debug/test view of one driver's live speed.
    func ambientSpeed(_ index: Int) -> CGFloat? {
        traffic.speeds.indices.contains(index) ? traffic.speeds[index] : nil
    }

    static func parked(plotID: String, x: CGFloat, y: CGFloat, hash: Int, heading: CGVector = CGVector(dx: 1, dy: 0)) -> CityVehicle {
        CityVehicle(id: "parked-\(plotID)-\(hash)", x: x, y: y, alongX: heading.dx != 0,
                    kind: .curb(plotID: plotID, hash: hash), voxelDirection: heading, parked: true)
    }

    private static let authoredQueueAnchors = (0..<4).map {
        CGPoint(x: queueShoulderX, y: CityBridge.join.y + 1.5 + CGFloat($0) * queueTailPitch)
    }

    static let queueHead = authoredQueueAnchors[0]

    static func queueAnchors(count: Int) -> [CGPoint] {
        (0..<max(0, count)).map(queueAnchor)
    }

    private static func queueAnchor(at index: Int) -> CGPoint {
        if index < authoredQueueAnchors.count { return authoredQueueAnchors[index] }
        let extra = CGFloat(index - authoredQueueAnchors.count)
        return CGPoint(x: queueShoulderX, y: CityBridge.join.y + 1.5 + (extra + CGFloat(authoredQueueAnchors.count)) * queueTailPitch)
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
            CityActorFootprints.roadVehicleBounds(center: p, heading: queueHeading, style: largest)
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
            // The backing maneuver stays on the inbound side from the
            // shoulder to its merge point, including the largest body.
            guard clear(footprint.union(parkedFootprint(merge))) else { return }
            anchors.append(point)
        }

        for anchor in authoredQueueAnchors { consider(anchor) }
        let tail = pavement.lazy.filter { $0.minX <= queueShoulderX && $0.maxX >= queueShoulderX }.map(\.maxY).max() ?? 0
        let extraCount = max(0, Int(floor((tail - queueAnchor(at: authoredQueueAnchors.count).y) / queueTailPitch)) + 1)
        for index in 0..<extraCount { consider(queueAnchor(at: authoredQueueAnchors.count + index)) }

        // Compact layouts pick up overflow on the same bridge shoulder,
        // never on the double yellow or across the oncoming lane.
        for y in stride(from: CityBridge.join.y - 1.5, through: CityBridge.deck.minY + largest.length / 2, by: -queueTailPitch) {
            consider(CGPoint(x: queueShoulderX, y: y))
        }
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
                           reasonText: docked ? "Moored at the dock" : "Crossing the river", isDocked: docked,
                           remainingDockTime: docked ? approachTime + ferryDockPause - elapsed : 0)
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
                           reasonText: "Steering clear of the lagoon", isDiverted: true)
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
        private let drivers: [Driver]
        static let maximumDrivers = 40

        /// Routes whose first point equals their last are closed loops and
        /// wrap seamlessly. Cars are dealt round-robin, one per route per
        /// pass in a hashed order, so any rendered prefix spreads across the
        /// whole network instead of crowding the first routes.
        init(routes: [[(CGFloat, CGFloat)]], network: CityRoadNetwork) {
            self.routes = routes.map { network.drivingPath($0.map { CGPoint(x: $0.0, y: $0.1) }) }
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
        }

        func lanePosition(routeIndex: Int, distance: CGFloat, forward: Bool) -> CGPoint {
            lanePose(routeIndex: routeIndex, distance: distance, forward: forward).position
        }

        private func lanePose(routeIndex: Int, distance: CGFloat, forward: Bool) -> (position: CGPoint, heading: CGVector) {
            let route = routes[routeIndex]
            let lane = forward ? route.inbound : route.outbound
            let station = forward || route.length == 0 ? distance : (1 - distance / route.length) * lane.length
            let point = lane.sample(distance: station)
            return (CGPoint(x: point.x, y: point.y), CityVehicleSystem.routeDirection(lane, distance: station))
        }

        /// Free-flow parametric layout: every driver at cruise speed with no
        /// rules. Reduced motion and cold starts read it directly.
        func sample(at date: Date, reduceMotion: Bool, count: Int = .max) -> [CityVehicle] {
            let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            return drivers.indices.prefix(count).map { vehicle($0, distance: distance(of: $0, at: seconds), braking: false) }
        }

        var driverCount: Int { drivers.count }

        /// Changes whenever the route set or the driver roster changes.
        var signature: Int {
            var hash = drivers.count &* 1_000_003 &+ routes.count
            for route in routes { hash = hash &* 31 &+ Int((route.length * 1000).rounded()) }
            return hash
        }

        func driverID(_ index: Int) -> String { drivers[index].id }
        func cruiseSpeed(of index: Int) -> CGFloat { CGFloat(drivers[index].speed) }

        func distance(of index: Int, at seconds: Double) -> Double {
            let driver = drivers[index]
            return CityWorldDirector.positiveRemainder(
                driver.start + (driver.forward ? driver.speed * seconds : -driver.speed * seconds),
                Double(routes[driver.routeIndex].length)
            )
        }

        /// Moves a driver `travel` world units along its own direction.
        func advance(_ index: Int, distance: Double, by travel: Double) -> Double {
            let driver = drivers[index]
            return CityWorldDirector.positiveRemainder(distance + (driver.forward ? travel : -travel),
                                                Double(routes[driver.routeIndex].length))
        }

        func pose(of index: Int, distance: Double) -> (position: CGPoint, heading: CGVector) {
            let driver = drivers[index]
            return lanePose(routeIndex: driver.routeIndex, distance: CGFloat(distance), forward: driver.forward)
        }

        func vehicle(_ index: Int, distance: Double, braking: Bool) -> CityVehicle {
            let driver = drivers[index]
            let pose = pose(of: index, distance: distance)
            return CityVehicle(id: driver.id, x: pose.position.x, y: pose.position.y,
                               kind: .ambient(direction: pose.heading, forward: driver.forward, brightness: driver.brightness),
                               braking: braking)
        }
    }


    /// A wheelbase-sized chord eases the nose around a polyline turn. The
    /// endpoints clamp individually so the nose never turns across a route's seam.
    private static func routeDirection(_ route: CityWorldDirector.RouteMetrics, distance: CGFloat) -> CGVector {
        let behind = route.sample(distance: distance - 0.52)
        let ahead = route.sample(distance: distance + 0.52)
        var dx = ahead.x - behind.x
        var dy = ahead.y - behind.y
        var length = hypot(dx, dy)
        if length < 0.0001, let segment = route.segmentEndpoints(progress: distance / route.length) {
            dx = segment.end.x - segment.start.x
            dy = segment.end.y - segment.start.y
            length = hypot(dx, dy)
        }
        return length > 0 ? CGVector(dx: dx / length, dy: dy / length) : CGVector(dx: 1, dy: 0)
    }

    private static func easedProgress(since start: Date, at date: Date, duration: TimeInterval = commuteDuration) -> CGFloat {
        ease(CGFloat(date.timeIntervalSince(start) / duration))
    }

    private static func ease(_ fraction: CGFloat) -> CGFloat {
        let t = max(0, min(1, fraction))
        return t * t * (3 - 2 * t)
    }
}

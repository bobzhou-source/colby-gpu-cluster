import CoreGraphics
import Foundation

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
    var isDocked: Bool = false
    /// Decelerating or held at a light, STOP bar, crosswalk or queue: the
    /// tail lamps glow brake-red.
    var braking: Bool = false

    var worldPosition: CGPoint { CGPoint(x: x, y: y) }

    /// One design seed for the voxel body, atlas, fallback and occupancy.
    var roadStyleHash: Int {
        switch kind {
        case let .curb(_, hash): return hash & Int.max
        case .queued: return 0
        case .commute: return Self.commuteStyleHash(forID: id)
        case .ambient: return cityStableByteHash(id) & Int.max
        case .ferry: preconditionFailure("The ferry is not a road vehicle")
        }
    }

    var roadStyle: CityScale.Vehicle { Self.roadStyle(forHash: roadStyleHash) }

    private static func commuteStyleHash(forID id: String) -> Int {
        id.hasPrefix("commuter-") ? 0 : cityStableByteHash(id) & Int.max
    }

    static func commuteStyle(forID id: String) -> CityScale.Vehicle {
        roadStyle(forHash: commuteStyleHash(forID: id))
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

    /// Road traffic and parking stay at street grade.
    var surfaceZ: CGFloat = 0

    /// Parking state, independent of the frame's light policy.
    var canRunLights: Bool {
        switch kind {
        case .curb, .ferry: return false
        case .commute: return !parked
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
        fileprivate var departureOrigin: DepartureOrigin?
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
        let color: RGB
        let reasonText: String
        let route: CityWhimsy.RouteMetrics
        let to: CGPoint
        let start: Date

        func pose(at date: Date, reduceMotion: Bool) -> CityVehicle {
            let t = reduceMotion ? 1 : CityVehicleSystem.easedProgress(since: start, at: date, duration: 0.62)
            let position = route.sample(progress: t)
            return CityVehicle(id: id, x: position.x, y: position.y, alongX: false,
                               kind: .queued(color), voxelDirection: CityVehicleSystem.queueHeading,
                               reasonText: reasonText)
        }
    }

    fileprivate struct QueueApproach: Equatable {
        let origin: CityVehicle
        let target: CGPoint
        let route: CityWhimsy.RouteMetrics

        init(origin: CityVehicle, target: CGPoint) {
            self.origin = origin
            self.target = target
            route = CityVehicleSystem.queueRoute(from: origin.worldPosition, to: target)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.origin == rhs.origin && lhs.target == rhs.target
        }
    }

    fileprivate enum DepartureOrigin: Equatable {
        case queue(CGFloat)
        case road(CGFloat)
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
        var roadProgress: CGFloat? = nil
    }

    static let commuteDuration: TimeInterval = 2.4
    private static let mergeDuration: TimeInterval = 0.48
    private static let queueSpineX = CityBridge.centerX
    private static let queueHeading = CGVector(dx: 0, dy: -1)
    private static let queueTailPitch = CityScale.Vehicle.sedan.length + 0.5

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
        let previous = sameLayout ? Dictionary(uniqueKeysWithValues: queue.map { ($0.id, $0) }) : [:]
        // Placement already includes safe overflow seats. An excess job keeps
        // waiting in the scheduler, but cannot spawn a car on unvalidated land.
        queue = zip(queueJobs, anchors).map { job, target in
            let id = "commuter-\(job.id)"
            let old = previous[id]
            let reason = job.reason.isEmpty ? "Waiting for resources" : job.reason
            let text = "Queued · \(job.id) · \(reason)"
            if let old, old.to == target, old.reasonText == text { return old }
            let from = old?.pose(at: start, reduceMotion: reduceMotion).worldPosition ?? target
            return QueueCar(id: id, color: carColorRGB(for: job.user), reasonText: text,
                            route: Self.queueRoute(from: from, to: target), to: target, start: start)
        }
    }

    private static func queueRoute(from: CGPoint, to: CGPoint) -> CityWhimsy.RouteMetrics {
        if from == to { return CityWhimsy.RouteMetrics([(to.x, to.y)]) }
        if from.y == to.y { return CityWhimsy.RouteMetrics([(from.x, from.y), (to.x, to.y)]) }
        return CityWhimsy.RouteMetrics([
            (from.x, from.y), (queueSpineX, from.y), (queueSpineX, to.y), (to.x, to.y),
        ])
    }

    /// Backfill can start a job behind the head; consume that job's own car.
    mutating func promoteQueuedCars(for events: [ClusterWorldEvent], scape: CityScape, at date: Date,
                                    reduceMotion: Bool) -> [String: [String: CityVehicle]] {
        guard !queue.isEmpty else { return [:] }
        var origins: [String: [String: CityVehicle]] = [:]
        for case let .jobStarted(job, plots, true, _) in events {
            let carID = "commuter-\(job.id)"
            guard let index = queue.firstIndex(where: { $0.id == carID }) else { continue }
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

    mutating func reconcile(plot: CityPlot, scape: CityScape, previous: Set<String>, current: Set<String>,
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
                        car.queueApproach = QueueApproach(origin: origin, target: CityBridge.join)
                    }
                    car.departureOrigin = nil
                    car.phase = .arriving(start: date)
                    dropoffTickets.append(DropoffTicket(plotID: id, jobID: job.id, carID: car.id,
                                                        date: date.addingTimeInterval(Self.commuteDuration)))
                }
                next.append(car)
            }
        }
        if animate {
            let interrupted = old.contains { car in
                if case .arriving = car.phase { return !eligible || !current.contains(car.jobID) || endedJobs.contains(car.jobID) }
                return false
            } ? spacedCarPositions(plotID: id, scape: scape, date: date) : [:]
            for car in old where !eligible || !current.contains(car.jobID) || endedJobs.contains(car.jobID) {
                var departing = car
                if case .leaving = car.phase {
                    next.append(car)
                    continue
                }
                if case let .arriving(start) = car.phase, let seat = interrupted[car.id] {
                    if let progress = seat.roadProgress {
                        departing.departureOrigin = .road(progress)
                    } else {
                        departing.departureOrigin = .queue(Self.easedProgress(since: start, at: date, duration: Self.mergeDuration))
                    }
                }
                dropoffTickets.removeAll { $0.carID == car.id && $0.date > date }
                departing.phase = .leaving(start: date)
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
            guard old.contains(where: { Self.effectivePhase($0.phase, at: date, reduceMotion: reduceMotion) != $0.phase }) else { continue }
            let next = old.compactMap { car -> CommuteCar? in
                guard let phase = Self.effectivePhase(car.phase, at: date, reduceMotion: reduceMotion) else { return nil }
                var resolved = car
                resolved.phase = phase
                if phase == .parked { resolved.queueApproach = nil }
                return resolved
            }
            setCommuters(next, in: plotID)
        }
    }

    private static func effectivePhase(_ phase: CommuteCar.Phase, at date: Date, reduceMotion: Bool) -> CommuteCar.Phase? {
        switch phase {
        case let .arriving(start) where reduceMotion || date.timeIntervalSince(start) >= commuteDuration:
            return .parked
        case let .leaving(start) where reduceMotion || date.timeIntervalSince(start) >= commuteDuration:
            return nil
        default:
            return phase
        }
    }

    /// Same-direction traffic yields while it shares a lane; cars on
    /// different aisles or in separate stalls can start out independently.
    func spacedCarPositions(plotID: String, scape: CityScape, date: Date) -> [String: Seat] {
        guard movingPlots.contains(plotID) else { return [:] }
        struct ConvoyCar {
            let id: String
            let style: CityScale.Vehicle
            let route: CityWhimsy.RouteMetrics
            let roadLength: CGFloat
            let distance: CGFloat
            let interrupted: Bool
        }
        let spots = commuteSpots[plotID] ?? []
        var arrivals: [ConvoyCar] = []
        var departures: [ConvoyCar] = []
        var result: [String: Seat] = [:]
        for car in commuters(in: plotID) {
            let spot = spots.indices.contains(car.parkingSlot) ? spots[car.parkingSlot] : nil
            guard let route = spot?.route ?? scape.entryRouteMetrics(for: plotID), route.length > 0 else { continue }
            func trip(_ progress: CGFloat, interrupted: Bool = false) -> ConvoyCar {
                ConvoyCar(id: car.id, style: CityVehicle.commuteStyle(forID: car.id), route: route,
                          roadLength: spot?.roadRunLength ?? route.length, distance: progress * route.length,
                          interrupted: interrupted)
            }
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: false) {
            case let .arriving(start):
                if let approach = car.queueApproach {
                    let mergeEnd = start.addingTimeInterval(Self.mergeDuration)
                    if date < mergeEnd {
                        let t = Self.easedProgress(since: start, at: date, duration: Self.mergeDuration)
                        result[car.id] = Self.queueSeat(approach, progress: t, forward: true)
                    } else {
                        let t = Self.easedProgress(since: mergeEnd, at: date, duration: Self.commuteDuration - Self.mergeDuration)
                        arrivals.append(trip(t))
                    }
                } else {
                    arrivals.append(trip(Self.easedProgress(since: start, at: date)))
                }
            case let .leaving(start):
                let t = Self.easedProgress(since: start, at: date)
                switch car.departureOrigin {
                case let .queue(progress):
                    if let approach = car.queueApproach {
                        result[car.id] = Self.queueSeat(approach, progress: progress * (1 - t), forward: false)
                    }
                case let .road(progress):
                    departures.append(trip(progress * (1 - t), interrupted: true))
                case nil:
                    departures.append(trip(1 - t))
                }
            default: break
            }
        }
        func space(_ convoy: inout [ConvoyCar], arriving: Bool) {
            convoy.sort {
                if $0.distance == $1.distance { return $0.id < $1.id }
                return arriving ? $0.distance > $1.distance : $0.distance < $1.distance
            }
            var leaders: [(seat: Seat, style: CityScale.Vehicle, footprint: CGRect)] = []
            for car in convoy {
                var distance = car.distance
                for _ in 0...leaders.count {
                    guard 0...car.route.length ~= distance else { break }
                    let seat = Self.roadSeat(car.route, distance: distance, roadLength: car.roadLength,
                                             arriving: arriving, interrupted: car.interrupted)
                    let center = CGPoint(x: seat.x, y: seat.y)
                    let footprint = CityActorFootprints.roadVehicleBounds(center: center, heading: seat.direction, style: car.style)
                    if let blocker = leaders.first(where: { leader in
                        footprint.intersects(leader.footprint.insetBy(dx: -0.12, dy: -0.12))
                    }) {
                        let gap = Self.followingGap(leader: blocker.style, follower: car.style)
                        let separation = hypot(seat.x - blocker.seat.x, seat.y - blocker.seat.y)
                        distance += (arriving ? -1 : 1) * max(0.3, gap - separation)
                    } else {
                        leaders.append((seat, car.style, footprint))
                        result[car.id] = seat
                        break
                    }
                }
            }
        }
        space(&arrivals, arriving: true)
        space(&departures, arriving: false)
        return result
    }

    static func followingGap(leader: CityScale.Vehicle, follower: CityScale.Vehicle) -> CGFloat {
        (leader.length + follower.length) / 2 + 0.3
    }

    private static func queueSeat(_ approach: QueueApproach, progress: CGFloat, forward: Bool) -> Seat {
        if progress == 0, forward {
            let origin = approach.origin
            return Seat(x: origin.x, y: origin.y, alongX: origin.alongX, direction: origin.voxelHeading.direction)
        }
        let point = approach.route.sample(progress: progress)
        let direction = routeDirection(approach.route, distance: approach.route.length * progress, forward: forward)
        return Seat(x: point.x, y: point.y, alongX: abs(direction.dx) >= abs(direction.dy), direction: direction)
    }

    private static func roadSeat(
        _ route: CityWhimsy.RouteMetrics, distance: CGFloat, roadLength: CGFloat,
        arriving: Bool, interrupted: Bool
    ) -> Seat {
        let point = route.sample(distance: distance)
        let direction = routeDirection(route, distance: distance, forward: arriving)
        let lane = min(1, max(0, min(distance, roadLength - distance))) * (interrupted ? -0.48 : 0.48)
        return Seat(x: point.x - direction.dy * lane, y: point.y + direction.dx * lane,
                    alongX: abs(direction.dx) >= abs(direction.dy), direction: direction,
                    roadProgress: distance / route.length)
    }

    func commuteFrames(plotID: String, scape: CityScape, spots: [CityParkingSpot], date: Date, reduceMotion: Bool) -> [CityVehicle] {
        let spaced = reduceMotion ? [:] : spacedCarPositions(plotID: plotID, scape: scape, date: date)
        return commuters(in: plotID).compactMap { car in
            func movingCar(_ seat: Seat, reason: String) -> CityVehicle {
                CityVehicle(id: car.id, x: seat.x, y: seat.y, alongX: seat.alongX,
                            kind: .commute(car.colorToken), voxelDirection: seat.direction, reasonText: reason,
                            braking: !reduceMotion && traffic.memory[car.id]?.braking == true)
            }
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: reduceMotion) {
            case .parked:
                guard spots.indices.contains(car.parkingSlot) else { return nil }
                let spot = spots[car.parkingSlot]
                return CityVehicle(id: car.id, x: spot.center.x, y: spot.center.y, alongX: spot.heading.dx != 0,
                                   kind: .commute(car.colorToken), voxelDirection: spot.heading, parked: true,
                                   reasonText: car.parkedText, surfaceZ: spot.surfaceZ)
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

    /// `walkers` are pedestrian positions; any walker on a crosswalk ahead
    /// holds traffic behind the stop bar.
    mutating func frame(scape: CityScape, placement: CityPlacementPlan, date: Date, reduceMotion: Bool,
                        drawsQueue: Bool, drawsCommute: Bool, riverTempo: Double,
                        walkers: [CGPoint] = [], ufoNotice: CityUFOGroundNotice? = nil,
                        ferry: CityVehicle? = nil) -> CityVehicleFrame {
        placeQueue(anchors: placement.queueAnchors, date: date)
        commuteSpots = placement.commuteSpots
        let activeAmbient = min(scape.ambientTraffic.driverCount, ambientTrafficCount(runningJobs: scape.runningJobs))
        if !reduceMotion {
            advanceTraffic(to: date, scape: scape, walkers: walkers, active: activeAmbient, ufoNotice: ufoNotice)
        }
        publishDropoffs(at: date, placement: placement)
        var commute: [String: [CityVehicle]] = [:]
        if drawsCommute {
            for plotID in carsByPlotID.keys {
                commute[plotID] = commuteFrames(plotID: plotID, scape: scape, spots: placement.commuteSpots[plotID] ?? [], date: date, reduceMotion: reduceMotion)
            }
        }
        return CityVehicleFrame(
            commuteByPlotID: commute, queue: drawsQueue ? queue.map { $0.pose(at: date, reduceMotion: reduceMotion) } : [],
            ambient: reduceMotion ? scape.ambientTraffic.sample(at: date, reduceMotion: true, count: activeAmbient)
                : ambientVehicles(scape.ambientTraffic, active: activeAmbient, at: date),
            ferry: ferry ?? sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo),
            recentDropoffs: recentDropoffs
        )
    }

    // MARK: - Right-of-way stepping

    private mutating func advanceTraffic(to date: Date, scape: CityScape, walkers: [CGPoint], active: Int,
                                         ufoNotice: CityUFOGroundNotice?) {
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
        guard var clock = traffic.clock else { return }
        let occupied = scape.trafficControl.crosswalkOccupancy(walkers)
        // Walkers and commuters are only known for "now"; replayed warm-up
        // seconds drive the ambient fleet alone.
        let liveFrom = date.addingTimeInterval(-Self.trafficResetGap)
        while clock.addingTimeInterval(Self.trafficStep) <= date {
            clock = clock.addingTimeInterval(Self.trafficStep)
            let live = clock > liveFrom
            let current = clock > date.addingTimeInterval(-1)
            stepTraffic(at: clock, dt: Self.trafficStep, scape: scape, active: active,
                        occupied: current ? occupied : [], includeCommute: live, ufoNotice: current ? ufoNotice : nil)
        }
        traffic.clock = clock
        let present = Set((0..<active).map(ambient.driverID)).union(movingPlots.flatMap { commuters(in: $0).map(\.id) })
        if traffic.memory.count > present.count + 24 {
            traffic.memory = traffic.memory.filter { present.contains($0.key) }
            traffic.commuteSpeeds = traffic.commuteSpeeds.filter { present.contains($0.key) }
        }
    }

    private mutating func stepTraffic(at time: Date, dt: TimeInterval, scape: CityScape, active: Int,
                                      occupied: [(crosswalk: Int, walker: CGPoint)], includeCommute: Bool,
                                      ufoNotice: CityUFOGroundNotice?) {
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
        var commuting: [(plotID: String, carID: String, free: CGFloat)] = []
        if includeCommute {
            let probe: TimeInterval = 0.05
            for plotID in movingPlots.sorted() {
                let now = spacedCarPositions(plotID: plotID, scape: scape, date: time)
                guard !now.isEmpty else { continue }
                let later = spacedCarPositions(plotID: plotID, scape: scape, date: time.addingTimeInterval(probe))
                let horizon = spacedCarPositions(plotID: plotID, scape: scape,
                                                 date: time.addingTimeInterval(Double(CityTrafficControl.conflictHorizon)))
                for (id, seat) in now.sorted(by: { $0.key < $1.key }) {
                    let next = later[id] ?? seat
                    let free = hypot(next.x - seat.x, next.y - seat.y) / CGFloat(probe)
                    let style = CityVehicle.commuteStyle(forID: id)
                    let ahead = horizon[id].map { (position: CGPoint(x: $0.x, y: $0.y), heading: $0.direction) }
                    participants.append(CityTrafficParticipant(
                        id: id, position: CGPoint(x: seat.x, y: seat.y), heading: seat.direction,
                        length: style.length, speed: min(traffic.commuteSpeeds[id] ?? 0, free),
                        cruise: min(free, CityTrafficControl.commuteCruise), width: style.width,
                        ahead: ahead
                    ))
                    commuting.append((plotID, id, free))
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
            let decision = decisions[active + offset]
            var memory = traffic.memory[car.carID] ?? CityTrafficMemory()
            let speed = CityTrafficControl.apply(decision, speed: participants[active + offset].speed, memory: &memory, dt: dt)
            traffic.memory[car.carID] = memory
            traffic.commuteSpeeds[car.carID] = speed
            // Near the trip's eased ends the free pace itself is slow; there
            // the trip runs on its own clock.
            let throttle = decision.reason == .ufo && speed == 0 ? 0 : (car.free > 0.05 ? min(1, speed / car.free) : 1)
            if throttle < 1 { delayCommute(car.carID, in: car.plotID, by: dt * Double(1 - throttle)) }
        }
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

    private static let authoredQueueAnchors: [CGPoint] = [
        (-1.6, 1.5), (0.2, 3.5), (-0.8, 5.6), (1.4, 7.2),
    ].map { CGPoint(x: CityBridge.centerX + $0.0, y: CityBridge.join.y + $0.1) }

    static let queueHead = authoredQueueAnchors[0]

    static func queueAnchors(count: Int) -> [CGPoint] {
        (0..<max(0, count)).map(queueAnchor)
    }

    private static func queueAnchor(at index: Int) -> CGPoint {
        if index < authoredQueueAnchors.count { return authoredQueueAnchors[index] }
        let extra = CGFloat(index - authoredQueueAnchors.count)
        let laneOffset: CGFloat = index.isMultiple(of: 2) ? 0 : 1.1
        return CGPoint(x: queueSpineX - 1.6 + laneOffset + extra * 0.4, y: CityBridge.join.y + 9 + extra * queueTailPitch)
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
        let bridgeJoin = CityBridge.join
        let sedan = CityScale.Vehicle.sedan
        let sweptRadius = hypot(sedan.length, sedan.width) / 2
        var anchors: [CGPoint] = []
        func parkedFootprint(_ p: CGPoint) -> CGRect {
            CityActorFootprints.roadVehicleBounds(center: p, heading: queueHeading, style: sedan)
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
            // Validate the queue's connector as well as the seat: all
            // reorder/merge paths use its cross-lane leg and the same spine.
            let path = queueRoute(from: point, to: bridgeJoin)
            guard path.segments.allSatisfy({ segment in
                let swept = CGRect(x: min(segment.startX, segment.endX), y: min(segment.startY, segment.endY),
                                   width: abs(segment.endX - segment.startX), height: abs(segment.endY - segment.startY))
                return clear(swept.insetBy(dx: -sweptRadius, dy: -sweptRadius))
            }) else { return }
            anchors.append(point)
        }

        for anchor in authoredQueueAnchors { consider(anchor) }
        let tail = pavement.lazy.filter { $0.minX <= queueSpineX && $0.maxX >= queueSpineX }.map(\.maxY).max() ?? 0
        let extraCount = max(0, Int(floor((tail - (bridgeJoin.y + 9)) / queueTailPitch)) + 1)
        for index in 0..<extraCount { consider(queueAnchor(at: authoredQueueAnchors.count + index)) }

        // Compact layouts lose the authored overflow seats when the avenue
        // ends at the bridge. Use the opposite bridge lane and any connected
        // space on the same avenue, never a duplicate or an unpaved slot.
        for y in stride(from: bridgeJoin.y + 1.5, through: CityBridge.deck.maxY + 1.5, by: -queueTailPitch) {
            for x in [queueSpineX + 1.6, queueSpineX - 1.6] { consider(CGPoint(x: x, y: y)) }
        }
        if tail >= bridgeJoin.y + 3.5 {
            for y in stride(from: bridgeJoin.y + 3.5, through: tail, by: queueTailPitch) {
                consider(CGPoint(x: queueSpineX, y: y))
            }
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
        CityWhimsy.positiveRemainder(t, 2 * (travel + ferryDockPause))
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
                           reasonText: docked ? "Moored at the dock" : "Crossing the river", isDocked: docked)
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
                           reasonText: "Steering clear of the lagoon")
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

        let routes: [CityWhimsy.RouteMetrics]
        private let laneOffsets: [CGFloat]
        private let drivers: [Driver]
        static let maximumDrivers = 40

        init(routes: [CityTrafficRoute]) {
            self.init(routes: routes.map(\.points), laneOffsets: routes.map(\.laneOffset))
        }

        /// Routes whose first point equals their last are closed loops and
        /// wrap seamlessly. Cars are dealt round-robin, one per route per
        /// pass in a hashed order, so any rendered prefix spreads across the
        /// whole network instead of crowding the first routes.
        init(routes: [[(CGFloat, CGFloat)]], laneOffsets: [CGFloat] = []) {
            self.routes = routes.map(CityWhimsy.RouteMetrics.init)
            self.laneOffsets = routes.indices.map { laneOffsets.indices.contains($0) ? laneOffsets[$0] : 0.10 }
            let counts = self.routes.map { $0.length > 0 ? min(3, max(1, Int($0.length / 50))) : 0 }
            var drivers: [Driver] = []
            drivers.reserveCapacity(Self.maximumDrivers)
            for carIndex in 0..<(counts.max() ?? 0) {
                let pass = self.routes.indices
                    .filter { counts[$0] > carIndex }
                    .sorted {
                        let lhs = CityWhimsy.unitSeed("far-traffic-order:\(carIndex):\($0)")
                        let rhs = CityWhimsy.unitSeed("far-traffic-order:\(carIndex):\($1)")
                        return lhs != rhs ? lhs < rhs : $0 < $1
                    }
                for routeIndex in pass where drivers.count < Self.maximumDrivers {
                    let length = self.routes[routeIndex].length
                    let prefix = "far-traffic:\(routeIndex):\(carIndex)"
                    drivers.append(Driver(
                        id: "far-traffic-\(drivers.count)", routeIndex: routeIndex,
                        speed: 2.2 + CityWhimsy.unitSeed("\(prefix):speed") * 2,
                        start: CityWhimsy.unitSeed("\(prefix):start") * Double(length),
                        forward: CityWhimsy.unitSeed("\(prefix):direction") >= 0.5,
                        brightness: 0.4 + CityWhimsy.unitSeed("\(prefix):brightness") * 0.6
                    ))
                }
            }
            self.drivers = drivers
        }

        /// Actual rendered world center at a route distance, for either lane.
        /// Taper the offset into each junction so a turn or a reversal never
        /// jumps sideways across the corner of the painted road.
        func lanePosition(routeIndex: Int, distance: CGFloat, forward: Bool) -> CGPoint {
            let route = routes[routeIndex]
            let point = route.sample(distance: distance)
            guard route.length > 0,
                  let segment = route.segmentEndpoints(progress: distance / route.length)
            else { return CGPoint(x: point.x, y: point.y) }
            let dx = segment.end.x - segment.start.x, dy = segment.end.y - segment.start.y
            let length = hypot(dx, dy)
            let fromStart = hypot(point.x - segment.start.x, point.y - segment.start.y)
            let toEnd = hypot(point.x - segment.end.x, point.y - segment.end.y)
            let offset = laneOffsets[routeIndex]
            // Ease across a corner over about twice the lane offset.
            let taper = max(1, offset * 2)
            let lane = offset * min(1, fromStart / taper, toEnd / taper) * (forward ? 1 : -1)
            return CGPoint(x: point.x - dy / length * lane, y: point.y + dx / length * lane)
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
            return CityWhimsy.positiveRemainder(
                driver.start + (driver.forward ? driver.speed * seconds : -driver.speed * seconds),
                Double(routes[driver.routeIndex].length)
            )
        }

        /// Moves a driver `travel` world units along its own direction.
        func advance(_ index: Int, distance: Double, by travel: Double) -> Double {
            let driver = drivers[index]
            return CityWhimsy.positiveRemainder(distance + (driver.forward ? travel : -travel),
                                                Double(routes[driver.routeIndex].length))
        }

        func pose(of index: Int, distance: Double) -> (position: CGPoint, heading: CGVector) {
            let driver = drivers[index]
            let position = lanePosition(routeIndex: driver.routeIndex, distance: CGFloat(distance), forward: driver.forward)
            let heading = CityVehicleSystem.routeDirection(routes[driver.routeIndex], distance: CGFloat(distance),
                                                           forward: driver.forward)
            return (position, heading)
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
    /// endpoints clamp individually so an open route never points across its
    /// wrap seam, and reverse traffic faces its own direction of travel.
    private static func routeDirection(_ route: CityWhimsy.RouteMetrics, distance: CGFloat, forward: Bool) -> CGVector {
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
        let sign: CGFloat = forward ? 1 : -1
        return length > 0 ? CGVector(dx: sign * dx / length, dy: sign * dy / length) : CGVector(dx: sign, dy: 0)
    }

    private static func easedProgress(since start: Date, at date: Date, duration: TimeInterval = commuteDuration) -> CGFloat {
        ease(CGFloat(date.timeIntervalSince(start) / duration))
    }

    private static func ease(_ fraction: CGFloat) -> CGFloat {
        let t = max(0, min(1, fraction))
        return t * t * (3 - 2 * t)
    }
}

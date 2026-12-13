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

    /// The curb lane is inset into the lot. Road traffic stays at street
    /// grade, but a car on the apron rests on the same slab as pedestrians.
    var surfaceZ: CGFloat = 0

    var lampsOn: Bool {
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
        case curb(CGFloat)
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
    private static let curbDuration: TimeInterval = 0.42
    private static let mergeDuration: TimeInterval = 0.48
    private static let queueSpineX: CGFloat = 78
    private static let queueHeading = CGVector(dx: 0, dy: -1)
    private static let queueTailPitch = CityScale.Vehicle.sedan.length + 0.5

    private var carsByPlotID: [String: [CommuteCar]] = [:]
    private var movingPlots: Set<String> = []
    private var queue: [QueueCar] = []
    private var queueJobs: [PendingJob] = []
    private var queueChange: (date: Date, reduceMotion: Bool)?
    private var activeQueueAnchors: [CGPoint] = []
    private var commuteSpots: [String: [CGPoint]] = [:]
    private var dropoffTickets: [DropoffTicket] = []
    private var ferryClock: (date: Date, phase: TimeInterval, travel: TimeInterval)?
    private(set) var recentDropoffs: [Dropoff] = []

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
                    if let origin, let metrics = scape.entryRouteMetrics(for: id) {
                        let seat = Self.roadSeat(metrics, progress: 0, arriving: true)
                        car.id = origin.id
                        car.queueApproach = QueueApproach(origin: origin, target: CGPoint(x: seat.x, y: seat.y))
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
                        let curb = car.parkingSlot < (commuteSpots[id]?.count ?? 0)
                            ? Self.arrivalCurbProgress(since: start, at: date) : 0
                        departing.departureOrigin = curb > 0.5
                            ? .curb(curb * 2 - 1) : .road(Self.approachProgress(progress, curb: curb))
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

    /// Right-hand lanes and minimum gap within one plot's convoy. Cars held
    /// behind the beginning of the route do not render until the gap fits.
    func spacedCarPositions(plotID: String, scape: CityScape, date: Date) -> [String: Seat] {
        guard movingPlots.contains(plotID), let metrics = scape.entryRouteMetrics(for: plotID), metrics.length > 0 else { return [:] }
        typealias ConvoyCar = (id: String, progress: CGFloat, interrupted: Bool)
        var arrivals: [ConvoyCar] = []
        var departures: [ConvoyCar] = []
        var result: [String: Seat] = [:]
        for car in commuters(in: plotID) {
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: false) {
            case let .arriving(start):
                if let approach = car.queueApproach {
                    let mergeEnd = start.addingTimeInterval(Self.mergeDuration)
                    if date < mergeEnd {
                        let t = Self.easedProgress(since: start, at: date, duration: Self.mergeDuration)
                        result[car.id] = Self.queueSeat(approach, progress: t, forward: true)
                    } else {
                        let progress = Self.easedProgress(since: mergeEnd, at: date,
                                                          duration: Self.commuteDuration - Self.mergeDuration)
                        arrivals.append((car.id, progress, false))
                    }
                } else {
                    arrivals.append((car.id, Self.easedProgress(since: start, at: date), false))
                }
            case let .leaving(start):
                let t = Self.easedProgress(since: start, at: date)
                switch car.departureOrigin {
                case let .queue(progress):
                    if let approach = car.queueApproach {
                        result[car.id] = Self.queueSeat(approach, progress: progress * (1 - t), forward: false)
                    }
                case let .road(progress):
                    departures.append((car.id, 1 - progress * (1 - t), true))
                case .curb, nil:
                    departures.append((car.id, t, car.departureOrigin != nil))
                }
            default: break
            }
        }
        func space(_ convoy: inout [ConvoyCar], arriving: Bool) {
            convoy.sort { $0.progress == $1.progress ? $0.id < $1.id : $0.progress > $1.progress }
            var leader: (progress: CGFloat, style: CityScale.Vehicle)?
            for car in convoy {
                let style = CityVehicle.commuteStyle(forID: car.id)
                var clamped = car.progress
                if let leader {
                    let gap = Self.followingGap(leader: leader.style, follower: style) / metrics.length
                    clamped = min(clamped, leader.progress - gap)
                }
                guard clamped >= 0 else { break }
                leader = (clamped, style)
                result[car.id] = Self.roadSeat(metrics, progress: arriving ? clamped : 1 - clamped,
                                               arriving: arriving, interrupted: car.interrupted)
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
        _ route: CityWhimsy.RouteMetrics, progress: CGFloat, arriving: Bool, interrupted: Bool = false
    ) -> Seat {
        let seat = route.sample(progress: progress)
        let lane: CGFloat = arriving || interrupted ? -0.28 : 0.28
        return Seat(x: seat.x + (seat.alongX ? 0 : lane), y: seat.y + (seat.alongX ? lane : 0), alongX: seat.alongX,
                    direction: routeDirection(route, distance: progress * route.length, forward: arriving),
                    roadProgress: progress)
    }

    static func curbAccessRect(for plot: CityPlot) -> CGRect {
        let corner = plot.lotCorner
        let curbY = plot.y + plot.d - CityPlacementResolver.curbLaneInset
        return CGRect(x: corner.x - 0.9, y: corner.y - 0.95,
                      width: 1.8, height: curbY - corner.y + 1.3)
    }

    private static func arrivalCurbProgress(since start: Date, at date: Date) -> CGFloat {
        easedProgress(since: start.addingTimeInterval(commuteDuration - curbDuration), at: date, duration: curbDuration)
    }

    private static func approachProgress(_ road: CGFloat, curb: CGFloat) -> CGFloat {
        road + (1 - road) * min(1, curb * 2)
    }

    /// An apron at the entry endpoint joins the marked curb lane. Travel
    /// down that apron first, then parallel to the curb for the assigned berth.
    private static func curbSeat(road: Seat, spot: CGPoint, progress: CGFloat, arriving: Bool) -> Seat {
        let pullIn = spot.y - road.y, alongCurb = spot.x - road.x
        let apronLength = abs(pullIn), curbLength = abs(alongCurb)
        let distance = progress * (apronLength + curbLength)
        let sign: CGFloat = arriving ? 1 : -1
        if progress >= 1 {
            return Seat(x: spot.x, y: spot.y, alongX: true,
                        direction: CGVector(dx: alongCurb < 0 ? -sign : sign, dy: 0))
        }
        if distance < apronLength {
            let dy: CGFloat = pullIn < 0 ? -1 : 1
            return Seat(x: road.x, y: road.y + dy * distance, alongX: false, direction: CGVector(dx: 0, dy: dy * sign))
        }
        let dx: CGFloat = alongCurb < 0 ? -1 : 1
        return Seat(x: road.x + dx * (distance - apronLength), y: spot.y, alongX: true,
                    direction: CGVector(dx: sign * dx, dy: 0))
    }

    func commuteFrames(plotID: String, scape: CityScape, spots: [CGPoint], date: Date, reduceMotion: Bool) -> [CityVehicle] {
        let spaced = reduceMotion ? [:] : spacedCarPositions(plotID: plotID, scape: scape, date: date)
        let route = scape.entryRouteMetrics(for: plotID)
        return commuters(in: plotID).compactMap { car in
            let spot = car.parkingSlot < spots.count ? spots[car.parkingSlot] : nil
            func movingCar(_ seat: Seat, reason: String) -> CityVehicle {
                CityVehicle(id: car.id, x: seat.x, y: seat.y, alongX: seat.alongX,
                            kind: .commute(car.colorToken), voxelDirection: seat.direction, reasonText: reason,
                            surfaceZ: seat.roadProgress == nil && spot != nil && scape.groundZ(x: seat.x, y: seat.y) == CityWhimsy.plotSlabHeight
                                ? CityWhimsy.plotSlabHeight : 0)
            }
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: reduceMotion) {
            case .parked:
                guard let spot else { return nil }
                return CityVehicle(id: car.id, x: spot.x, y: spot.y, kind: .commute(car.colorToken),
                                   voxelDirection: CGVector(dx: -1, dy: 0), parked: true, reasonText: car.parkedText,
                                   surfaceZ: CityWhimsy.plotSlabHeight)
            case let .arriving(start):
                guard var seat = spaced[car.id] else { return nil }
                let curb = Self.arrivalCurbProgress(since: start, at: date)
                if curb > 0, let spot, let route, let road = seat.roadProgress {
                    seat = Self.roadSeat(route, progress: Self.approachProgress(road, curb: curb), arriving: true)
                    if curb > 0.5 {
                        seat = Self.curbSeat(road: seat, spot: spot, progress: curb * 2 - 1, arriving: true)
                    }
                }
                return movingCar(seat, reason: car.arrivalText)
            case let .leaving(start):
                guard var seat = spaced[car.id] else { return nil }
                let curb = Self.easedProgress(since: start, at: date, duration: Self.curbDuration)
                if curb < 1, let spot, let route, let progress = seat.roadProgress {
                    let docked: CGFloat?
                    switch car.departureOrigin {
                    case nil: docked = 1
                    case let .curb(at): docked = at
                    default: docked = nil
                    }
                    if let docked {
                        let interrupted = car.departureOrigin != nil
                        if curb < 0.5 {
                            let end = Self.roadSeat(route, progress: 1, arriving: false, interrupted: interrupted)
                            seat = Self.curbSeat(road: end, spot: spot, progress: docked * (1 - curb * 2), arriving: false)
                        } else {
                            seat = Self.roadSeat(route, progress: Self.approachProgress(progress, curb: 1 - curb),
                                                 arriving: false, interrupted: interrupted)
                        }
                    }
                }
                return movingCar(seat, reason: car.departureText)
            case nil:
                return nil
            }
        }
    }

    private mutating func publishDropoffs(at date: Date, placement: CityPlacementPlan, scape: CityScape) {
        if let oldest = recentDropoffs.first, date.timeIntervalSince(oldest.date) > 4 {
            recentDropoffs.removeAll { date.timeIntervalSince($0.date) > 4 }
        }
        guard dropoffTickets.contains(where: { $0.date <= date }) else { return }
        for ticket in dropoffTickets where ticket.date <= date && date.timeIntervalSince(ticket.date) <= 4 {
            guard let car = commuters(in: ticket.plotID).first(where: { $0.id == ticket.carID && !$0.phase.isLeaving }) else { continue }
            let spots = placement.commuteSpots[ticket.plotID] ?? []
            let position: CGPoint
            if car.parkingSlot < spots.count { position = spots[car.parkingSlot] }
            else if let fallback = scape.entryRouteMetrics(for: ticket.plotID)?.sample(progress: 1) {
                position = CGPoint(x: fallback.x, y: fallback.y)
            } else { continue }
            recentDropoffs.append(Dropoff(jobID: ticket.jobID, plotID: ticket.plotID,
                                          position: position, date: ticket.date))
        }
        dropoffTickets.removeAll { $0.date <= date }
    }

    mutating func frame(scape: CityScape, placement: CityPlacementPlan, date: Date, reduceMotion: Bool,
                        drawsQueue: Bool, drawsCommute: Bool, riverTempo: Double) -> CityVehicleFrame {
        placeQueue(anchors: placement.queueAnchors, date: date)
        commuteSpots = placement.commuteSpots
        publishDropoffs(at: date, placement: placement, scape: scape)
        var commute: [String: [CityVehicle]] = [:]
        if drawsCommute {
            for plotID in carsByPlotID.keys {
                commute[plotID] = commuteFrames(plotID: plotID, scape: scape, spots: placement.commuteSpots[plotID] ?? [], date: date, reduceMotion: reduceMotion)
            }
        }
        return CityVehicleFrame(
            commuteByPlotID: commute, queue: drawsQueue ? queue.map { $0.pose(at: date, reduceMotion: reduceMotion) } : [],
            ambient: scape.ambientTraffic.sample(at: date, reduceMotion: reduceMotion,
                                                  count: ambientTrafficCount(runningJobs: scape.runningJobs)),
            ferry: sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo),
            recentDropoffs: recentDropoffs
        )
    }

    static func parked(plotID: String, x: CGFloat, y: CGFloat, hash: Int) -> CityVehicle {
        CityVehicle(id: "parked-\(plotID)-\(hash)", x: x, y: y, kind: .curb(plotID: plotID, hash: hash),
                    surfaceZ: CityWhimsy.plotSlabHeight)
    }

    private static let authoredQueueAnchors: [CGPoint] = [
        CGPoint(x: 76.4, y: 91.5), CGPoint(x: 78.2, y: 93.5),
        CGPoint(x: 77.2, y: 95.6), CGPoint(x: 79.4, y: 97.2),
    ]

    static let queueHead = authoredQueueAnchors[0]

    static func queueAnchors(count: Int) -> [CGPoint] {
        (0..<max(0, count)).map(queueAnchor)
    }

    private static func queueAnchor(at index: Int) -> CGPoint {
        if index < authoredQueueAnchors.count { return authoredQueueAnchors[index] }
        let extra = CGFloat(index - authoredQueueAnchors.count)
        let laneOffset: CGFloat = index.isMultiple(of: 2) ? 0 : 1.1
        return CGPoint(x: 76.4 + laneOffset + extra * 0.4, y: 99 + extra * queueTailPitch)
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
        let bridgeJoin = CGPoint(x: queueSpineX, y: 90)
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
        let extraCount = max(0, Int(floor((tail - 99) / queueTailPitch)) + 1)
        for index in 0..<extraCount { consider(queueAnchor(at: authoredQueueAnchors.count + index)) }

        // Compact layouts lose the authored overflow seats when the avenue
        // ends at the bridge. Use the opposite bridge lane and any connected
        // space on the same avenue, never a duplicate or an unpaved slot.
        for y in stride(from: CGFloat(91.5), through: 85.5, by: -queueTailPitch) {
            for x in [CGFloat(79.6), 76.4] { consider(CGPoint(x: x, y: y)) }
        }
        if tail >= 93.5 {
            for y in stride(from: CGFloat(93.5), through: tail, by: queueTailPitch) {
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
        let station: CGFloat
        let side: CGFloat
        let shoreline: CGFloat

        var anchor: CGPoint {
            let point = CityScape.riverPoint(station, lateral: side * (shoreline + 0.15))
            return CGPoint(x: point.x, y: point.y)
        }

        var mooring: CGPoint {
            let point = CityScape.riverPoint(station, lateral: side * (shoreline - 2.15))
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
    private mutating func sampleFerry(date: Date, reduceMotion: Bool, speedMultiplier: Double) -> CityVehicle {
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

    private static func ferryPath(_ station: CGFloat) -> CGPoint {
        let dock = ferryDock
        if station == dock.station { return dock.mooring }
        let blend = ease(1 - abs(station - dock.station) / 0.11)
        let p = CityScape.riverPoint(station, lateral: dock.side * (dock.shoreline - 2.15) * blend)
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

        func sample(at date: Date, reduceMotion: Bool, count: Int = .max) -> [CityVehicle] {
            let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            return drivers.prefix(count).map { driver in
                let route = routes[driver.routeIndex]
                let distance = CityWhimsy.positiveRemainder(
                    driver.start + (driver.forward ? driver.speed * seconds : -driver.speed * seconds), Double(route.length)
                )
                let position = lanePosition(routeIndex: driver.routeIndex, distance: CGFloat(distance), forward: driver.forward)
                let direction = CityVehicleSystem.routeDirection(route, distance: CGFloat(distance), forward: driver.forward)
                return CityVehicle(id: driver.id, x: position.x, y: position.y,
                                   kind: .ambient(direction: direction, forward: driver.forward, brightness: driver.brightness))
            }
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

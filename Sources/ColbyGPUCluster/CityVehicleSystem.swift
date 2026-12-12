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
        let radians = CGFloat(angle) * .pi / 8
        return CGVector(dx: cos(radians), dy: sin(radians))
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
    var usesQueueSedan: Bool { id.hasPrefix("commuter-") }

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

    var voxelCenter: CGPoint {
        guard case let .ambient(ambientDirection, _, _) = kind else { return CGPoint(x: x, y: y) }
        let direction = voxelDirection ?? ambientDirection
        return CGPoint(x: x - direction.dy * 0.45, y: y + direction.dx * 0.45)
    }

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
        var queueOrigin: CityVehicle?
        var departureOrigin: CGPoint?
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
        let from: CGPoint
        let to: CGPoint
        let start: Date

        func pose(at date: Date, reduceMotion: Bool) -> CityVehicle {
            let t = reduceMotion ? 1 : CityVehicleSystem.easedProgress(since: start, at: date, duration: 0.62)
            let position = CityVehicleSystem.mix(from, to, t)
            return CityVehicle(id: id, x: position.x, y: position.y, alongX: false,
                               kind: .queued(color), voxelDirection: CGVector(dx: 0, dy: -1),
                               reasonText: reasonText)
        }
    }

    private struct DropoffTicket {
        let plotID: String
        let jobID: String
        let carID: String
        let date: Date
    }

    typealias Seat = (x: CGFloat, y: CGFloat, alongX: Bool, direction: CGVector)
    static let commuteDuration: TimeInterval = 2.4

    private var carsByPlotID: [String: [CommuteCar]] = [:]
    private var movingPlots: Set<String> = []
    private var queue: [QueueCar] = []
    private var dropoffTickets: [DropoffTicket] = []
    private var ferryClock: (date: Date, phase: TimeInterval, travel: TimeInterval)?
    private(set) var recentDropoffs: [Dropoff] = []

    mutating func removePlot(_ id: String) {
        carsByPlotID[id] = nil
        movingPlots.remove(id)
        dropoffTickets.removeAll { $0.plotID == id }
    }

    mutating func setQueue(_ jobs: [PendingJob], at date: Date, reduceMotion: Bool) {
        let previous = Dictionary(uniqueKeysWithValues: queue.map { ($0.id, $0) })
        queue = jobs.enumerated().map { index, job in
            let target = Self.queueAnchor(at: index)
            let id = "commuter-\(job.id)"
            let old = previous[id]
            let reason = job.reason.isEmpty ? "Waiting for resources" : job.reason
            let text = "Queued · \(job.id) · \(reason)"
            if let old, old.to == target, old.reasonText == text { return old }
            return QueueCar(id: id, color: carColorRGB(for: job.user), reasonText: text,
                            from: old?.pose(at: date, reduceMotion: reduceMotion).worldPosition ?? target,
                            to: target, start: date)
        }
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
                    if let origin { car.id = origin.id }
                    car.queueOrigin = origin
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
                if let seat = interrupted[car.id] {
                    departing.departureOrigin = CGPoint(x: seat.x, y: seat.y)
                }
                dropoffTickets.removeAll { $0.carID == car.id && $0.date > date }
                departing.queueOrigin = nil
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
                if phase == .parked { resolved.queueOrigin = nil }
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
        var arrivals: [(id: String, progress: CGFloat)] = []
        var departures: [(id: String, progress: CGFloat)] = []
        var result: [String: Seat] = [:]
        for car in commuters(in: plotID) {
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: false) {
            case let .arriving(start):
                if car.queueOrigin == nil { arrivals.append((car.id, Self.easedProgress(since: start, at: date))) }
                else {
                    let merge: TimeInterval = 0.48
                    let elapsed = date.timeIntervalSince(start)
                    if elapsed < merge, let origin = car.queueOrigin {
                        let mergeSeat = metrics.sample(progress: 0)
                        let target = CGPoint(x: mergeSeat.x + (mergeSeat.alongX ? 0 : -0.28),
                                             y: mergeSeat.y + (mergeSeat.alongX ? -0.28 : 0))
                        let t = Self.easedProgress(since: start, at: date, duration: merge)
                        let point = Self.mix(origin.worldPosition, target, t)
                        let dx = target.x - origin.x, dy = target.y - origin.y
                        let direction = t < 0.12 ? origin.voxelHeading.direction : CGVector(dx: dx, dy: dy)
                        result[car.id] = (point.x, point.y, abs(direction.dx) >= abs(direction.dy), direction)
                    } else {
                        let progress = Self.easedProgress(since: start.addingTimeInterval(merge), at: date,
                                                          duration: Self.commuteDuration - merge)
                        arrivals.append((car.id, progress))
                    }
                }
            case let .leaving(start): departures.append((car.id, Self.easedProgress(since: start, at: date)))
            default: break
            }
        }
        let minGap = 1.8 / metrics.length
        func space(_ convoy: inout [(id: String, progress: CGFloat)], arriving: Bool) {
            convoy.sort { $0.progress == $1.progress ? $0.id < $1.id : $0.progress > $1.progress }
            var leaderProgress = CGFloat.infinity
            for car in convoy {
                let clamped = min(car.progress, leaderProgress - minGap)
                guard clamped >= 0 else { break }
                leaderProgress = clamped
                let progress = arriving ? clamped : 1 - clamped
                let seat = metrics.sample(progress: progress)
                let lane: CGFloat = arriving ? -0.28 : 0.28
                result[car.id] = (
                    seat.x + (seat.alongX ? 0 : lane), seat.y + (seat.alongX ? lane : 0), seat.alongX,
                    Self.routeDirection(metrics, distance: progress * metrics.length, forward: arriving)
                )
            }
        }
        space(&arrivals, arriving: true)
        space(&departures, arriving: false)
        return result
    }

    func commuteFrames(plotID: String, scape: CityScape, spots: [CGPoint], date: Date, reduceMotion: Bool) -> [CityVehicle] {
        let spaced = reduceMotion ? [:] : spacedCarPositions(plotID: plotID, scape: scape, date: date)
        return commuters(in: plotID).compactMap { car in
            let spot = car.parkingSlot < spots.count ? spots[car.parkingSlot] : nil
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: reduceMotion) {
            case .parked:
                guard let spot else { return nil }
                return CityVehicle(id: car.id, x: spot.x, y: spot.y, kind: .commute(car.colorToken),
                                   parked: true, reasonText: car.parkedText)
            case let .arriving(start):
                guard let seat = spaced[car.id] else { return nil }
                let curbStart = start.addingTimeInterval(Self.commuteDuration - 0.42)
                let progress = Self.easedProgress(since: curbStart, at: date, duration: 0.42)
                let point = spot.map { Self.mix(CGPoint(x: seat.x, y: seat.y), $0, progress) }
                    ?? CGPoint(x: seat.x, y: seat.y)
                return CityVehicle(id: car.id, x: point.x, y: point.y, alongX: seat.alongX,
                                   kind: .commute(car.colorToken), voxelDirection: seat.direction,
                                   reasonText: car.arrivalText)
            case let .leaving(start):
                guard let seat = spaced[car.id] else { return nil }
                let point = (car.departureOrigin ?? spot).map {
                    Self.mix($0, CGPoint(x: seat.x, y: seat.y),
                             Self.easedProgress(since: start, at: date, duration: 0.42))
                } ?? CGPoint(x: seat.x, y: seat.y)
                return CityVehicle(id: car.id, x: point.x, y: point.y, alongX: seat.alongX,
                                   kind: .commute(car.colorToken), voxelDirection: seat.direction,
                                   reasonText: car.departureText)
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
        CityVehicle(id: "parked-\(plotID)-\(hash)", x: x, y: y, kind: .curb(plotID: plotID, hash: hash))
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
        return CGPoint(x: 76.4 + laneOffset + extra * 0.4, y: 99 + extra * 2)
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
        private let drivers: [Driver]

        init(routes: [[(CGFloat, CGFloat)]]) {
            self.routes = routes.map(CityWhimsy.RouteMetrics.init)
            var drivers: [Driver] = []
            drivers.reserveCapacity(min(40, routes.count * 6))
            for (routeIndex, metrics) in self.routes.enumerated() {
                guard drivers.count < 40 else { break }
                let length = metrics.length
                guard length > 0 else { continue }
                let count = min(6, max(2, Int(length / 14)))
                for carIndex in 0..<min(count, 40 - drivers.count) {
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

        func sample(at date: Date, reduceMotion: Bool, count: Int = .max) -> [CityVehicle] {
            let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            return drivers.prefix(count).map { driver in
                let route = routes[driver.routeIndex]
                let distance = CityWhimsy.positiveRemainder(
                    driver.start + (driver.forward ? driver.speed * seconds : -driver.speed * seconds), Double(route.length)
                )
                let position = route.sample(distance: CGFloat(distance))
                let ahead = route.sample(distance: CGFloat(CityWhimsy.positiveRemainder(distance + 0.5, Double(route.length))))
                let dx = ahead.x - position.x, dy = ahead.y - position.y
                let magnitude = max(0.0001, hypot(dx, dy))
                let direction = driver.forward ? CGVector(dx: dx / magnitude, dy: dy / magnitude)
                    : CGVector(dx: -dx / magnitude, dy: -dy / magnitude)
                return CityVehicle(
                    id: driver.id, x: position.x, y: position.y,
                    kind: .ambient(direction: direction, forward: driver.forward, brightness: driver.brightness),
                    voxelDirection: CityVehicleSystem.routeDirection(route, distance: CGFloat(distance), forward: driver.forward)
                )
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

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

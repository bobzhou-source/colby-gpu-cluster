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
}

/// Trip lifecycles follow scheduler observations, never the camera. Frame
/// sampling can omit distant vehicles without changing their state.
struct CityVehicleSystem {
    struct CommuteCar: Equatable, Identifiable {
        enum Phase: Equatable {
            case arriving(start: Date)
            case parked
            case leaving(start: Date)
        }

        let jobID: String
        let plotID: String
        let colorToken: RGB
        var phase: Phase

        var id: String { "\(plotID)|\(jobID)" }
    }

    typealias Seat = (x: CGFloat, y: CGFloat, alongX: Bool, direction: CGVector)
    static let commuteDuration: TimeInterval = 2.4

    private var carsByPlotID: [String: [CommuteCar]] = [:]
    private var movingPlots: Set<String> = []
    private var queue: [CityVehicle] = []

    mutating func removePlot(_ id: String) {
        carsByPlotID[id] = nil
        movingPlots.remove(id)
    }

    mutating func setQueue(_ jobs: [PendingJob]) {
        queue = zip(Self.queueAnchors(count: queueCarCount(pending: jobs)), jobs).enumerated().map { index, entry in
            let (anchor, job) = entry
            return CityVehicle(
                id: "commuter-\(index)", x: anchor.x, y: anchor.y, alongX: false,
                kind: .queued(carColorRGB(for: job.user)), voxelDirection: CGVector(dx: 0, dy: -1)
            )
        }
    }

    func commuters(in plotID: String) -> [CommuteCar] { carsByPlotID[plotID] ?? [] }

    mutating func reconcile(plot: CityPlot, previous: Set<String>, current: Set<String>, date: Date, animate: Bool) {
        let id = plot.id
        guard plot.mode != .unknown else { removePlot(id); return }
        let eligible = plot.mode == .lit || plot.mode == .half
        let old = commuters(in: id)
        var next: [CommuteCar] = []
        if eligible {
            let oldByJob = Dictionary(uniqueKeysWithValues: old.map { ($0.jobID, $0) })
            for job in plot.node.jobs {
                let color = carColorRGB(for: job.user)
                let phase: CommuteCar.Phase
                if !animate { phase = .parked }
                else if !previous.contains(job.id) { phase = .arriving(start: date) }
                else { phase = oldByJob[job.id]?.phase ?? .parked }
                next.append(CommuteCar(jobID: job.id, plotID: id, colorToken: color, phase: phase))
            }
        }
        if animate {
            for car in old where !current.contains(car.jobID) {
                var departing = car
                if previous.contains(car.jobID) { departing.phase = .leaving(start: date) }
                if case .leaving = departing.phase { next.append(departing) }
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
        for car in commuters(in: plotID) {
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: false) {
            case let .arriving(start): arrivals.append((car.id, Self.easedProgress(since: start, at: date)))
            case let .leaving(start): departures.append((car.id, Self.easedProgress(since: start, at: date)))
            default: break
            }
        }
        let minGap = 1.8 / metrics.length
        var result: [String: Seat] = [:]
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
        var slot = 0
        return commuters(in: plotID).compactMap { car in
            switch Self.effectivePhase(car.phase, at: date, reduceMotion: reduceMotion) {
            case .parked:
                guard slot < spots.count else { return nil }
                let spot = spots[slot]
                slot += 1
                return CityVehicle(id: car.id, x: spot.x, y: spot.y, kind: .commute(car.colorToken), parked: true)
            case .arriving, .leaving:
                guard let seat = spaced[car.id] else { return nil }
                return CityVehicle(
                    id: car.id, x: seat.x, y: seat.y, alongX: seat.alongX,
                    kind: .commute(car.colorToken), voxelDirection: seat.direction
                )
            case nil:
                return nil
            }
        }
    }

    func frame(scape: CityScape, placement: CityPlacementPlan, date: Date, reduceMotion: Bool,
               drawsQueue: Bool, drawsCommute: Bool, riverTempo: Double) -> CityVehicleFrame {
        var commute: [String: [CityVehicle]] = [:]
        if drawsCommute {
            for plotID in carsByPlotID.keys {
                commute[plotID] = commuteFrames(plotID: plotID, scape: scape, spots: placement.commuteSpots[plotID] ?? [], date: date, reduceMotion: reduceMotion)
            }
        }
        return CityVehicleFrame(commuteByPlotID: commute, queue: drawsQueue ? queue : [],
                                ambient: scape.ambientTraffic.sample(at: date, reduceMotion: reduceMotion),
                                ferry: Self.ferry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo))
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
        guard count > 0 else { return [] }
        var anchors = Array(authoredQueueAnchors.prefix(count))
        for index in anchors.count..<count {
            let extra = CGFloat(index - authoredQueueAnchors.count)
            let laneOffset: CGFloat = index.isMultiple(of: 2) ? 0 : 1.1
            anchors.append(CGPoint(x: 76.4 + laneOffset + extra * 0.4, y: 99.0 + extra * 2.0))
        }
        return anchors
    }

    static func ferry(date: Date, reduceMotion: Bool, speedMultiplier: Double = 1) -> CityVehicle {
        let cycle = CityWhimsy.positiveRemainder((reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * max(0.1, speedMultiplier)) / 40, 1)
        let travel = 0.5 - 0.5 * cos(cycle * .pi * 2)
        let station = 0.06 + 0.88 * CGFloat(travel)
        let direction: CGFloat = sin(cycle * .pi * 2) >= 0 ? 1 : -1
        let point = CityScape.riverCenter(station)
        let ahead = CityScape.riverCenter(station + 0.02 * direction)
        let behind = CityScape.riverCenter(station - 0.02 * direction)
        return CityVehicle(id: "river-ferry", x: point.x, y: point.y,
                           kind: .ferry(ahead: CGPoint(x: ahead.x, y: ahead.y),
                                        behind: CGPoint(x: behind.x, y: behind.y), station: station))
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

        func sample(at date: Date, reduceMotion: Bool) -> [CityVehicle] {
            let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            return drivers.map { driver in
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

    private static func easedProgress(since start: Date, at date: Date) -> CGFloat {
        let t = CGFloat(max(0, min(1, date.timeIntervalSince(start) / commuteDuration)))
        return t * t * (3 - 2 * t)
    }
}

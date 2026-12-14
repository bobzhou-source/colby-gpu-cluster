import Foundation
import CoreGraphics

/// One directed piece of pavement. Two routes can join the same physical
/// lane at different stations, so lane identity is direction + lateral offset,
/// not a trip ID, endpoint, plot, or array index.
struct LaneEdge: Sendable, Equatable {
    struct ID: Hashable, Sendable {
        let dx: Int
        let dy: Int
        let offset: Int

        init(_ point: CGPoint, _ heading: CGVector) {
            dx = Int((heading.dx * 1000).rounded())
            dy = Int((heading.dy * 1000).rounded())
            offset = Int(((point.y * heading.dx - point.x * heading.dy) * 1000).rounded())
        }
    }

    let id: ID
    let start: CGPoint
    let end: CGPoint
    let heading: CGVector
    let length: CGFloat
    let origin: CGFloat

    init(_ segment: CityWorldDirector.RouteMetrics.Segment) {
        start = CGPoint(x: segment.startX, y: segment.startY)
        end = CGPoint(x: segment.endX, y: segment.endY)
        length = segment.length
        heading = CGVector(dx: (end.x - start.x) / length, dy: (end.y - start.y) / length)
        id = ID(start, heading)
        origin = start.x * heading.dx + start.y * heading.dy
    }

    func point(at s: CGFloat) -> CGPoint {
        if s >= length { return end }
        if s <= 0 { return start }
        return CGPoint(x: start.x + s * heading.dx, y: start.y + s * heading.dy)
    }

    func z(at s: CGFloat) -> CGFloat { CityBridge.shared.surfaceZ(at: point(at: s)) }
}

/// The network's shortest-path and right-lane geometry is compiled once per
/// dispatch. A path is a directed walk; every class of driver advances the
/// same edge cursor, including the shoulder, driveway, aisle and stall.
struct CityMobilityGraph: Sendable {
    struct Path: Sendable {
        let edges: [LaneEdge]
        let length: CGFloat
        let loops: Bool

        init(_ route: CityWorldDirector.RouteMetrics, loops: Bool = false) {
            edges = route.segments.map(LaneEdge.init)
            length = route.length
            self.loops = loops
        }
    }

    let network: CityRoadNetwork
    let closures: CityRoadClosures

    init(network: CityRoadNetwork, closures: CityRoadClosures = .empty) {
        self.network = network
        self.closures = closures
    }

    func path(centerline: [CGPoint]) -> Path? {
        guard closures.isEmpty || !zip(centerline, centerline.dropFirst()).contains(where: { closures.blocks($0.0, $0.1) })
        else { return nil }
        let lane = network.drivingPath(centerline).inbound
        return closures.permits(lane) ? Path(lane) : nil
    }

    func path(from origin: CGPoint, to target: CGPoint) -> Path? {
        let routes = CityRoadNetwork.DrivingRoutes(network: network, origin: origin, closures: closures)
        guard let centerline = routes.path(to: target) else { return nil }
        return path(centerline: centerline)
    }

    func permits(_ route: CityRoadNetwork.DrivingPath) -> Bool {
        closures.permits(route.inbound) && closures.permits(route.outbound)
    }

    func parkingPath(_ spot: CityParkingSpot, departing: Bool, from origin: CGPoint?) -> Path? {
        let lane = departing ? spot.route.outbound : spot.route.inbound
        guard closures.permits(lane) else { return nil }
        guard !departing, let origin, let first = lane.segments.first else { return Path(lane) }
        // Backfill may select a job midway down the shoulder. Pull out
        // beside its own berth, not through the body of the preceding car.
        let atHead = first.startY - origin.y <= CityScale.Vehicle.serviceTruck.length + 0.41
        let mergeY = atHead ? first.startY : origin.y + 0.35
        var points = [(origin.x, origin.y), (first.startX, mergeY), (first.startX, first.startY)]
        points.append(contentsOf: lane.segments.map { ($0.endX, $0.endY) })
        let merge = CityWorldDirector.RouteMetrics(points)
        return closures.permits(merge) ? Path(merge) : nil
    }

    /// One bucket is shorter than a minimum legal following gap. A bounded
    /// forward probe therefore gives O(1) leader lookup even in a long jam.
    struct LaneIndex {
        private struct Key: Hashable {
            let id: LaneEdge.ID
            let bin: Int
        }
        private var slots: [Key: (index: Int, station: CGFloat)] = [:]
        private static let pitch = CityScale.Vehicle.sedan.length

        init(_ cars: [CityTrafficParticipant]) {
            slots.reserveCapacity(cars.count)
            for (i, car) in cars.enumerated() {
                let key = Key(id: car.laneID, bin: Int(floor(car.station / Self.pitch)))
                slots[key] = (i, car.station)
            }
        }

        func leader(of car: CityTrafficParticipant, within distance: CGFloat) -> Int? {
            let start = Int(floor(car.station / Self.pitch))
            let end = Int(floor((car.station + distance) / Self.pitch))
            guard end > start else { return nil }
            for bin in (start + 1)...end {
                if let leader = slots[Key(id: car.laneID, bin: bin)] {
                    return leader.station - car.station <= distance ? leader.index : nil
                }
            }
            return nil
        }
    }
}

struct VehicleAgent: Sendable {
    let id: String
    let path: CityMobilityGraph.Path
    let style: CityScale.Vehicle
    let cruise: CGFloat
    let start: Date
    var edge = 0
    var s: CGFloat = 0
    var v: CGFloat = 0
    var distance: CGFloat = 0
    var unusedTravel: CGFloat = 0
    var admitted = false
    var staging = false
    var memory = CityTrafficMemory()

    var lane: LaneEdge { path.edges[edge] }
    var position: CGPoint { lane.point(at: s) }
    var surfaceZ: CGFloat { lane.z(at: s) }
    var finished: Bool { !path.loops && distance >= path.length }

    mutating func advance(_ travel: CGFloat) {
        guard travel > 0 else { return }
        if !path.loops, travel >= path.length - distance {
            unusedTravel = travel - (path.length - distance)
            distance = path.length
            edge = path.edges.count - 1
            s = lane.length
            return
        }
        let step = path.loops ? travel.truncatingRemainder(dividingBy: path.length) : travel
        distance += step
        s += step
        while s >= lane.length {
            if edge + 1 == path.edges.count {
                guard path.loops else {
                    s = lane.length
                    distance = path.length
                    return
                }
                distance -= path.length
                s -= lane.length
                edge = 0
            } else {
                s -= lane.length
                edge += 1
            }
        }
    }

    func pose(ahead travel: CGFloat) -> (position: CGPoint, heading: CGVector) {
        var cursor = self
        cursor.advance(travel)
        return (cursor.position, cursor.lane.heading)
    }

    var participant: CityTrafficParticipant {
        let speed = path.loops || staging
            ? cruise : min(cruise, max(0.65, (path.length - distance) * 1.7))
        return CityTrafficParticipant(id: id, position: position, heading: lane.heading, length: style.length,
                                      speed: v, cruise: speed, width: style.width,
                                      ahead: pose(ahead: max(v, 1) * CityTrafficControl.conflictHorizon), cursor: self)
    }
}

/// A snapshot of a conserved road asset. An offsite queue or park-and-ride
/// has no world position; it still owns an ID and can hand a passenger off.
struct CityVehicleAsset: Identifiable, Equatable, Sendable {
    enum Phase: Equatable, Sendable { case queued, driving, parked, departing, overflow }
    let id: String
    let jobID: String?
    let plotID: String?
    let phase: Phase
    let position: CGPoint?
    let spot: CityParkingSpot?
}

struct CityEconomy: Sendable {
    var vehicles: [String: CityVehicleAsset] = [:]
}

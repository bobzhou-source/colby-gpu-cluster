import CoreGraphics
import Foundation

/// Straight edges share a lane ID and longitudinal station across routes.
/// Turning edges carry their physical arc instead of a chain of short chords.
struct LaneEdge: Sendable, Equatable {
    struct ID: Hashable, Sendable {
        let dx: Int, dy: Int, offset: Int
        var turn = false

        init(_ point: CGPoint, _ heading: CGVector) {
            dx = Int((heading.dx * 1000).rounded())
            dy = Int((heading.dy * 1000).rounded())
            offset = Int(((point.y * heading.dx - point.x * heading.dy) * 1000).rounded())
        }
    }

    let id: ID
    let start: CGPoint, end: CGPoint
    let heading: CGVector
    let length: CGFloat, origin: CGFloat
    let curvature: CGFloat
    let reversing: Bool

    init(_ a: CGPoint, _ b: CGPoint, reversing: Bool = false) {
        start = a
        end = b
        length = hypot(b.x - a.x, b.y - a.y)
        heading = CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
        id = ID(a, heading)
        origin = a.x * heading.dx + a.y * heading.dy
        curvature = 0
        self.reversing = reversing
    }

    private init(_ a: CGPoint, _ b: CGPoint, heading: CGVector, radius: CGFloat, turn: CGFloat, reversing: Bool) {
        start = a
        end = b
        self.heading = heading
        length = abs(turn * radius)
        curvature = turn.sign == .minus ? -1 / radius : 1 / radius
        // Curves use swept-body conflict checks, not infinite straight lane projection.
        var key = ID(a, heading)
        key.turn = true
        id = key
        origin = 0
        self.reversing = reversing
    }

    static func fillet(_ before: LaneEdge, _ after: LaneEdge, maximumRadius: CGFloat = 1.35) -> LaneEdge? {
        let u = before.heading, v = after.heading
        let turn = atan2(u.dx * v.dy - u.dy * v.dx, u.dx * v.dx + u.dy * v.dy)
        guard abs(turn) > 0.001, abs(turn) < .pi - 0.001, before.reversing == after.reversing else { return nil }
        let run = tan(abs(turn) / 2)
        let trim = min(maximumRadius * run, before.length * 0.48, after.length * 0.48)
        return LaneEdge(before.point(at: before.length - trim), after.point(at: trim),
                        heading: u, radius: trim / run, turn: turn, reversing: before.reversing)
    }

    func tangent(at s: CGFloat) -> CGVector {
        guard curvature != 0 else { return heading }
        let angle = s * curvature
        let c = cos(angle), d = sin(angle)
        return CGVector(dx: heading.dx * c - heading.dy * d, dy: heading.dy * c + heading.dx * d)
    }

    func point(at s: CGFloat) -> CGPoint {
        if s >= length { return end }
        if s <= 0 { return start }
        if curvature == 0 { return CGPoint(x: start.x + heading.dx * s, y: start.y + heading.dy * s) }
        let h = tangent(at: s)
        return CGPoint(x: start.x + (h.dy - heading.dy) / curvature, y: start.y - (h.dx - heading.dx) / curvature)
    }

    func z(at s: CGFloat) -> CGFloat { CityBridge.shared.surfaceZ(at: point(at: s)) }
}

struct CityMobilityGraph: Sendable {
    struct Path: Sendable {
        let edges: [LaneEdge]
        let length: CGFloat
        let loops: Bool
        let entryManeuverEnd: CGFloat?

        init(_ route: CityWorldDirector.RouteMetrics, loops: Bool = false, reverseLegs: Int = 0,
             entryRadius: CGFloat? = nil) {
            var legs: [LaneEdge] = []
            for (i, s) in route.segments.enumerated() {
                let leg = LaneEdge(CGPoint(x: s.startX, y: s.startY), CGPoint(x: s.endX, y: s.endY), reversing: i < reverseLegs)
                if let last = legs.last, last.id == leg.id, last.reversing == leg.reversing,
                   abs(last.heading.dx * leg.heading.dy - last.heading.dy * leg.heading.dx) < 1e-8 {
                    legs[legs.count - 1] = LaneEdge(last.start, leg.end, reversing: leg.reversing)
                } else {
                    legs.append(leg)
                }
            }
            let closed = loops && !legs.isEmpty && legs.first?.start == legs.last?.end
            var result: [LaneEdge] = []
            var previous = closed ? legs.last.flatMap { last in legs.first.flatMap { LaneEdge.fillet(last, $0) } } : nil
            let seam = previous
            var length: CGFloat = 0
            var entryManeuverEnd: CGFloat?
            for (i, leg) in legs.enumerated() {
                let radius = (i < 2 ? entryRadius : nil) ?? 1.35
                let next = i + 1 < legs.count ? LaneEdge.fillet(leg, legs[i + 1], maximumRadius: radius) : seam
                let straight = LaneEdge(previous?.end ?? leg.start, next?.start ?? leg.end, reversing: leg.reversing)
                result.append(straight)
                length += straight.length
                if let next {
                    result.append(next)
                    length += next.length
                }
                if i == 1, entryRadius != nil { entryManeuverEnd = length }
                previous = next
            }
            edges = result
            self.length = length
            self.loops = closed
            self.entryManeuverEnd = entryManeuverEnd
        }

        func position(at distance: CGFloat) -> CGPoint {
            var s = distance
            for edge in edges {
                if s <= edge.length { return edge.point(at: s) }
                s -= edge.length
            }
            return edges.last?.end ?? .zero
        }
    }

    let network: CityRoadNetwork
    var closures: CityRoadClosures = .empty

    func path(centerline: [CGPoint]) -> Path? {
        guard closures.isEmpty || !zip(centerline, centerline.dropFirst()).contains(where: { closures.blocks($0, $1) }) else { return nil }
        let lane = network.drivingPath(centerline).inbound
        return lane.length > 0 && closures.permits(lane) ? Path(lane) : nil
    }

    func path(from origin: CGPoint, to target: CGPoint) -> Path? {
        CityRoadNetwork.DrivingRoutes(network: network, origin: origin, closures: closures).path(to: target).flatMap(path(centerline:))
    }

    func permits(_ route: CityRoadNetwork.DrivingPath) -> Bool {
        closures.permits(route.inbound) && closures.permits(route.outbound)
    }

    func parkingPath(_ spot: CityParkingSpot, departing: Bool, from origin: CGPoint?) -> Path? {
        let lane = departing ? spot.route.outbound : spot.route.inbound
        guard let first = lane.segments.first, closures.permits(lane) else { return nil }
        if departing, case .lot = spot.target, lane.segments.count > 1 {
            // Back out away from the exit, then pull forward in the aisle.
            // At the gear change the nose is already aligned with the exit.
            let exit = lane.segments[1]
            let x = first.endX, y = first.endY
            let overshoot: CGFloat = 1.30
            let pivot = (x - (exit.endX - x) / exit.length * overshoot, y - (exit.endY - y) / exit.length * overshoot)
            let points = [(first.startX, first.startY), (x, y), pivot] + lane.segments.dropFirst().map { ($0.endX, $0.endY) }
            return Path(.init(points), reverseLegs: 2)
        }
        guard !departing, let origin else { return Path(lane) }
        // Complete both turns within the berth's longitudinal clearance:
        // the nose sweeps farther ahead at diagonal yaw than when queued.
        let mergeY = origin.y + 0.16
        var points = [(origin.x, origin.y), (origin.x, origin.y + 0.12), (first.startX, mergeY)]
        if first.startY > mergeY { points.append((first.startX, first.startY)) }
        points.append(contentsOf: lane.segments.map { ($0.endX, $0.endY) })
        let merge = CityWorldDirector.RouteMetrics(points)
        return closures.permits(merge) ? Path(merge, entryRadius: 0.12) : nil
    }

    struct LaneIndex {
        private struct Key: Hashable { let id: LaneEdge.ID; let bin: Int }
        private var slots: [Key: (index: Int, station: CGFloat)] = [:]
        private static let pitch = CityScale.Vehicle.sedan.length

        init(_ cars: [CityTrafficParticipant]) {
            slots.reserveCapacity(cars.count)
            for (i, car) in cars.enumerated() where !car.laneID.turn {
                slots[Key(id: car.laneID, bin: Int(floor(car.station / Self.pitch)))] = (i, car.station)
            }
        }

        func leader(of car: CityTrafficParticipant, within distance: CGFloat) -> Int? {
            guard !car.laneID.turn else { return nil }
            let start = Int(floor(car.station / Self.pitch)), end = Int(floor((car.station + distance) / Self.pitch))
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
    static let maxYawRate: CGFloat = 2.4 // radians per second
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
    var yaw: CGFloat? = nil

    var lane: LaneEdge { path.edges[edge] }
    var position: CGPoint { lane.point(at: s) }
    var surfaceZ: CGFloat { lane.z(at: s) }
    var finished: Bool { !path.loops && distance >= path.length }
    var tangent: CGVector { lane.tangent(at: s) }
    var heading: CGVector {
        if let yaw { return CGVector(dx: cos(yaw), dy: sin(yaw)) }
        let h = tangent
        return lane.reversing ? CGVector(dx: -h.dx, dy: -h.dy) : h
    }

    mutating func advance(_ travel: CGFloat, dt: CGFloat? = nil) {
        guard travel > 0, dt.map({ $0 > 0 }) ?? true, !path.edges.isEmpty else { return }
        let initialHeading = dt.map { _ in heading }
        var budget = dt.map { $0 * Self.maxYawRate } ?? .infinity
        var changedGear = false
        var remaining = path.loops && dt == nil ? travel.truncatingRemainder(dividingBy: path.length) : travel
        var moved: CGFloat = 0
        while remaining > 0 {
            let limit = lane.curvature == 0 ? .infinity : budget / abs(lane.curvature)
            let available = lane.length - s
            let step = min(remaining, available, limit)
            s += step
            distance += step
            moved += step
            remaining -= step
            budget = max(0, budget - step * abs(lane.curvature))
            guard step == available else { break }
            let old = lane.reversing
            if edge + 1 < path.edges.count {
                edge += 1
            } else if path.loops {
                edge = 0
                distance = 0
            } else {
                distance = path.length
                unusedTravel = remaining
                break
            }
            s = 0
            if dt != nil, old != lane.reversing {
                changedGear = true
                break
            }
        }
        yaw = nil
        if let dt, let initialHeading {
            let h = heading
            let delta = atan2(initialHeading.dx * h.dy - initialHeading.dy * h.dx,
                              initialHeading.dx * h.dx + initialHeading.dy * h.dy)
            let maxTurn = dt * Self.maxYawRate
            if abs(delta) > maxTurn + 1e-9 {
                yaw = atan2(initialHeading.dy, initialHeading.dx) + min(maxTurn, max(-maxTurn, delta))
            }
            v = finished || changedGear ? 0 : moved / dt
        }
    }

    func pose(ahead travel: CGFloat) -> (position: CGPoint, heading: CGVector) {
        if travel <= 0 { return (position, heading) }
        var cursor = self
        cursor.advance(travel)
        return (cursor.position, cursor.heading)
    }

    var participant: CityTrafficParticipant {
        var speed = path.loops || staging ? cruise : min(cruise, max(0.65, (path.length - distance) * 1.7))
        var reach = -s
        for i in edge..<path.edges.count {
            let leg = path.edges[i]
            if leg.reversing != lane.reversing {
                speed = min(speed, max(0.20, CityTrafficControl.safeSpeed(distance: reach)))
                break
            }
            if leg.curvature != 0 {
                let turningSpeed = Self.maxYawRate / abs(leg.curvature)
                speed = min(speed, reach <= 0.01 ? turningSpeed : CityTrafficControl.safeSpeed(distance: reach, leaderSpeed: turningSpeed))
            }
            reach += leg.length
            if reach > CityTrafficControl.lookahead { break }
        }
        return CityTrafficParticipant(id: id, position: position, heading: heading, length: style.length,
                                      speed: v, cruise: speed, width: style.width,
                                      ahead: pose(ahead: max(v, 1) * CityTrafficControl.conflictHorizon), cursor: self)
    }
}

struct CityVehicleAsset: Identifiable, Equatable, Sendable {
    enum Phase: Equatable, Sendable { case queued, driving, parked, departing, overflow }
    let id: String
    let jobID: String?, plotID: String?
    let phase: Phase
    let position: CGPoint?
    let spot: CityParkingSpot?
}

struct CityEconomy: Sendable {
    var vehicles: [String: CityVehicleAsset] = [:]
}

struct CityParkingLot: Equatable, Sendable {
    struct Stall: Equatable, Sendable {
        let center: CGPoint
        let heading: CGVector
        let rect: CGRect
    }

    let id: String
    let rect: CGRect
    let drivewayRect: CGRect
    let stalls: [Stall]
    let aisleRect: CGRect
    let lampPositions: [CGPoint]
    let treePositions: [CGPoint]
    /// Apron axis at the road centre, sidewalk and lot aisle, respectively.
    let roadAccess: CGPoint
    let sidewalkAccess: CGPoint
    let aisleEntrance: CGPoint
}

struct CityParkingSpot: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case lot(id: String, stall: Int)
        case bay
    }

    let center: CGPoint
    let heading: CGVector
    let target: Target
    let roadAccess: CGPoint
    let walkAccess: CGPoint
    let route: CityRoadNetwork.DrivingPath
    var surfaceZ: CGFloat { CityBridge.shared.surfaceZ(at: center) }

    var footprint: CGRect {
        CityVoxelVehicles.footprint(center: center, heading: heading, style: .serviceTruck)
    }
}

enum CityParkingGeometry {
    static func commuterPaint(_ color: RGB, seed: Int) -> RGB {
        let shade = Double((seed / 10) % 8) * 0.03 - 0.105
        func tint(_ channel: Double) -> Double {
            shade < 0 ? channel * (1 + shade) : channel + (255 - channel) * shade
        }
        return RGB(r: tint(color.r), g: tint(color.g), b: tint(color.b))
    }

    private static let stallPitch = CityScale.Vehicle.serviceTruck.width + 0.50
    private static let stallDepth = CityScale.Vehicle.serviceTruck.length + 0.57
    private static let aisleWidth: CGFloat = 3.2
    private static let landscapedWidth: CGFloat = 1.4
    private static let endSetback: CGFloat = 3.6
    private static let apronWidth: CGFloat = 2.8
    private static var lotDepth: CGFloat { 2 * (stallDepth + landscapedWidth) + aisleWidth }

    /// One lot aligned to the outer cross-street, then room for one more
    /// where a wider neighboring row carries a boulevard along the bay.
    static func lots(
        blocks: [CityBlock], plots: [CityPlot], roads: [CityRoad],
        network: CityRoadNetwork, terrain: CGRect, chasm: CGRect?
    ) -> [CityParkingLot] {
        let asphalt = network.segments.filter { $0.layer != .country }.map(network.asphaltRect(for:))
        let plotRects = plots.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
        let river = CityOccupancy.Polygon(points: CityScape.riverPolygon().map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)
        var lots: [CityParkingLot] = []
        func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
            let overlap = a.intersection(b)
            return !overlap.isNull && overlap.width > 0.000_01 && overlap.height > 0.000_01
        }
        func accept(_ lot: CityParkingLot) -> Bool {
            for rect in [lot.rect, lot.drivewayRect] {
                guard terrain.insetBy(dx: 1, dy: 1).contains(rect), !river.intersects(rect: rect),
                      !CityBridge.natureClearance.intersects(rect),
                      !(chasm?.intersects(rect) ?? false),
                      !plotRects.contains(where: { $0.intersects(rect) }),
                      !asphalt.contains(where: { overlaps($0, rect) }),
                      !lots.contains(where: { $0.rect.intersects(rect) || $0.drivewayRect.intersects(rect) })
                else { return false }
            }
            return true
        }
        let gpuBlocks = blocks.filter { $0.district != .civic }
        let rows = Dictionary(grouping: gpuBlocks, by: { $0.bounds.y })
        for rowY in rows.keys.sorted() {
            guard let row = rows[rowY], let edge = row.max(by: { $0.bounds.x + $0.bounds.w < $1.bounds.x + $1.bounds.w }),
                  let crossStreet = roads.first(where: { road in
                      road.kind == .crossStreet && road.points[0].0 == edge.bounds.x + edge.bounds.w + 3
                          && road.points[0].1 < rowY && road.points[1].1 > rowY
                  }) else { continue }
            let rowDepth = row.map { $0.bounds.d }.max() ?? 0
            guard rowDepth >= lotDepth else { continue }
            let roadX = crossStreet.points[0].0
            let x = roadX + crossStreet.halfWidth + CityRoadNetwork.sidewalkWidth(forHalf: crossStreet.halfWidth) + 1.5
            let width = min(34, max(21, 17 + rowDepth * 0.36))
            let available = terrain.maxX - x - 1
            guard available >= 20 else { continue }
            let rect = CGRect(x: x, y: rowY + (rowDepth - lotDepth) / 2, width: min(width, available), height: lotDepth)
            let west = makeLot(id: "parking-\(edge.id)-west", rect: rect, roadAccess: CGPoint(x: roadX, y: rect.midY),
                               half: crossStreet.halfWidth, side: .west)
            guard accept(west) else { continue }
            lots.append(west)

            // Smaller frontages need just one lot; generous bays can fit a
            // second module if it can actually reach one of their boulevards.
            guard rowDepth >= 24 else { continue }
            let extraX = rect.maxX + 4
            let extraWidth = min(width, terrain.maxX - extraX - 1)
            guard extraWidth >= 20 else { continue }
            for side in [DriveSide.north, .south] {
                let roadY = side == .north ? crossStreet.points[0].1 : crossStreet.points[1].1
                guard let boulevard = roads.first(where: { road in
                    road.kind == .boulevard && road.points[0].1 == roadY && road.points[1].1 == roadY
                        && road.points[1].0 >= extraX + apronWidth + 2
                }) else { continue }
                let extraY = side == .north ? rowY + 1 : rowY + rowDepth - lotDepth - 1
                let extra = CGRect(x: extraX, y: extraY, width: extraWidth, height: lotDepth)
                let access = CGPoint(x: extra.minX + endSetback / 2, y: roadY)
                let lot = makeLot(id: "parking-\(edge.id)-boulevard", rect: extra, roadAccess: access,
                                  half: boulevard.halfWidth, side: side)
                if accept(lot) { lots.append(lot); break }
            }
        }
        return lots
    }

    private enum DriveSide { case west, north, south }

    private static func makeLot(id: String, rect: CGRect, roadAccess: CGPoint, half: CGFloat, side: DriveSide) -> CityParkingLot {
        let aisle = CGRect(x: rect.minX, y: rect.midY - aisleWidth / 2, width: rect.width, height: aisleWidth)
        let driveway: CGRect, sidewalk: CGPoint, entrance: CGPoint
        switch side {
        case .west:
            let edge = roadAccess.x + half
            driveway = CGRect(x: edge, y: rect.midY - apronWidth / 2, width: rect.minX - edge, height: apronWidth)
            sidewalk = CGPoint(x: edge + CityRoadNetwork.landingOffset, y: roadAccess.y)
            entrance = CGPoint(x: rect.minX, y: rect.midY)
        case .north, .south:
            let direction: CGFloat = side == .north ? 1 : -1
            let edge = roadAccess.y + direction * half
            let lotEdge = side == .north ? rect.minY : rect.maxY
            driveway = CGRect(x: roadAccess.x - apronWidth / 2, y: min(edge, lotEdge), width: apronWidth, height: abs(lotEdge - edge))
            sidewalk = CGPoint(x: roadAccess.x, y: edge + direction * CityRoadNetwork.landingOffset)
            entrance = CGPoint(x: roadAccess.x, y: rect.midY)
        }
        let columns = Int((rect.width - endSetback * 2) / stallPitch)
        let start = rect.midX - CGFloat(columns) * stallPitch / 2
        var stalls: [CityParkingLot.Stall] = []
        for direction: CGFloat in [-1, 1] {
            let rowEdge = rect.midY + direction * aisleWidth / 2
            for column in 0..<columns {
                let x = start + CGFloat(column) * stallPitch
                let y = rowEdge + direction * stallDepth / 2
                stalls.append(.init(center: CGPoint(x: x + stallPitch / 2, y: y), heading: CGVector(dx: 0, dy: direction),
                                    rect: CGRect(x: x, y: y - stallDepth / 2, width: stallPitch, height: stallDepth)))
            }
        }
        let north = rect.minY + landscapedWidth / 2, south = rect.maxY - landscapedWidth / 2
        let lamps = [CGPoint(x: rect.minX + 4, y: north), CGPoint(x: rect.midX, y: south),
                     CGPoint(x: rect.maxX - 4, y: north)]
        let trees = [CGPoint(x: rect.minX + 4, y: south), CGPoint(x: rect.midX, y: north),
                     CGPoint(x: rect.maxX - 4, y: south)]
        return CityParkingLot(id: id, rect: rect, drivewayRect: driveway, stalls: stalls, aisleRect: aisle,
                              lampPositions: lamps, treePositions: trees, roadAccess: roadAccess,
                              sidewalkAccess: sidewalk, aisleEntrance: entrance)
    }

    static func stalls(in lots: [CityParkingLot], routes: CityRoadNetwork.DrivingRoutes) -> [CityParkingSpot] {
        lots.flatMap { lot -> [CityParkingSpot] in
            guard let road = routes.path(to: lot.roadAccess) else { return [] }
            return lot.stalls.enumerated().map { index, stall in
                let aisle = CGPoint(x: stall.center.x, y: lot.aisleRect.midY)
                let route = routes.network.drivingPath(routes.withBridgeApproach(road), parkingApproach: [lot.aisleEntrance, aisle, stall.center])
                return CityParkingSpot(center: stall.center, heading: stall.heading, target: .lot(id: lot.id, stall: index),
                                       roadAccess: lot.roadAccess, walkAccess: aisle, route: route)
            }
        }
    }

    static func bays(network: CityRoadNetwork, lots: [CityParkingLot], routes: CityRoadNetwork.DrivingRoutes,
                     chasm: CGRect?) -> [CityParkingSpot] {
        let vehicle = CityScale.Vehicle.serviceTruck
        let turningRadius = CityScale.Vehicle.maximumTurningRadius
        let pullLength = vehicle.length * 1.75
        // Another parked body cannot lie in the sweep, even if every bay is full.
        let pitch = pullLength + turningRadius + vehicle.length / 2 + 0.10
        let bend: [(along: CGFloat, across: CGFloat)] = [(0.26, 0.14), (0.53, 0.66), (0.71, 0.845), (0.99, 1), (1, 1)]
        let crossings = network.crosswalks.map { $0.band.insetBy(dx: -0.45, dy: -0.45) }
        let junctions = network.intersections.map { $0.conflictBox.insetBy(dx: -1, dy: -1) }
        let aprons = lots.map { $0.drivewayRect.insetBy(dx: -0.9, dy: -0.9) }
        var bays: [CityParkingSpot] = []
        var directed = routes
        for segment in network.segments where segment.layer == .city && segment.hasSidewalks && segment.half >= 2.5 {
            let horizontal = segment.isHorizontal
            let lo = segment.range.lowerBound, hi = segment.range.upperBound
            let clearance = pullLength + turningRadius
            guard hi - lo >= 2 * clearance else { continue }
            let lane = CityRoadNetwork.rightLaneBounds(half: segment.half, marking: segment.marking)
            let curbReach = segment.half - vehicle.width / 2 - 0.22
            guard curbReach - vehicle.width / 2 >= lane.upperBound + 0.07 else { continue }
            let laneReach = (lane.lowerBound + lane.upperBound) / 2
            for side: CGFloat in [-1, 1] {
                let reach = side * curbReach
                let direction = horizontal ? side : -side
                let heading = horizontal ? CGVector(dx: direction, dy: 0) : CGVector(dx: 0, dy: direction)
                let point = segment.point(along:offset:)
                for along in stride(from: lo + clearance, through: hi - clearance, by: pitch) {
                    let center = point(along, reach)
                    let access = point(along - direction * pullLength, 0)
                    let exit = point(along + direction * pullLength, 0)
                    let a = point(along - clearance, side * (laneReach - turningRadius))
                    let b = point(along + clearance, side * segment.half)
                    let maneuver = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                          width: abs(b.x - a.x), height: abs(b.y - a.y))
                    guard !CityBridge.natureClearance.intersects(maneuver),
                          !(chasm?.intersects(maneuver) ?? false),
                          !crossings.contains(where: { $0.intersects(maneuver) }),
                          !junctions.contains(where: { $0.intersects(maneuver) }),
                          !aprons.contains(where: { $0.intersects(maneuver) }),
                          let road = directed.path(to: access, approachedAlong: heading),
                          let outbound = directed.path(to: exit, approachedAlong: CGVector(dx: -heading.dx, dy: -heading.dy))
                    else { continue }
                    // Feather back to a curb-parallel heading before reaching
                    // the berth, so the long nose never swings over the sidewalk.
                    func approach(from sign: CGFloat) -> [CGPoint] {
                        bend.map {
                            point(along + sign * direction * (1 - $0.along) * pullLength,
                                  side * (laneReach + (curbReach - laneReach) * $0.across))
                        }
                    }
                    let route = network.drivingPath(routes.withBridgeApproach(road), parkingApproach: approach(from: -1),
                                                    outboundCenterline: routes.withBridgeApproach(outbound),
                                                    outboundApproach: approach(from: 1))
                    let sidewalk = point(along, side * (segment.half + CityRoadNetwork.landingOffset))
                    bays.append(.init(center: center, heading: heading, target: .bay, roadAccess: access,
                                      walkAccess: sidewalk, route: route))
                }
            }
        }
        return bays
    }
}

private extension CityRoadNetwork.Intersection {
    var conflictBox: CGRect {
        CGRect(x: point.x - verticalHalf, y: point.y - horizontalHalf, width: 2 * verticalHalf, height: 2 * horizontalHalf)
    }
}

/// Signals, STOP signs and stop bars derived from the road network's own
/// intersections, plus the right-of-way rules every road vehicle obeys.
/// Nothing here is authored per map: both fixtures read the same rules.
struct CityTrafficControl: Sendable {
    enum Kind: Sendable, Equatable { case signal, stopSign }

    enum Axis: Sendable, Equatable { case northSouth, eastWest }

    /// One signal cycle. Each green belongs to one travel axis and to the
    /// crosswalks walked parallel to it.
    enum Phase: Sendable, Equatable, CaseIterable {
        case nsGreen, nsYellow, allRed1, ewGreen, ewYellow, allRed2

        var duration: Double {
            switch self {
            case .nsGreen, .ewGreen: CityTrafficControl.greenDuration
            case .nsYellow, .ewYellow: CityTrafficControl.yellowDuration
            case .allRed1, .allRed2: CityTrafficControl.allRedDuration
            }
        }

        func aspect(for axis: Axis) -> Aspect {
            switch (self, axis) {
            case (.nsGreen, .northSouth), (.ewGreen, .eastWest): .green
            case (.nsYellow, .northSouth), (.ewYellow, .eastWest): .yellow
            default: .red
            }
        }

        /// Pedestrians may step off the curb only on their axis's green.
        func walks(_ axis: Axis) -> Bool { aspect(for: axis) == .green }
    }

    enum Aspect: Sendable, Equatable { case green, yellow, red }

    /// One controlled intersection.
    struct Control: Sendable, Equatable {
        let intersection: CityRoadNetwork.Intersection
        let kind: Kind
        /// Seconds added to the shared clock: a small hashed stagger.
        let phaseOffset: Double
        /// For STOP control, the through road that never stops.
        let majorAxis: Axis?
        /// Indices into `approaches`.
        let approaches: [Int]
    }

    /// One incoming lane approach and its painted stop bar.
    struct Approach: Sendable, Equatable {
        let control: Int
        /// Unit travel direction toward the intersection.
        let direction: CGVector
        /// Half-width of the road this approach drives on.
        let roadHalf: CGFloat
        /// Half-width of the road it is about to cross.
        let crossHalf: CGFloat
        /// Center of the stop bar and its offset from the road axis.
        let stopLine: CGPoint
        let laneOffset: CGFloat
        /// World rect of the painted bar across the right-hand travel strip.
        let bar: CGRect
        /// True for STOP-controlled minor approaches.
        let stopSign: Bool

        var axis: Axis { direction.dx != 0 ? .eastWest : .northSouth }
        /// Driver's right in world space (y grows south).
        var right: CGVector { CGVector(dx: -direction.dy, dy: direction.dx) }

        /// Sidewalk point beside the bar on the driver's right: the STOP
        /// sign's preferred post position.
        var curbsideBeforeBar: CGPoint {
            let reach = roadHalf + CityRoadNetwork.sidewalkWidth(forHalf: roadHalf) * 0.5
            let center = CGPoint(x: stopLine.x - right.dx * laneOffset, y: stopLine.y - right.dy * laneOffset)
            return CGPoint(x: center.x + right.dx * reach, y: center.y + right.dy * reach)
        }

        /// Far-right sidewalk corner past the intersection: the signal mast's
        /// preferred position, its arm reaching back over this lane.
        func farRightCorner(of point: CGPoint) -> CGPoint {
            let along = crossHalf + CityScale.sidewalkWidth * 0.5
            let across = roadHalf + CityScale.sidewalkWidth * 0.5
            return CGPoint(x: point.x + direction.dx * along + right.dx * across,
                           y: point.y + direction.dy * along + right.dy * across)
        }
    }

    static let greenDuration = 7.0
    static let yellowDuration = 1.6
    static let allRedDuration = 0.6
    static var cycle: Double { 2 * (greenDuration + yellowDuration + allRedDuration) }
    /// Largest per-intersection stagger of the shared clock.
    static let maximumStagger = 2.4

    static let stopBarWidth: CGFloat = 0.16
    /// Clear asphalt between the zebra's near edge and the stop bar.
    static let stopBarGap: CGFloat = 0.12
    /// Asphalt a stopped car leaves between its front bumper and the bar.
    static let stopBarClearance: CGFloat = 0.06

    /// Distance from the intersection center to the stop bar's center line.
    static func stopDistance(crossHalf: CGFloat) -> CGFloat {
        crossHalf + CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2 + stopBarGap + stopBarWidth / 2
    }

    struct CrosswalkGate: Sendable, Equatable {
        let control: Int
        let axis: Axis
    }

    let controls: [Control]
    let approaches: [Approach]
    /// Parallel to the network's crosswalks: the signal and axis that gate
    /// each walk, nil for uncontrolled crossings.
    let crosswalkSignals: [CrosswalkGate?]
    let crosswalks: [CityRoadNetwork.Crosswalk]
    private let gateIndex: [Tile: [Gate]]
    private let zebraIndex: [Tile: [Int]]

    struct Tile: Hashable, Sendable {
        static let pitch: CGFloat = 12
        let x: Int
        let y: Int

        init(_ p: CGPoint) {
            x = Int(floor(p.x / Self.pitch))
            y = Int(floor(p.y / Self.pitch))
        }

        static func covering(_ bounds: CGRect, _ visit: (Tile) -> Void) {
            let low = Tile(bounds.origin), high = Tile(CGPoint(x: bounds.maxX, y: bounds.maxY))
            for y in low.y...high.y {
                for x in low.x...high.x { visit(Tile(x: x, y: y)) }
            }
        }

        init(x: Int, y: Int) { self.x = x; self.y = y }
    }

    /// Through lanes at a minor-road STOP do not get painted bars, but
    /// still participate in the same conflict-box reservation.
    struct Gate: Sendable {
        let control: Int
        let approach: Int?
        let direction: CGVector
        let roadHalf: CGFloat
        let setback: CGFloat
    }

    static let empty = CityTrafficControl(network: .empty)

    var signalCount: Int { controls.lazy.filter { $0.kind == .signal }.count }
    var stopApproachCount: Int { approaches.lazy.filter(\.stopSign).count }
    var stopSignCount: Int { controls.lazy.filter { $0.kind == .stopSign }.count }

    init(network: CityRoadNetwork) {
        let epsilon: CGFloat = 1e-4
        let segments = network.segments.filter { $0.isHorizontal || $0.isVertical }
        let directions = [CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1), CGVector(dx: 0, dy: -1)]
        var controls: [Control] = []
        var approaches: [Approach] = []
        junctions: for intersection in network.intersections {
            let p = intersection.point
            // West, east, north and south arm records.
            var arms = [(reach: CGFloat, road: CityRoadNetwork.Segment?)](repeating: (0, nil), count: 4)
            for road in segments {
                let place = road.station(p), lo = road.range.lowerBound, hi = road.range.upperBound
                guard place >= lo - epsilon, place <= hi + epsilon, abs(road.cross(p) - road.cross(road.a)) < epsilon else { continue }
                guard road.layer == .city else { continue junctions }
                let arm = road.isHorizontal ? 0 : 2
                if place - lo > arms[arm].reach { arms[arm] = (place - lo, road) }
                if hi - place > arms[arm + 1].reach { arms[arm + 1] = (hi - place, road) }
            }
            let h = intersection.horizontalHalf, v = intersection.verticalHalf
            let wide = CityRoadNetwork.crosswalkMinimumHalfWidth
            let usable = arms.indices.filter {
                arms[$0].reach >= Self.stopDistance(crossHalf: $0 < 2 ? v : h) + 0.6 && arms[$0].road?.hasSidewalks == true
            }
            let kind: Kind
            let major: Axis?
            if h >= wide, v >= wide, usable.count >= 3 {
                kind = .signal
                major = nil
            } else if min(h, v) < wide, max(h, v) >= wide {
                let majorAxis: Axis = h >= wide ? .eastWest : .northSouth
                guard usable.contains(where: { ($0 < 2) != (majorAxis == .eastWest) }),
                      arms.indices.contains(where: { arms[$0].reach > 0 && ($0 < 2) == (majorAxis == .eastWest) }) else { continue }
                kind = .stopSign
                major = majorAxis
            } else {
                continue
            }
            let controlIndex = controls.count
            var owned: [Int] = []
            for index in usable {
                let direction = directions[index]
                let axis: Axis = index < 2 ? .eastWest : .northSouth
                if kind == .stopSign, axis == major { continue }
                let road = arms[index].road!
                let roadHalf = road.half
                let crossHalf = index < 2 ? v : h
                let distance = Self.stopDistance(crossHalf: crossHalf)
                let right = CGVector(dx: -direction.dy, dy: direction.dx)
                let barCenter = CGPoint(x: p.x - direction.dx * distance, y: p.y - direction.dy * distance)
                let lane = CityRoadNetwork.rightLaneBounds(half: roadHalf, marking: road.marking)
                let laneMid = (lane.lowerBound + lane.upperBound) / 2
                let stopLine = CGPoint(x: barCenter.x + right.dx * laneMid, y: barCenter.y + right.dy * laneMid)
                let thickness = Self.stopBarWidth, span = lane.upperBound - lane.lowerBound
                let width = index < 2 ? thickness : span, height = index < 2 ? span : thickness
                let bar = CGRect(x: stopLine.x - width / 2, y: stopLine.y - height / 2, width: width, height: height)
                owned.append(approaches.count)
                approaches.append(Approach(control: controlIndex, direction: direction, roadHalf: roadHalf,
                                           crossHalf: crossHalf, stopLine: stopLine, laneOffset: laneMid, bar: bar,
                                           stopSign: kind == .stopSign))
            }
            guard !owned.isEmpty else { continue }
            let key = "traffic-signal:\(Int((p.x * 100).rounded())):\(Int((p.y * 100).rounded()))"
            controls.append(Control(intersection: intersection, kind: kind,
                                    phaseOffset: CityWorldDirector.unitSeed(key) * Self.maximumStagger,
                                    majorAxis: major, approaches: owned))
        }
        self.controls = controls
        self.approaches = approaches
        crosswalks = network.crosswalks
        var gates: [Tile: [Gate]] = [:]
        for (i, junction) in controls.enumerated() {
            let box = junction.intersection
            var arms = junction.approaches.map { index in
                let a = approaches[index]
                return Gate(control: i, approach: index, direction: a.direction, roadHalf: a.roadHalf,
                            setback: Self.stopDistance(crossHalf: a.crossHalf))
            }
            if let axis = junction.majorAxis {
                for sign: CGFloat in [-1, 1] {
                    let ew = axis == .eastWest
                    arms.append(Gate(control: i, approach: nil,
                                     direction: CGVector(dx: ew ? sign : 0, dy: ew ? 0 : sign),
                                     roadHalf: ew ? box.horizontalHalf : box.verticalHalf,
                                     setback: Self.stopDistance(crossHalf: ew ? box.verticalHalf : box.horizontalHalf)))
                }
            }
            let reach = Self.lookahead + max(box.horizontalHalf, box.verticalHalf) + 4
            Tile.covering(CGRect(origin: box.point, size: .zero).insetBy(dx: -reach, dy: -reach)) {
                gates[$0, default: []].append(contentsOf: arms)
            }
        }
        gateIndex = gates
        var stripes: [Tile: [Int]] = [:]
        for (index, crossing) in network.crosswalks.enumerated() {
            Tile.covering(crossing.band.insetBy(dx: -0.12, dy: -0.12)) { stripes[$0, default: []].append(index) }
        }
        zebraIndex = stripes
        crosswalkSignals = network.crosswalks.map { crosswalk in
            let horizontal = crosswalk.crossesHorizontal
            for gate in gates[Tile(crosswalk.center)] ?? [] {
                let index = gate.control, control = controls[index]
                guard control.kind == .signal else { continue }
                let p = control.intersection.point
                let dx = abs(crosswalk.center.x - p.x), dy = abs(crosswalk.center.y - p.y)
                let half = horizontal ? control.intersection.verticalHalf : control.intersection.horizontalHalf
                if (horizontal ? dy : dx) < epsilon,
                   abs((horizontal ? dx : dy) - half - CityRoadNetwork.crosswalkSetback) < 0.01 {
                    return CrosswalkGate(control: index, axis: horizontal ? .northSouth : .eastWest)
                }
            }
            return nil
        }
    }

    // MARK: - Clock

    static func phase(atCycleTime time: Double) -> Phase {
        var t = CityWorldDirector.positiveRemainder(time, cycle)
        for phase in Phase.allCases {
            if t < phase.duration { return phase }
            t -= phase.duration
        }
        return .allRed2
    }

    func phase(for controlIndex: Int, at date: Date) -> Phase {
        Self.phase(atCycleTime: date.timeIntervalSinceReferenceDate + controls[controlIndex].phaseOffset)
    }

    /// The light an approach shows; STOP approaches always read red.
    func aspect(forApproach index: Int, at date: Date) -> Aspect {
        let approach = approaches[index]
        guard !approach.stopSign else { return .red }
        return phase(for: approach.control, at: date).aspect(for: approach.axis)
    }

    /// Whether a walker may start across crosswalk `index` now. Uncontrolled
    /// crossings always allow it; drivers yield there instead.
    func walkAllowed(crosswalk index: Int, at date: Date) -> Bool {
        guard crosswalkSignals.indices.contains(index), let gate = crosswalkSignals[index] else { return true }
        return phase(for: gate.control, at: date).walks(gate.axis)
    }

    private func gateAhead(of car: CityTrafficParticipant) -> (gate: Gate, gap: CGFloat)? {
        var best: (gate: Gate, gap: CGFloat)?
        guard car.cursor?.lane.reversing != true, let gates = gateIndex[Tile(car.position)] else { return nil }
        for gate in gates {
            let d = gate.direction
            guard car.heading.dx * d.dx + car.heading.dy * d.dy > 0.92 else { continue }
            let center = controls[gate.control].intersection.point
            let dx = center.x - car.position.x, dy = center.y - car.position.y
            let lateral = dx * d.dy - dy * d.dx
            guard lateral > 0.02, lateral < gate.roadHalf + 0.15 else { continue }
            let gap = dx * d.dx + dy * d.dy - gate.setback - Self.stopBarWidth / 2 - Self.stopBarClearance - car.length / 2
            guard gap >= -0.05, gap < Self.lookahead, gap < (best?.gap ?? .infinity) else { continue }
            // Do not queue for a light after the turn into our own driveway.
            if let cursor = car.cursor, gap > 0 {
                let future = cursor.pose(ahead: gap)
                if future.heading.dx * d.dx + future.heading.dy * d.dy < 0.9 { continue }
            }
            best = (gate, max(0, gap))
        }
        return best
    }
}

// MARK: - Walk signals

extension CityTrafficControl {
    /// One signalized zebra on a walking route, as distances along it.
    struct WalkCrossing: Sendable, Equatable {
        let start: CGFloat
        let end: CGFloat
        let crosswalk: Int
    }

    /// Distance short of the zebra's edge where a walker waits on the curb.
    static let curbWait: CGFloat = 0.12

    /// Where a walking polyline enters and leaves each signalized zebra band.
    /// A route that begins on a zebra is already crossing it.
    func walkCrossings(along points: [CGPoint]) -> [WalkCrossing] {
        guard points.count > 1, crosswalkSignals.contains(where: { $0 != nil }) else { return [] }
        var result: [WalkCrossing] = []
        var travelled: CGFloat = 0
        var onZebraAtStart: Int?
        for (a, b) in zip(points, points.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            defer { travelled += length }
            guard length > 0.000_001 else { continue }
            let span = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(dx), height: abs(dy))
            for (index, gate) in crosswalkSignals.enumerated() where gate != nil {
                let band = crosswalks[index].band
                guard span.insetBy(dx: -0.01, dy: -0.01).intersects(band) else { continue }
                // Liang-Barsky clip of the segment against the band.
                var t0: CGFloat = 0, t1: CGFloat = 1
                var inside = true
                for (p, q) in [(-dx, a.x - band.minX), (dx, band.maxX - a.x), (-dy, a.y - band.minY), (dy, band.maxY - a.y)] {
                    if abs(p) < 0.000_001 {
                        if q < 0 { inside = false; break }
                    } else {
                        let r = q / p
                        if p < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
                    }
                }
                guard inside, t1 - t0 > 0.000_001 else { continue }
                let start = travelled + t0 * length, end = travelled + t1 * length
                let continues = result.last.map { $0.crosswalk == index && abs($0.end - start) < 0.01 } ?? false
                if !continues, start <= 0.001 || (t0 < 0.000_001 && onZebraAtStart == index) {
                    onZebraAtStart = index
                    continue
                }
                if continues, let last = result.last {
                    result[result.count - 1] = WalkCrossing(start: last.start, end: end, crosswalk: index)
                } else {
                    result.append(WalkCrossing(start: start, end: end, crosswalk: index))
                }
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Seconds from `date` until crosswalk `index` shows walk; 0 when it
    /// already does or is uncontrolled.
    func secondsUntilWalk(crosswalk index: Int, at date: Date) -> TimeInterval {
        guard crosswalkSignals.indices.contains(index), let gate = crosswalkSignals[index],
              !walkAllowed(crosswalk: index, at: date) else { return 0 }
        let cycleTime = CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate + controls[gate.control].phaseOffset, Self.cycle)
        let greenStart = gate.axis == .northSouth ? 0 : Self.cycle / 2
        return CityWorldDirector.positiveRemainder(greenStart - cycleTime, Self.cycle)
    }

    /// Walks `travelled` toward `length` at `speed` for `time` seconds ending
    /// at `end`, waiting on the curb before each zebra in `crossings[next...]`
    /// until its walk shows. A walker on a zebra always finishes it. Returns
    /// the seconds left over after reaching `length` (0 if still walking) and
    /// whether the walker is standing at a curb.
    func walk(_ crossings: [WalkCrossing], next: inout Int, travelled: inout CGFloat, length: CGFloat,
              speed: CGFloat, time: TimeInterval, endingAt end: Date) -> (leftover: TimeInterval, waiting: Bool) {
        var remaining = time
        while true {
            let crossing = crossings.indices.contains(next) ? crossings[next] : nil
            let target = crossing.map { max(travelled, $0.start - Self.curbWait) } ?? length
            let needed = Double(max(0, target - travelled) / speed)
            guard needed <= remaining else {
                travelled += speed * CGFloat(remaining)
                return (0, false)
            }
            travelled = target
            remaining -= needed
            guard let crossing else { return (remaining, false) }
            // The walk must still show when the walker reaches the zebra.
            let now = end.addingTimeInterval(-remaining)
            let lead = Double(max(0, crossing.start - travelled) / speed)
            var wait = secondsUntilWalk(crosswalk: crossing.crosswalk, at: now)
            if wait == 0, !walkAllowed(crosswalk: crossing.crosswalk, at: now.addingTimeInterval(lead)) {
                wait = lead + secondsUntilWalk(crosswalk: crossing.crosswalk, at: now.addingTimeInterval(lead))
            }
            guard wait < remaining || wait == 0 else { return (0, true) }
            remaining -= wait
            next += 1
        }
    }
}

// MARK: - Right of way

/// One road vehicle as the right-of-way rules see it for a single step.
struct CityTrafficParticipant: Sendable {
    let id: String
    let position: CGPoint
    /// Unit travel direction.
    let heading: CGVector
    let length: CGFloat
    var speed: CGFloat
    /// Free-flow speed on an empty road.
    let cruise: CGFloat
    var width: CGFloat = CityScale.Vehicle.sedan.width
    /// Pose along the vehicle's own route `conflictHorizon` seconds ahead at
    /// `max(speed, 1)`; nil means straight ahead.
    var ahead: (position: CGPoint, heading: CGVector)?
    var cursor: VehicleAgent? = nil

    var laneID: LaneEdge.ID { cursor?.lane.id ?? .init(position, heading) }
    var station: CGFloat { cursor.map { $0.lane.origin + $0.s } ?? (position.x * heading.dx + position.y * heading.dy) }

    func pose(ahead distance: CGFloat) -> (position: CGPoint, heading: CGVector) {
        if let cursor { return cursor.pose(ahead: distance) }
        return (CGPoint(x: position.x + heading.dx * distance, y: position.y + heading.dy * distance), heading)
    }
}

/// Per-vehicle rule memory carried between steps.
struct CityTrafficMemory: Sendable, Equatable {
    /// STOP approach the vehicle is waiting at, and how long it has stood.
    var stopApproach: Int?
    var waited: Double = 0
    var braking = false
    var brakeHold: Double = 0
}

extension CityTrafficControl {
    enum HoldReason: Sendable, Equatable { case signal, stopSign, pedestrian, leader, rubble, ufo }

    struct Decision: Sendable, Equatable {
        var target: CGFloat
        var reason: HoldReason?
        var travelLimit: CGFloat = .infinity

        mutating func stop(in gap: CGFloat, for reason: HoldReason, leaderSpeed: CGFloat = 0) {
            travelLimit = min(travelLimit, max(0, gap))
            let safe = CityTrafficControl.safeSpeed(distance: gap, leaderSpeed: leaderSpeed)
            if safe < target { target = safe; self.reason = reason }
        }
    }

    /// Comfortable deceleration used to plan stops, and the hard limit.
    static let comfortBrake: CGFloat = 3.2
    static let hardBrake: CGFloat = 9
    static let acceleration: CGFloat = 2.4
    static let lookahead: CGFloat = 7
    static let stopSignDwell: Double = 1.0

    /// Seed part of the initial demand in the approach queues that an
    /// already-running city would have. Stay on the driver's own directed
    /// route, stagger by free-flow headway and leave the box and zebra free.
    func seedApproach(_ driver: inout VehicleAgent, ordinal: Int) {
        guard !controls.isEmpty else { return }
        let largest = CityScale.Vehicle.serviceTruck.length
        let pitch = Self.followingGap(leaderLength: largest, followerLength: largest)
        let back = driver.style.length / 2 + 1.5 + CGFloat(ordinal % 5) * (pitch + 0.7)
        for offset in controls.indices {
            let junction = controls[(ordinal + offset) % controls.count]
            guard junction.kind == .signal else { continue }
            var prefix: CGFloat = 0
            for edge in driver.path.edges {
                defer { prefix += edge.length }
                guard edge.curvature == 0 else { continue }
                for index in junction.approaches {
                    let arm = approaches[index]
                    let d = arm.direction
                    guard edge.heading.dx * d.dx + edge.heading.dy * d.dy > 0.999 else { continue }
                    let dx = arm.stopLine.x - edge.start.x, dy = arm.stopLine.y - edge.start.y
                    let station = dx * d.dx + dy * d.dy
                    guard station >= back, station < edge.length, abs(dx * d.dy - dy * d.dx) < arm.roadHalf / 2 else { continue }
                    let delta = prefix + station - back - driver.distance
                    driver.advance(delta < 0 ? delta + driver.path.length : delta)
                    return
                }
            }
        }
    }

    /// Curiosity never strands a vehicle in an intersection or on a zebra.
    func canPauseForUFO(_ car: CityTrafficParticipant) -> Bool {
        let margin = max(car.length, car.width) / 2 + car.speed * car.speed / (2 * Self.hardBrake) + 0.25
        return !controls.indices.contains { box($0, margin: margin).contains(car.position) }
            && !crosswalks.contains { $0.band.insetBy(dx: -margin, dy: -margin).contains(car.position) }
    }
    /// Top speed for commute cars: a little above ambient cruise (2.2–4.2)
    /// and low enough to stop comfortably for anything seen within
    /// `lookahead` (sqrt(2 · 3.2 · 7) ≈ 6.7).
    static let commuteCruise: CGFloat = 6
    /// Center-to-center following distance for two vehicle lengths.
    static func followingGap(leaderLength: CGFloat, followerLength: CGFloat) -> CGFloat {
        (leaderLength + followerLength) / 2 + 0.3
    }

    /// Largest speed that still stops within `distance` at comfortable braking,
    /// arriving at `leaderSpeed` when following a moving vehicle.
    static func safeSpeed(distance: CGFloat, leaderSpeed: CGFloat = 0) -> CGFloat {
        guard distance > 0.01 else { return 0 }
        return sqrt(leaderSpeed * leaderSpeed + 2 * comfortBrake * distance)
    }

    /// Walkers inside a crosswalk band, by crosswalk index.
    func crosswalkOccupancy(_ walkers: [CGPoint]) -> [(crosswalk: Int, walker: CGPoint)] {
        guard !walkers.isEmpty else { return [] }
        var result: [(Int, CGPoint)] = []
        for walker in walkers {
            guard let candidates = zebraIndex[Tile(walker)] else { continue }
            for i in candidates where crosswalks[i].band.insetBy(dx: -0.12, dy: -0.12).contains(walker) {
                result.append((i, walker))
            }
        }
        return result
    }

    /// Resolve requests as a batch, independent of array/dictionary order.
    /// Only the winning car occupies a box, and it owns no downstream box.
    /// A blocked outlet never joins the eligible set or holds a reservation.
    struct Reservations {
        fileprivate struct Owner {
            let id: String
            let direction: CGVector
            let entry: CGPoint
            let entryGap: CGFloat
        }
        fileprivate var owners: [Int: Owner] = [:]
        fileprivate var since: [String: (control: Int, date: Date)] = [:]

        func owner(at control: Int) -> String? { owners[control]?.id }
    }

    private struct Request {
        let driver: Int
        let gate: Gate
        let gap: CGFloat
        let since: Date
    }

    /// Local broad phase for crossing and turning bodies. Longitudinal
    /// headway is handled separately by LaneIndex, never by all-pairs scans.
    struct Neighborhood {
        private var tiles: [Tile: [Int]] = [:]

        mutating func insert(_ index: Int, at p: CGPoint) {
            tiles[Tile(p), default: []].append(index)
        }

        func contains(near p: CGPoint, radius: CGFloat, _ matches: (Int) -> Bool) -> Bool {
            let lo = Tile(CGPoint(x: p.x - radius, y: p.y - radius))
            let hi = Tile(CGPoint(x: p.x + radius, y: p.y + radius))
            for y in lo.y...hi.y {
                for x in lo.x...hi.x {
                    if let local = tiles[Tile(x: x, y: y)], local.contains(where: matches) { return true }
                }
            }
            return false
        }
    }

    private func box(_ index: Int, margin: CGFloat) -> CGRect {
        controls[index].intersection.conflictBox.insetBy(dx: -margin, dy: -margin)
    }

    private func clearExit(_ request: Request, cars: [CityTrafficParticipant], nearby: Neighborhood,
                           occupied: [(crosswalk: Int, walker: CGPoint)]) -> Bool {
        let car = cars[request.driver]
        let junction = request.gate.control
        let center = controls[junction].intersection.point
        let crossing = box(junction, margin: 0.1)
        let farZebra = CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2
        let clearance = box(junction, margin: farZebra + hypot(car.length, car.width) / 2 + 0.06)
        // Follow the actual turn, not the incoming heading projected
        // straight through a corner. Check for a full car-length of space
        // after the far zebra, including the rear of a standing queue.
        var d = request.gap + request.gate.setback + car.length / 2
        var exit = car.pose(ahead: d)
        let maximum = d + clearance.width + clearance.height
        while clearance.contains(exit.position), d < maximum {
            d += 0.4
            exit = car.pose(ahead: d)
        }
        if nearby.contains(near: center, radius: max(clearance.width, clearance.height) + 3, { index in
            guard index != request.driver else { return false }
            let other = cars[index]
            if Self.bodiesOverlap(center, CGVector(dx: 1, dy: 0), crossing.width, crossing.height,
                                  other.position, other.heading, other.length, other.width) { return true }
            let dx = other.position.x - exit.position.x, dy = other.position.y - exit.position.y
            let lateral = abs(dx * exit.heading.dy - dy * exit.heading.dx)
            let along = dx * exit.heading.dx + dy * exit.heading.dy
            let headway = Self.followingGap(leaderLength: other.length, followerLength: car.length)
            return lateral < (car.width + other.width) / 2 + 0.06 && abs(along) < headway
        }) { return false }
        return !occupied.contains { clearance.contains($0.walker) && abs(($0.walker.x - exit.position.x) * exit.heading.dy
            - ($0.walker.y - exit.position.y) * exit.heading.dx) < 1.2 }
    }

    func decisions(for cars: [CityTrafficParticipant], memory: inout [CityTrafficMemory],
                   reservations: inout Reservations, occupied: [(crosswalk: Int, walker: CGPoint)],
                   date: Date, dt: TimeInterval, neighborhood: Neighborhood? = nil) -> [Decision] {
        let nearby = neighborhood ?? {
            var index = Neighborhood()
            for (i, car) in cars.enumerated() { index.insert(i, at: car.position) }
            return index
        }()
        let byID = Dictionary(uniqueKeysWithValues: cars.enumerated().map { ($0.element.id, $0.offset) })
        let lanes = CityMobilityGraph.LaneIndex(cars)
        var committed = Set<String>()
        for (junction, owner) in reservations.owners {
            if let i = byID[owner.id] {
                let car = cars[i]
                let moved = (car.position.x - owner.entry.x) * owner.direction.dx + (car.position.y - owner.entry.y) * owner.direction.dy
                let farZebra = CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2 + 0.06
                let envelope = box(junction, margin: farZebra)
                let center = controls[junction].intersection.point
                if (moved >= 0 && moved < owner.entryGap + 0.5)
                    || Self.bodiesOverlap(center, CGVector(dx: 1, dy: 0), envelope.width, envelope.height,
                                          car.position, car.heading, car.length, car.width) {
                    committed.insert(owner.id)
                    continue
                }
            }
            reservations.owners[junction] = nil
        }
        var winners: [Int: Request] = [:]
        var waiting: [String: (control: Int, date: Date)] = [:]
        var decisions = cars.map { Decision(target: $0.cruise) }
        for (i, car) in cars.enumerated() {
            if let j = lanes.leader(of: car, within: Self.lookahead + car.length) {
                let leader = cars[j]
                let gap = leader.station - car.station - Self.followingGap(leaderLength: leader.length, followerLength: car.length)
                decisions[i].stop(in: gap, for: .leader, leaderSpeed: leader.speed)
            }
            for (index, walker) in occupied {
                let crossing = crosswalks[index]
                let h = car.heading
                guard (crossing.crossesHorizontal ? abs(h.dx) : abs(h.dy)) > 0.5 else { continue }
                let dx = walker.x - car.position.x, dy = walker.y - car.position.y
                guard dx * h.dx + dy * h.dy > 0, abs(dx * h.dy - dy * h.dx) < 1.3 else { continue }
                let band = crossing.band
                let distance = (band.midX - car.position.x) * h.dx + (band.midY - car.position.y) * h.dy
                let gap = distance - (abs(h.dx) * band.width + abs(h.dy) * band.height + car.length) / 2 - 0.25
                if gap >= -0.2, gap < Self.lookahead { decisions[i].stop(in: gap, for: .pedestrian) }
            }
            guard !committed.contains(car.id), let (gate, gap) = gateAhead(of: car) else {
                memory[i].stopApproach = nil
                memory[i].waited = 0
                continue
            }
            let stop = gate.approach.map { approaches[$0].stopSign } ?? false
            let reason: HoldReason = stop ? .stopSign : .signal
            let brakingDistance = car.speed * car.speed / (2 * Self.comfortBrake)
            var eligible = true
            if stop {
                if memory[i].stopApproach != gate.approach {
                    memory[i].stopApproach = gate.approach
                    memory[i].waited = 0
                }
                if gap < 0.15 && car.speed < 0.08 { memory[i].waited += dt }
                eligible = memory[i].waited >= Self.stopSignDwell
            } else if let index = gate.approach {
                let aspect = aspect(forApproach: index, at: date)
                eligible = aspect == .green || (aspect == .yellow && gap < brakingDistance)
            }
            guard gap <= max(0.4, brakingDistance + car.speed * CGFloat(dt) + 0.15) else {
                if !eligible { decisions[i].stop(in: gap, for: reason) }
                continue
            }
            let old = reservations.since[car.id]
            let since = old?.control == gate.control ? old!.date : date
            waiting[car.id] = (gate.control, since)
            let request = Request(driver: i, gate: gate, gap: gap, since: since)
            if eligible, reservations.owners[gate.control] == nil,
               decisions[i].travelLimit > gap + 0.1,
               clearExit(request, cars: cars, nearby: nearby, occupied: occupied) {
                if let old = winners[gate.control] {
                    if (old.since, cars[old.driver].id) <= (since, car.id) {
                        decisions[i].stop(in: gap, for: reason)
                        continue
                    }
                    decisions[old.driver].stop(in: old.gap, for: .leader)
                }
                winners[gate.control] = request
            } else {
                decisions[i].stop(in: gap, for: reason)
            }
        }
        reservations.since = waiting
        for (junction, winner) in winners {
            let car = cars[winner.driver]
            // Planning a stop does not acquire the box: signal changes and
            // a newly blocked outlet still apply until the nose reaches it.
            if winner.gap <= max(0.1, (car.speed + Self.acceleration * CGFloat(dt)) * CGFloat(dt)) {
                reservations.owners[junction] = .init(id: car.id, direction: car.heading, entry: car.position, entryGap: winner.gap)
                committed.insert(car.id)
            }
        }
        // Uncontrolled merges and corners: reserve the swept body. A sole
        // winner is selected by commitment, then distance and stable ID.
        // There is no timeout that lets two overlapping vehicles proceed.
        for (i, car) in cars.enumerated() {
            let future = car.ahead ?? Self.straightAhead(car)
            let turn = future.heading != car.heading
            let conflict = nearby.contains(near: car.position, radius: 8) { j in
                guard i != j else { return false }
                let other = cars[j]
                let dx = other.position.x - car.position.x, dy = other.position.y - car.position.y
                guard abs(dx) + abs(dy) < 10 else { return false }
                let theirs = other.ahead ?? Self.straightAhead(other)
                if !car.laneID.turn, car.laneID == other.laneID, !turn, other.heading == theirs.heading { return false }
                let blocked = Self.bodiesOverlap(future.position, future.heading, car.length, car.width,
                                                 other.position, other.heading, other.length, other.width, margin: 0.015)
                let colliding = Self.bodiesOverlap(future.position, future.heading, car.length, car.width,
                                                   theirs.position, theirs.heading, other.length, other.width, margin: 0.015)
                guard blocked || colliding else { return false }
                if blocked, other.speed < 0.05 {
                    let now = car.pose(ahead: car.speed * CGFloat(dt) + 0.03)
                    if Self.bodiesOverlap(now.position, now.heading, car.length, car.width,
                                          other.position, other.heading, other.length, other.width, margin: 0.01) { return true }
                }
                if committed.contains(car.id) != committed.contains(other.id) { return committed.contains(other.id) }
                let mine = dx * car.heading.dx + dy * car.heading.dy
                let his = -dx * other.heading.dx - dy * other.heading.dy
                return mine > his + 0.01 || (abs(mine - his) <= 0.01 && car.id > other.id)
            }
            if conflict { decisions[i].stop(in: 0, for: .leader) }
        }
        return decisions
    }

    /// How far ahead, in seconds of travel, cars check for body conflicts.
    static let conflictHorizon: CGFloat = 0.5

    /// Route-free guess of a pose `conflictHorizon` ahead.
    static func straightAhead(_ car: CityTrafficParticipant) -> (position: CGPoint, heading: CGVector) {
        let reach = max(car.speed, 1) * conflictHorizon
        return (CGPoint(x: car.position.x + car.heading.dx * reach, y: car.position.y + car.heading.dy * reach), car.heading)
    }

    /// Oriented car bodies (centers, unit headings, length × width) overlap
    /// once each is grown by `margin`.
    static func bodiesOverlap(_ a: CGPoint, _ ha: CGVector, _ la: CGFloat, _ wa: CGFloat,
                              _ b: CGPoint, _ hb: CGVector, _ lb: CGFloat, _ wb: CGFloat, margin: CGFloat = 0) -> Bool {
        let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
        let dot = abs(ha.dx * hb.dx + ha.dy * hb.dy)
        let cross = abs(ha.dx * hb.dy - ha.dy * hb.dx)
        let padding = margin * 2
        return abs(d.dx * ha.dx + d.dy * ha.dy) <= (la + dot * lb + cross * wb) / 2 + padding
            && abs(d.dy * ha.dx - d.dx * ha.dy) <= (wa + cross * lb + dot * wb) / 2 + padding
            && abs(d.dx * hb.dx + d.dy * hb.dy) <= (lb + dot * la + cross * wa) / 2 + padding
            && abs(d.dy * hb.dx - d.dx * hb.dy) <= (wb + cross * la + dot * wa) / 2 + padding
    }

    /// Advances one vehicle's speed toward its decision with bounded
    /// acceleration and braking, and latches the brake light.
    static func apply(_ decision: Decision, speed: CGFloat, memory: inout CityTrafficMemory, dt: Double) -> CGFloat {
        let step = CGFloat(dt)
        var next: CGFloat
        if decision.target >= speed {
            next = min(decision.target, speed + acceleration * step)
        } else {
            next = max(decision.target, speed - hardBrake * step, 0)
        }
        if step > 0 { next = min(next, decision.travelLimit / step) }
        let decelerating = next < speed - 0.02 * step
        let held = decision.reason != nil && next < 0.08
        if decelerating || held {
            memory.brakeHold = 0.25
        } else {
            memory.brakeHold = max(0, memory.brakeHold - dt)
        }
        memory.braking = decelerating || held || memory.brakeHold > 0
        return next < 0.01 && decision.target < 0.01 ? 0 : next
    }
}

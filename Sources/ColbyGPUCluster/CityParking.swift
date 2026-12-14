import CoreGraphics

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
        CityActorFootprints.roadVehicleBounds(center: center, heading: heading, style: .serviceTruck)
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
        let bend: [(along: CGFloat, across: CGFloat)] = [(0.26, 0.14), (0.53, 0.66), (0.71, 0.84), (1, 1)]
        let crossings = network.crosswalks.map { $0.band.insetBy(dx: -0.45, dy: -0.45) }
        let junctions = network.intersections.map {
            CGRect(x: $0.point.x - $0.verticalHalf - 1, y: $0.point.y - $0.horizontalHalf - 1,
                   width: 2 * ($0.verticalHalf + 1), height: 2 * ($0.horizontalHalf + 1))
        }
        let aprons = lots.map { $0.drivewayRect.insetBy(dx: -0.9, dy: -0.9) }
        var bays: [CityParkingSpot] = []
        var directed = routes
        for segment in network.segments where segment.layer == .city && segment.hasSidewalks && segment.half >= 2.5 {
            let horizontal = segment.isHorizontal
            let lo = horizontal ? segment.a.x : segment.a.y, hi = horizontal ? segment.b.x : segment.b.y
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
                func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                    horizontal ? CGPoint(x: along, y: segment.a.y + across) : CGPoint(x: segment.a.x + across, y: along)
                }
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

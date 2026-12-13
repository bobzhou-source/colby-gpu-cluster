import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

/// Every walker, runner, stroller and car moves on the one occupancy-checked
/// world: nothing walks through tents, benches, buildings, props, fountains,
/// activities or the river, and ambient traffic never drives into a plot.
@MainActor
final class CityUnifiedPathwaysTests: XCTestCase {
    private var scape: CityScape { CityDioramaFixture.scape }
    private var paths: CitySceneStaticPaths { CityDioramaFixture.paths }
    private var graph: CityNavGraph { CityDioramaFixture.graph }
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private static let physicalTags: Set<CityOccupancy.Tag> = [
        .building, .shop, .tree, .lamp, .prop, .fixture, .parkedCar, .campground, .terrain, .activity,
    ]

    private var riverPolygons: [CityOccupancy.Polygon] {
        paths.occupancy.polygons.filter { $0.tag == .river }
    }

    func testNoSampledWalkerStandsInsideAPhysicalObstacle() throws {
        let graph = CityNavGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds,
                                 campgrounds: paths.campgrounds)
        XCTAssertFalse(graph.campLoops.isEmpty, "campgrounds lost their jogging loops")
        let system = CityAgentSystem(scape: scape, graph: graph, placement: paths.placement,
                                     campgrounds: paths.campgrounds.map(\.center))
        var drivers = CityAgentDrivers()
        drivers.runningJobs = 8
        drivers.pendingGPU = 3
        let obstacles = paths.occupancy.footprints.filter { Self.physicalTags.contains($0.tag) }
        let rivers = riverPolygons
        let deck = scape.bridgeDeck.insetBy(dx: -0.001, dy: -0.001)
        var sawRunner = false
        var sawStroller = false
        var sawCorgi = false
        for second in stride(from: 0.0, through: 240.0, by: 0.5) {
            system.advance(to: start.addingTimeInterval(second), drivers: drivers)
            if second == 0 {
                XCTAssertEqual(system.frames.filter { $0.id.hasPrefix("stroller-") }.count,
                               CityAgentSystem.strollerCount(runningJobs: 8))
            }
            for frame in system.frames {
                sawRunner = sawRunner || frame.id.hasPrefix("runner-")
                sawStroller = sawStroller || frame.id.hasPrefix("stroller-")
                sawCorgi = sawCorgi || frame.archetype == .corgi
                let point = CGPoint(x: frame.x, y: frame.y)
                if let hit = obstacles.first(where: { $0.rect.insetBy(dx: 0.01, dy: 0.01).contains(point) }) {
                    XCTFail("\(frame.id) at t=\(second) stands inside a \(hit.tag) at \(point)")
                    return
                }
                if !deck.contains(point), rivers.contains(where: { $0.contains(point) }) {
                    XCTFail("\(frame.id) at t=\(second) walks on the river at \(point) z \(frame.z)")
                    return
                }
            }
        }
        XCTAssertTrue(sawRunner && sawStroller && sawCorgi, "runner \(sawRunner) stroller \(sawStroller) corgi \(sawCorgi)")
    }

    func testEveryNavEdgeClearsEveryBlockerExactly() {
        let graph = CityNavGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds,
                                 campgrounds: paths.campgrounds)
        let blockers = paths.occupancy.footprints.compactMap { footprint -> (CGRect, CityOccupancy.Tag)? in
            guard CityNavGraph.hardTags.contains(footprint.tag),
                  let clearance = CityNavGraph.blockers[footprint.tag] else { return nil }
            // A hair of slack for the float rounding of nodes placed exactly
            // on the clearance boundary.
            let grow = max(0, clearance - 0.001)
            return (footprint.rect.insetBy(dx: -grow, dy: -grow), footprint.tag)
        }
        XCTAssertTrue(blockers.contains { $0.1 == .activity }, "activities are nav blockers")
        XCTAssertTrue(blockers.contains { $0.1 == .campground }, "camp equipment is a nav blocker")
        let rivers = riverPolygons
        var edges = 0
        for index in graph.nodes.indices {
            for next in graph.neighbors[index] where next > index {
                edges += 1
                let a = graph.nodes[index], b = graph.nodes[next]
                let start = CGPoint(x: a.x, y: a.y), end = CGPoint(x: b.x, y: b.y)
                if let hit = blockers.first(where: { citySegmentIntersects(start, end, $0.0) }) {
                    XCTFail("edge \(index)-\(next) \(a.kind)->\(b.kind) \(start)->\(end) clips a \(hit.1)")
                    return
                }
                if rivers.contains(where: { $0.intersects(segmentFrom: start, to: end, clearance: 0) }) {
                    XCTAssertTrue([a.kind, b.kind].contains { $0 == .bridge || $0 == .transit },
                                  "edge \(index)-\(next) \(a.kind)->\(b.kind) crosses water without a bridge node")
                }
            }
        }
        XCTAssertGreaterThan(edges, 100)
    }

    func testAmbientTrafficNeverEntersAGPUPlotOrBuilding() {
        let slabs = scape.plots.filter { !$0.isCivic }.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
        let buildings = scape.plots.flatMap { plot in
            plot.buildings.map { CGRect(x: plot.x + $0.ox, y: plot.y + $0.oy, width: $0.bw, height: $0.bd) }
        }
        let traffic = scape.ambientTraffic
        XCTAssertGreaterThan(traffic.routes.count, 1, "local streets carry traffic")
        for routeIndex in traffic.routes.indices {
            let length = traffic.routes[routeIndex].length
            for distance in stride(from: CGFloat(0), through: length, by: 0.25) {
                for forward in [true, false] {
                    let position = traffic.lanePosition(routeIndex: routeIndex, distance: distance, forward: forward)
                    let point = CGPoint(x: position.x, y: position.y)
                    if let slab = slabs.first(where: { $0.insetBy(dx: 0.01, dy: 0.01).contains(point) }) {
                        XCTFail("route \(routeIndex) at \(distance) drives onto plot slab \(slab)")
                        return
                    }
                    if let building = buildings.first(where: { $0.contains(point) }) {
                        XCTFail("route \(routeIndex) at \(distance) drives through building \(building)")
                        return
                    }
                }
            }
        }
    }

    func testCountryApproachAndCityStubMeetDryBridgeAbutments() throws {
        let deck = scape.bridgeDeck
        let north = CGPoint(x: deck.midX, y: deck.minY)
        let south = CGPoint(x: deck.midX, y: deck.maxY)
        let network = scape.roadNetwork
        let country = network.segments.filter { $0.layer == .country }
        XCTAssertFalse(country.isEmpty)
        XCTAssertTrue(country.allSatisfy { !$0.hasSidewalks })
        XCTAssertTrue(country.contains { $0.b == north && $0.isVertical && abs($0.half * 2 - deck.width) < 0.001 },
                      "the final country road section must meet the full deck width")
        XCTAssertTrue(network.segments.contains {
            $0.layer == .city && $0.a == south && $0.b == CityBridge.join && !$0.hasSidewalks
                && abs($0.half * 2 - deck.width) < 0.001
        }, "the city stub must meet the south end of the deck")
        XCTAssertTrue(paths.occupancy.footprints.contains { $0.tag == .bridge && $0.rect == deck })

        let water = riverPolygons
        XCTAssertTrue(water.contains { $0.contains(CGPoint(x: deck.midX, y: deck.midY)) }, "the deck must actually span the river")
        for y in [deck.minY, deck.maxY - 0.99] {
            let bearing = CGRect(x: deck.minX, y: y, width: deck.width, height: 0.99)
            XCTAssertFalse(water.contains { $0.intersects(rect: bearing) }, "abutment \(bearing) sits in the river")
        }

        for segment in network.segments where segment.layer == .city {
            let sidewalk = segment.hasSidewalks ? CityRoadNetwork.sidewalkWidth(forHalf: segment.half) : 0
            let pavement = network.asphaltRect(for: segment).insetBy(dx: -sidewalk, dy: -sidewalk)
            XCTAssertFalse(water.contains { $0.intersects(rect: pavement) }, "city paving reaches the river: \(pavement)")
        }

        let paint = try XCTUnwrap(paths.roadPaint[.country])
        let width = try XCTUnwrap(country.first?.half)
        let approach = CityBridge.approach.map { CGPoint(x: $0.0, y: $0.1) }
        XCTAssertEqual(approach.last, north)
        for (a, b) in zip(approach, approach.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            let edge = width - 0.01
            let steps = max(2, Int(ceil(length / 0.2)))
            for step in 1..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                let center = CGPoint(x: a.x + dx * t, y: a.y + dy * t)
                XCTAssertTrue(paint.goldSolid.contains(IsoProjection.project(center.x, center.y)),
                              "missing country marking at \(center)")
                for offset in [-edge, 0, edge] {
                    let point = CGPoint(x: center.x - dy / length * offset, y: center.y + dx / length * offset)
                    XCTAssertTrue(paint.asphalt.contains(IsoProjection.project(point.x, point.y)), "approach gap at \(point)")
                    XCTAssertFalse(water.contains { $0.contains(point) }, "country paving touches water at \(point)")
                }
            }
        }
        for joint in approach.dropFirst().dropLast() {
            let projected = IsoProjection.project(joint.x, joint.y)
            XCTAssertTrue(paint.asphalt.contains(projected), "approach gap at curved join \(joint)")
            XCTAssertTrue(paint.goldSolid.contains(projected), "marking gap at curved join \(joint)")
        }
    }

    func testWideAndBlockStreetsPaintWorldSpacedSidewalkJointsAndCurbLips() throws {
        let network = scape.roadNetwork
        let paint = try XCTUnwrap(paths.roadPaint[.city])
        func world(_ point: CGPoint) -> CGPoint {
            let (x, y) = IsoProjection.unproject(point)
            return CGPoint(x: x, y: y)
        }
        // SwiftUI Path can round coordinates through single-precision storage.
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 1e-4 }
        var edges: [(CGPoint, CGPoint)] = []
        var start = CGPoint.zero
        paint.sidewalkJoints.forEach { element in
            switch element {
            case let .move(to: point): start = world(point)
            case let .line(to: point): edges.append((start, world(point)))
            default: break
            }
        }

        for half: CGFloat in [3, 2, 0.72] {
            let segment = try XCTUnwrap(network.segments.first {
                $0.layer == .city && $0.hasSidewalks && $0.half == half
                    && ($0.isHorizontal ? $0.b.x - $0.a.x : $0.b.y - $0.a.y) > 8
            }, "missing a sidewalk on a street with half-width \(half)")
            let lo = segment.isHorizontal ? segment.a.x : segment.a.y
            let hi = segment.isHorizontal ? segment.b.x : segment.b.y
            let first = ((lo + 1) / 1.5).rounded(.up) * 1.5
            func point(station: CGFloat, offset: CGFloat) -> CGPoint {
                segment.isHorizontal
                    ? CGPoint(x: station, y: segment.a.y + offset)
                    : CGPoint(x: segment.a.x + offset, y: station)
            }
            // At a junction, another street's asphalt can cover this curb.
            let station = try XCTUnwrap(stride(from: first, through: hi - 2.5, by: 1.5).first { station in
                let center = point(station: station, offset: 0)
                return network.intersections.allSatisfy { hypot($0.point.x - center.x, $0.point.y - center.y) > 3.5 }
            })
            for side: CGFloat in [-1, 1] {
                for at in [station, station + 1.5] {
                    let inner = point(station: at, offset: side * (half + CityRoadNetwork.curbWidth))
                    let outer = point(station: at, offset: side * (half + CityRoadNetwork.sidewalkWidth(forHalf: half)))
                    XCTAssertTrue(edges.contains { near($0.0, inner) && near($0.1, outer) },
                                  "missing transverse sidewalk joint \(inner)–\(outer)")
                }
                let lip = point(station: station, offset: side * (half + 0.025))
                let projected = IsoProjection.project(lip.x, lip.y)
                XCTAssertTrue(paint.curb.contains(projected))
                XCTAssertTrue(paint.curbLip.contains(projected))
                XCTAssertFalse(paint.asphalt.contains(projected), "asphalt covers the curb lip")
            }
        }
    }

    func testWaterPlantsKeepClearOfTheDeckAndBothAbutments() {
        let deck = scape.bridgeDeck
        let reserved = deck.insetBy(dx: -1.49, dy: -1.49)
        for x in [reserved.minX, deck.midX, reserved.maxX] {
            for y in [reserved.minY, deck.midY, reserved.maxY] {
                XCTAssertTrue(CityRiverLife.isNearBridge(x: x, y: y), "reed/lily exclusion misses (\(x), \(y))")
            }
        }
        let clearance = CityBridge.natureClearance
        XCTAssertFalse(CityRiverLife.isNearBridge(x: clearance.minX - 0.01, y: deck.midY))
        XCTAssertFalse(CityRiverLife.isNearBridge(x: deck.midX, y: clearance.maxY + 0.01))
    }

    func testRiverPolygonBlocksTheLagoonButNotTheDryBanks() {
        let occupancy = paths.occupancy
        let s: CGFloat = 0.85
        let center = CityScape.riverCenter(s)
        let half = CityScape.riverHalfWidth(s)
        let east = half + CityScape.riverLagoonBulge(s)
        let west = -half
        let water: [CityOccupancy.Tag: CGFloat] = [.river: 0]
        XCTAssertTrue(occupancy.isBlocked(point: (center.x + (east + west) / 2, center.y), clearances: water),
                      "the lagoon centre is water")
        XCTAssertFalse(occupancy.isBlocked(point: (center.x + west - 5, center.y), clearances: water),
                       "the west bank 5 wu inland is dry")
        XCTAssertFalse(occupancy.isBlocked(point: (center.x + east + 5, center.y), clearances: water),
                       "the east bank 5 wu past the lagoon is dry")
        XCTAssertFalse(occupancy.footprints.contains { $0.tag == .river }, "no river bounding rects remain")
    }

    func testNoOffSlabNavNodeStandsAtPodiumHeight() {
        let slabs = scape.plots.filter { !$0.isCivic }.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
        for node in graph.nodes where !slabs.contains(where: { $0.contains(CGPoint(x: node.x, y: node.y)) }) {
            XCTAssertNotEqual(node.z, CityWhimsy.plotSlabHeight, "off-slab node \(node.id) \(node.kind) lifted to the podium")
        }
    }
}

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

    /// The bridge and its approach spans, where walkers cross water at deck height.
    private var bridgeZone: CGRect {
        let deck = scape.bridgeDeck
        return CGRect(x: deck.min.0 - 16, y: deck.min.1 - 16,
                      width: deck.max.0 - deck.min.0 + 32, height: deck.max.1 - deck.min.1 + 32)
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
        let bridge = bridgeZone
        let deck = CGRect(x: scape.bridgeDeck.min.0, y: scape.bridgeDeck.min.1,
                          width: scape.bridgeDeck.max.0 - scape.bridgeDeck.min.0,
                          height: scape.bridgeDeck.max.1 - scape.bridgeDeck.min.1)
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
                // On the deck, or on its ramps (lifted off the ground plane).
                let onBridge = deck.contains(point) || (frame.z > 0 && bridge.contains(point))
                if !onBridge, rivers.contains(where: { $0.contains(point) }) {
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
        let bridge = scape.bridgeDeck
        let bridgeZone = CGRect(x: bridge.min.0 - 16, y: bridge.min.1 - 16,
                                width: bridge.max.0 - bridge.min.0 + 32, height: bridge.max.1 - bridge.min.1 + 32)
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
                    let bridgeEnd = [a.kind, b.kind].contains { $0 == .bridge || $0 == .transit }
                    XCTAssertTrue(bridgeEnd && bridgeZone.contains(start) && bridgeZone.contains(end),
                                  "edge \(index)-\(next) \(a.kind)->\(b.kind) crosses open water")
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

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
    private static let colby = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(
        date: Date(timeIntervalSinceReferenceDate: 700_000_000)
    ))
    private static let colbyPaths = CitySceneStaticPaths(scape: colby)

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
            system.advance(to: start.addingTimeInterval(second), drivers: drivers, ferry: .crossing)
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
                if !deck.contains(point), rivers.contains(where: { $0.contains(point) }),
                   CityVoxelWaterfront.walkingSurface(at: point) == nil {
                    XCTFail("\(frame.id) at t=\(second) walks on the river at \(point) z \(frame.z)")
                    return
                }
            }
        }
        XCTAssertTrue(sawRunner && sawStroller && sawCorgi, "runner \(sawRunner) stroller \(sawStroller) corgi \(sawCorgi)")

        let before = try XCTUnwrap(system.frames.first { $0.id.hasPrefix("runner-") })
        drivers.campJoggersActive = false
        for seconds in [240.25, 243.0] {
            system.advance(to: start.addingTimeInterval(seconds), drivers: drivers, ferry: .crossing)
            let paused = try XCTUnwrap(system.frames.first { $0.id == before.id })
            XCTAssertEqual(CGPoint(x: paused.x, y: paused.y), CGPoint(x: before.x, y: before.y))
            XCTAssertEqual(paused.state, .idle)
            XCTAssertEqual(paused.speed, 0)
        }
        drivers.campJoggersActive = true
        system.advance(to: start.addingTimeInterval(243.25), drivers: drivers, ferry: .crossing)
        system.advance(to: start.addingTimeInterval(243.5), drivers: drivers, ferry: .crossing)
        let resumed = try XCTUnwrap(system.frames.first { $0.id == before.id })
        XCTAssertGreaterThan(hypot(resumed.x - before.x, resumed.y - before.y), 0.1)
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
                    let waterfront = a.kind == .waterfront && b.kind == .waterfront
                    XCTAssertTrue(waterfront || [a.kind, b.kind].contains { $0 == .bridge || $0 == .transit },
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

    func testSampledAmbientAndCommuteCarsClearBothYellowStripesInTheirRightLanes() throws {
        // The same driver and convoy samplers used by the renderer. Curved
        // junction turns and parking pulls are tested elsewhere for pavement.
        func check(_ vehicles: [CityVehicle], in scape: CityScape, checked: inout Int) {
            let roads = scape.roadNetwork.segments.filter { $0.layer == .city && $0.marking == .boulevard }.map {
                ($0, scape.roadNetwork.markingGaps(on: $0))
            }
            for car in vehicles where !car.parked {
                let nose = car.voxelHeading.direction
                for (road, gaps) in roads {
                    let horizontal = road.isHorizontal
                    let along = horizontal ? car.x : car.y
                    let axis = horizontal ? nose.dx : nose.dy
                    guard abs(axis) > 0.99 else { continue }
                    let lo = horizontal ? road.a.x : road.a.y, hi = horizontal ? road.b.x : road.b.y
                    guard along > lo + 1.5, along < hi - 1.5,
                          !gaps.contains(where: { $0.lowerBound - 1 < along && along < $0.upperBound + 1 }),
                          !scape.parkingLots.contains(where: {
                              cityPointSegmentDistance($0.roadAccess, road.a, road.b) < 0.001
                                  && abs(along - (horizontal ? $0.roadAccess.x : $0.roadAccess.y)) < 2.7
                          }) else { continue }
                    let lateral = horizontal ? car.y - road.a.y : car.x - road.a.x
                    guard abs(lateral) < road.half else { continue }
                    let right = axis * lateral * (horizontal ? 1 : -1)
                    if right - car.roadStyle.width / 2 <= 0.22 {
                        XCTFail("\(car.id) at \(car.worldPosition): wheel over the center stripes or in the oncoming lane")
                        return
                    }
                    checked += 1
                }
            }
        }

        var ambientChecked = 0
        for world in [scape, Self.colby] {
            for t in stride(from: 0.0, to: 18, by: 0.3) {
                check(world.ambientTraffic.sample(at: start.addingTimeInterval(t), reduceMotion: false),
                      in: world, checked: &ambientChecked)
            }
        }
        XCTAssertGreaterThan(ambientChecked, 100)

        let jobs = (1...3).map {
            ClusterJob(id: "convoy-\($0)", user: "alice", name: "train", state: "RUNNING", elapsedSeconds: 10,
                       limitSeconds: 3600, remainingSeconds: 3590, nodeList: "n15", reason: "")
        }
        let node = ClusterNode(name: "n15",
                               gres: [GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: 3, used: 3)],
                               state: "allocated", status: .busy, stateLabel: "Busy", jobs: jobs)
        let convoy = CityScape.build(snapshot: ClusterSnapshot(generatedAt: start, nodes: [node], pending: []))
        let placement = CitySceneStaticPaths(scape: convoy).placement
        let plot = try XCTUnwrap(convoy.plots.first)
        XCTAssertFalse(try XCTUnwrap(placement.commuteSpots[plot.id]).isEmpty)
        let ids = Set(jobs.map(\.id))
        var vehicles = CityVehicleSystem()
        _ = vehicles.frame(scape: convoy, placement: placement, date: start, reduceMotion: true,
                           riverTempo: 1)
        for site in convoy.plots {
            vehicles.reconcile(plot: site, previous: [], current: ids, queuedOrigins: [:],
                               endedJobs: [], date: start, animate: true)
        }

        var commuteChecked = 0
        var styles: Set<CityScale.Vehicle> = []
        var paints: [RGB] = []
        func sampleTrip(_ departure: Date) {
            for t in stride(from: 0.0, through: 30.0, by: 0.1) {
                let frame = vehicles.frame(scape: convoy, placement: placement, date: departure + t,
                                           reduceMotion: false, riverTempo: 1)
                let samples = frame.commuteByPlotID.values.flatMap { $0 }
                check(samples, in: convoy, checked: &commuteChecked)
                for car in samples {
                    styles.insert(car.roadStyle)
                    if case let .commute(color) = car.kind {
                        let paint = CityParkingGeometry.commuterPaint(color, seed: car.roadStyleHash)
                        if !paints.contains(paint) { paints.append(paint) }
                    }
                }
            }
        }
        sampleTrip(start)
        let departure = start.addingTimeInterval(300)
        let settled = vehicles.frame(scape: convoy, placement: placement, date: departure, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(settled.commuteByPlotID.values.joined().filter(\.parked).count, 3)
        for site in convoy.plots {
            vehicles.reconcile(plot: site, previous: ids, current: [], queuedOrigins: [:],
                               endedJobs: ids, date: departure, animate: true)
        }
        sampleTrip(departure)
        XCTAssertGreaterThan(commuteChecked, 10)
        XCTAssertEqual(styles.count, 3, "The same user's convoy uses three silhouettes")
        XCTAssertGreaterThan(paints.count, 1, "Shared owner color shouldn't mean identical paint")
    }

    func testAllRainAnchorsAndWholeRingsStayOnPavement() {
        for (world, geometry) in [(scape, paths), (Self.colby, Self.colbyPaths)] {
            let anchors = geometry.puddleAnchors
            XCTAssertGreaterThan(anchors.count, 20)
            let roads = geometry.occupancy.footprints.filter { $0.tag == .road || $0.tag == .avenue }.map(\.rect)
            let plazas = world.plots.filter { !$0.isCivic }.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
            func paved(_ center: CGPoint, radius: CGFloat, z: CGFloat) -> Bool {
                let ring = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                return (z == 0 ? roads : plazas).contains { $0.contains(ring) }
            }
            for anchor in anchors {
                XCTAssertTrue(paved(anchor.center, radius: anchor.radius, z: anchor.z), "grass anchor \(anchor)")
            }
            for t in [0.0, 0.6, 1.7, 3.8] {
                let rain = CityWeatherFX.puddleRipples(time: t, anchors: anchors, intensity: 1)
                XCTAssertFalse(rain.isEmpty)
                XCTAssertLessThanOrEqual(rain.count, 48)
                XCTAssertTrue(rain.allSatisfy { paved($0.center, radius: $0.radius, z: $0.z) })
            }
        }
    }

    func testPackingCratesFaceTheBoulevardRatherThanHideBehindTheBlock() throws {
        for node in ["n1", "n10"] {
            let plot = try XCTUnwrap(Self.colby.plots.first { $0.node.name == node })
            let frontage = try XCTUnwrap(Self.colbyPaths.placement.telemetryFrontages[plot.id])
            let crates = frontage.staging
            XCTAssertGreaterThan(crates.y, plot.y + plot.d - 2.1)
            XCTAssertLessThan(crates.y, plot.y + plot.d)
            let berth = try XCTUnwrap(Self.colbyPaths.placement.fleetSpots[node])
            let stop = berth.route.inbound.sample(distance: berth.route.inbound.length)
            XCTAssertEqual(stop.x, berth.center.x, accuracy: 1e-8)
            XCTAssertEqual(stop.y, berth.center.y, accuracy: 1e-8)
        }
    }

    func testParkingBelongsToJobsAndNotGlobalLoad() throws {
        let world = Self.colby
        let placement = Self.colbyPaths.placement
        let plot = try XCTUnwrap(world.plots.first { !$0.node.jobs.isEmpty && !$0.isCivic && $0.mode == .lit })
        let job = try XCTUnwrap(plot.node.jobs.first)
        var system = CityVehicleSystem()
        let empty = system.frame(scape: world, placement: placement, date: start, reduceMotion: true, riverTempo: 1)
        XCTAssertFalse(world.runningJobs.isEmpty)
        XCTAssertTrue(empty.commuteByPlotID.isEmpty, "global load cannot populate empty parking")
        system.reconcile(plot: plot, previous: [], current: [job.id], queuedOrigins: [:], endedJobs: [], date: start, animate: false)
        let parked = system.frame(scape: world, placement: placement, date: start, reduceMotion: true, riverTempo: 1)
        let cars = parked.commuteByPlotID.values.flatMap { $0 }
        XCTAssertEqual(cars.count, 1)
        let car = try XCTUnwrap(cars.first)
        let asset = try XCTUnwrap(parked.assets[car.id])
        XCTAssertEqual(asset.jobID, job.id)
        XCTAssertEqual(asset.spot?.center, car.worldPosition)
        XCTAssertTrue(car.parked)
        XCTAssertEqual(asset.phase, .parked)
        let later = system.frame(scape: world, placement: placement, date: start + 1800, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(later.assets[car.id], asset)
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
                let inTurnaround = a == approach.first && t * length < CityRoadNetwork.countryTurnaround
                XCTAssertEqual(paint.goldSolid.contains(IsoProjection.project(center.x, center.y)), !inTurnaround,
                               "incorrect country marking at \(center)")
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

        for half in [CityRoad.boulevardHalfWidth, CityRoad.crossStreetHalfWidth, CityLocalStreetRole.block.halfWidth] {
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
            XCTAssertNotEqual(node.z, CityWorldDirector.plotSlabHeight, "off-slab node \(node.id) \(node.kind) lifted to the podium")
        }
    }
}

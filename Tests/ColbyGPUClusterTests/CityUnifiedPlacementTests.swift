import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

/// One oriented footprint per prop, shared by occupancy, the nav graph, the
/// depth scene and the renderer; every footprint stands wholly on one surface.
@MainActor
final class CityUnifiedPlacementTests: XCTestCase {
    private struct World {
        let name: String
        let scape: CityScape
        let paths: CitySceneStaticPaths
        let graph: CityNavGraph
    }

    private static let colby: World = {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: Date(timeIntervalSinceReferenceDate: 700_000_000)))
        let paths = CitySceneStaticPaths(scape: scape)
        let graph = CityNavGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds, campgrounds: paths.campgrounds)
        return World(name: "colby", scape: scape, paths: paths, graph: graph)
    }()

    private var worlds: [World] {
        [
            World(name: "demo", scape: CityDioramaFixture.scape, paths: CityDioramaFixture.paths, graph: CityDioramaFixture.graph),
            Self.colby,
        ]
    }

    func testPlacementAuditWhenEnabled() {
        guard ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] == "1" else { return }
        for world in worlds {
            XCTAssertEqual(CityRenderHarness.auditPlacement(scape: world.scape, staticPaths: world.paths), 0, world.name)
        }
    }

    private func asphalt(_ world: World) -> [CGRect] {
        world.paths.occupancy.footprints.filter { [.road, .avenue, .entryPath].contains($0.tag) }.map(\.rect)
    }

    private func slabs(_ scape: CityScape) -> [(rect: CGRect, civic: Bool)] {
        scape.plots.map { (CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d), $0.isCivic) }
    }

    func testNoPropFootprintTouchesRoadAvenueOrEntryPath() {
        for world in worlds {
            let roads = asphalt(world)
            XCTAssertGreaterThan(world.paths.placement.props.count, 20, world.name)
            for prop in world.paths.placement.props {
                let rect = prop.rotatedFootprintRect
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) \(prop.kind) at \(rect) touches asphalt")
            }
        }
    }

    func testEveryPropStandsWhollyOnOneSurface() {
        for world in worlds {
            let slabs = slabs(world.scape)
            var onSlab = 0, onGround = 0
            for prop in world.paths.placement.props {
                let rect = prop.rotatedFootprintRect
                if let slab = slabs.first(where: { $0.rect.contains(rect) }) {
                    XCTAssertFalse(slab.civic, "\(world.name) \(prop.kind) at \(rect) stands on a civic island")
                    XCTAssertEqual(prop.z, CityPlacementResolver.slabZ, "\(world.name) \(prop.kind) at \(rect) floats off its slab")
                    XCTAssertTrue(
                        slab.rect.insetBy(dx: CityPlacementResolver.slabEdgeInset, dy: CityPlacementResolver.slabEdgeInset).contains(rect),
                        "\(world.name) \(prop.kind) at \(rect) hugs the podium wall"
                    )
                    onSlab += 1
                } else {
                    XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) \(prop.kind) at \(rect) straddles a podium wall")
                    XCTAssertEqual(prop.z, 0, "\(world.name) \(prop.kind) at \(rect) hovers over open ground")
                    onGround += 1
                }
            }
            XCTAssertGreaterThan(onSlab, 0, world.name)
            if world.name == "demo" { XCTAssertGreaterThan(onGround, 0, world.name) }
        }
    }

    func testBenchAngleStepTurnsBackrestOntoTheRearNormal() {
        for index in 0..<16 {
            let theta = CGFloat(index) * .pi / 8
            let rear = CGVector(dx: -sin(theta), dy: cos(theta))
            let step = CityPlacementPlan.Prop.angleStep(rear: rear)
            XCTAssertEqual(step, index)
            let bench = CityPlacementPlan.Prop(x: 10, y: 10, z: 0.7, angleStep: step, kind: .bench)
            XCTAssertEqual(bench.rearNormal.dx, rear.dx, accuracy: 1e-9)
            XCTAssertEqual(bench.rearNormal.dy, rear.dy, accuracy: 1e-9)
            // The rasterizer draws the backrest (local +Y) along the screen
            // direction the iso projection gives the world rear normal.
            let drawn = CityVoxelStack.screenDirection(local: CGVector(dx: 0, dy: 1), angleStep: step)
            let origin = IsoProjection.project(0, 0), tip = IsoProjection.project(rear.dx, rear.dy)
            let expected = CGVector(dx: (tip.x - origin.x) / IsoProjection.s, dy: (tip.y - origin.y) / IsoProjection.s)
            XCTAssertEqual(drawn.dx, expected.dx, accuracy: 1e-5, "step \(step)")
            XCTAssertEqual(drawn.dy, expected.dy, accuracy: 1e-5, "step \(step)")
        }
        // Every street bench faces its street: the backrest points away from
        // the nearest local street.
        for world in worlds {
            let roads = world.paths.occupancy.footprints.filter { $0.tag == .road }.map(\.rect)
            for prop in world.paths.placement.props where prop.kind == .bench {
                let rear = prop.rearNormal
                // Only asphalt straight ahead or behind counts: a drive
                // running alongside the bench is not the street it faces.
                let facing = roads.filter {
                    abs(rear.dx) < 0.5 ? ($0.minX...$0.maxX).contains(prop.x) : ($0.minY...$0.maxY).contains(prop.y)
                }
                func gap(_ dx: CGFloat, _ dy: CGFloat) -> CGFloat {
                    let point = CGPoint(x: prop.x + dx, y: prop.y + dy)
                    return facing.map { hypot(max($0.minX - point.x, 0, point.x - $0.maxX), max($0.minY - point.y, 0, point.y - $0.maxY)) }.min() ?? 0
                }
                XCTAssertGreaterThan(gap(rear.dx * 0.3, rear.dy * 0.3), gap(-rear.dx * 0.3, -rear.dy * 0.3), "\(world.name) bench at \(prop.x),\(prop.y)")
            }
        }
    }

    func testFootprintsEncloseTheirVoxelStamps() {
        let stamps: [(CityPlacementPlan.Prop.Kind, [CityVoxelStack])] = [
            (.bench, [CityVoxelProps.bench()]),
            (.planter(seed: 0), (0..<4).map { CityVoxelProps.planter(variant: $0) }),
            (.hydrant, [CityVoxelProps.hydrant()]),
            (.mailbox, [CityVoxelProps.mailbox()]),
        ]
        for (kind, stacks) in stamps {
            for stack in stacks {
                let extent = stack.worldExtent
                XCTAssertLessThanOrEqual(extent.halfX, kind.extent.halfWidth, "\(kind)")
                XCTAssertLessThanOrEqual(extent.halfY, kind.extent.halfDepth, "\(kind)")
                XCTAssertLessThanOrEqual(extent.height, kind.extent.height, "\(kind)")
            }
        }
        // A quarter turn swaps the footprint's axes; an eighth widens both.
        let bench = CityPlacementPlan.Prop.Extent.bench
        let across = CityPlacementPlan.Prop(x: 0, y: 0, z: 0, angleStep: 4, kind: .bench).rotatedFootprintRect
        XCTAssertEqual(across.width, bench.halfDepth * 2, accuracy: 1e-9)
        XCTAssertEqual(across.height, bench.halfWidth * 2, accuracy: 1e-9)
        let diagonal = CityPlacementPlan.Prop(x: 0, y: 0, z: 0, angleStep: 2, kind: .bench).rotatedFootprintRect
        XCTAssertEqual(diagonal.width, (bench.halfWidth + bench.halfDepth) * 2 * cos(.pi / 4), accuracy: 1e-9)
        let box = CityPlacementPlan.Prop(x: 3, y: 4, z: 0.7, angleStep: 0, kind: .bench).worldBox
        XCTAssertEqual(box.minZ, 0.7)
        XCTAssertEqual(box.maxZ, 0.7 + bench.height, accuracy: 1e-9)
    }

    func testNoNavNodeStandsInsideAnyPropFootprint() {
        for world in worlds {
            let props = world.paths.placement.props
            XCTAssertTrue(props.contains { if case .planter = $0.kind { $0.z > 0 } else { false } }, world.name)
            for node in world.graph.nodes {
                let point = CGPoint(x: node.x, y: node.y)
                for prop in props where prop.rotatedFootprintRect.contains(point) {
                    XCTFail("\(world.name) nav node \(node.id) \(node.kind) inside \(prop.kind) at \(prop.rotatedFootprintRect)")
                }
            }
        }
    }

    func testOccupancyRegistersEachRotatedFootprint() {
        for world in worlds {
            let registered = Set(world.paths.occupancy.footprints.filter { $0.tag == .prop }.map { "\($0.rect)" })
            for prop in world.paths.placement.props {
                XCTAssertTrue(registered.contains("\(prop.rotatedFootprintRect)"), "\(world.name) \(prop.kind) at \(prop.x),\(prop.y)")
            }
        }
    }

    func testCornerPlantersArePodiumPropsNotFlatPlotPaint() {
        for band in [ZoomBand.province, .city, .street] {
            XCTAssertEqual(CityRenderPolicies.plotSlabDecorations(style: .voxel, band: band), [], "\(band)")
        }
        XCTAssertEqual(CityRenderPolicies.plotSlabDecorations(style: .sprites, band: .street), [.flowerDots])
        for world in worlds {
            let planters = world.paths.placement.props.filter {
                if case .planter = $0.kind { $0.z == CityPlacementResolver.slabZ } else { false }
            }
            // Front corner planters sit just behind each GPU plot's curb lane.
            let dressed = world.scape.plots.filter { plot in
                !plot.isCivic && planters.contains { prop in
                    let lane = CityPlacementResolver.curbLaneRect(for: plot)
                    return abs(prop.y - lane.minY) < 1 && prop.x > plot.x && prop.x < plot.x + plot.w
                }
            }
            XCTAssertGreaterThan(dressed.count, world.scape.plots.filter { !$0.isCivic }.count / 3, world.name)
        }
    }

    func testLampFootsClearAsphaltAndPodiumWalls() {
        let foot = CityVoxelProps.lantern(emission: 0).groundFootHalfExtent
        for world in worlds {
            let roads = asphalt(world)
            let slabs = slabs(world.scape)
            for lamp in world.scape.lamps {
                let rect = CGRect(x: lamp.0 - foot, y: lamp.1 - foot, width: foot * 2, height: foot * 2)
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) lamp at \(lamp) stands in asphalt")
                XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) lamp at \(lamp) straddles a podium")
            }
        }
    }

    func testParkedCarsStayInTheirCurbLane() {
        for world in worlds {
            let roads = asphalt(world)
            let cars = world.paths.placement.parkedCars.map(\.groundFootprint)
                + world.paths.placement.commuteSpots.values.flatMap { $0 }.map(CityPlacementResolver.commuteSeatFootprint)
            for car in cars {
                let lane = world.scape.plots.first {
                    CityPlacementResolver.curbLaneRect(for: $0).insetBy(dx: -1e-9, dy: -1e-9).contains(car)
                }
                XCTAssertNotNil(lane, "\(world.name) car \(car) outside every curb lane")
                XCTAssertFalse(roads.contains { $0.intersects(car) }, "\(world.name) car \(car) parked on asphalt")
            }
        }
    }

    func testActivitiesAndPlazasStandWhollyOnOneSurface() {
        for world in worlds {
            let roads = asphalt(world)
            let slabs = slabs(world.scape)
            for (plotID, scene) in world.paths.placement.activities {
                let rect = scene.footprint
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) \(plotID) activity on asphalt")
                if scene.z > 0 {
                    XCTAssertTrue(slabs.contains { !$0.civic && $0.rect.contains(rect) }, "\(world.name) \(plotID) plaza activity off its slab")
                } else {
                    XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) \(plotID) meadow activity on a podium wall")
                }
            }
            for plaza in world.scape.plazas {
                let rect = CGRect(x: plaza.x - CityPlaza.fountainRadius, y: plaza.y - CityPlaza.fountainRadius,
                                  width: CityPlaza.fountainRadius * 2, height: CityPlaza.fountainRadius * 2)
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) plaza fountain at \(plaza.x),\(plaza.y) on asphalt")
                XCTAssertTrue(slabs.contains { !$0.civic && $0.rect.contains(rect) } || !slabs.contains { $0.rect.intersects(rect) },
                              "\(world.name) plaza fountain at \(plaza.x),\(plaza.y) straddles a podium wall")
            }
        }
    }
}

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
        let snapshot: ClusterSnapshot
    }

    private static let colby: World = {
        let snapshot = CityRenderHarness.colbySnapshot(date: Date(timeIntervalSinceReferenceDate: 700_000_000))
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let graph = CityNavGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds, campgrounds: paths.campgrounds)
        return World(name: "colby", scape: scape, paths: paths, graph: graph, snapshot: snapshot)
    }()

    private var worlds: [World] {
        [
            World(name: "demo", scape: CityDioramaFixture.scape, paths: CityDioramaFixture.paths,
                  graph: CityDioramaFixture.graph, snapshot: CityDioramaFixture.snapshot),
            Self.colby,
        ]
    }

    func testPlacementAuditWhenEnabled() {
        guard ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] == "1" else { return }
        for world in worlds {
            XCTAssertEqual(CityRenderHarness.auditPlacement(scape: world.scape, staticPaths: world.paths,
                                                              vehicles: settledVehicles(in: world)), 0, world.name)
        }
    }

    private func settledVehicles(in world: World) -> CityVehicleFrame {
        let director = CityWorldSimulation()
        let date = world.snapshot.generatedAt
        director.reconcile(scape: world.scape, date: date, reduceMotion: true, observation: .init(snapshot: world.snapshot))
        return director.frame(scape: world.scape, staticPaths: world.paths, date: date, band: .city, reduceMotion: true).vehicles
    }

    private func asphalt(_ world: World, includingParking: Bool = true) -> [CGRect] {
        let tags: Set<CityOccupancy.Tag> = includingParking ? [.road, .avenue, .parkingLot, .parkingDriveway] : [.road, .avenue]
        return world.paths.occupancy.footprints.filter { tags.contains($0.tag) }.map(\.rect)
    }

    private func slabs(_ scape: CityScape) -> [(rect: CGRect, civic: Bool)] {
        scape.plots.map { (CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d), $0.isCivic) }
    }

    func testNoPropFootprintTouchesRoadOrParkingAsphalt() {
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
            let bench = CityPlacementPlan.Prop(x: 10, y: 10, z: CityScale.plotSlabHeight, angleStep: step, kind: .bench)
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
        let benchZ = CityScale.plotSlabHeight
        let box = CityPlacementPlan.Prop(x: 3, y: 4, z: benchZ, angleStep: 0, kind: .bench).worldBox
        XCTAssertEqual(box.minZ, benchZ)
        XCTAssertEqual(box.maxZ, benchZ + bench.height, accuracy: 1e-9)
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
            let dressed = world.scape.plots.filter { plot in
                let front = CGRect(x: plot.x, y: plot.y + plot.d - 3, width: plot.w, height: 3)
                return !plot.isCivic && planters.contains { front.contains($0.rotatedFootprintRect) }
            }
            XCTAssertGreaterThan(dressed.count, world.scape.plots.filter { !$0.isCivic }.count / 3, world.name)
        }
    }

    func testLampFootsClearStreetsAndPodiumWalls() {
        let foot = CityVoxelProps.lantern(emission: 0).groundFootHalfExtent
        for world in worlds {
            let roads = asphalt(world, includingParking: false)
            let slabs = slabs(world.scape)
            for lamp in world.scape.lamps {
                let rect = CGRect(x: lamp.0 - foot, y: lamp.1 - foot, width: foot * 2, height: foot * 2)
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) lamp at \(lamp) stands in asphalt")
                XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) lamp at \(lamp) straddles a podium")
            }
        }
    }

    func testParkingLotsClearTheirSurroundingsAndDrivewaysJoinRoadAsphalt() {
        for world in worlds {
            let lots = world.scape.parkingLots
            let target = world.name == "colby" ? 2...4 : 4...8
            XCTAssertTrue(target.contains(lots.count), "\(world.name) has \(lots.count) parking lots")
            let bounds = world.paths.groundWorldBounds
            let occupancy = world.paths.occupancy
            let network = world.scape.roadNetwork
            let roads = network.segments.filter { $0.layer != .country }.map(network.asphaltRect(for:))
            let cityPaint = world.paths.roadPaint[.city]?.asphalt
            let reserved: Set<CityOccupancy.Tag> = [.plot, .bridge, .campClearing, .campground]
            let obstacles = occupancy.footprints.filter { reserved.contains($0.tag) }.map(\.rect)
            let chasm = CityRenderer.worksChasmBounds(
                plots: world.scape.plots.filter(\.isCivic), groundWorldBounds: bounds, gate: world.scape.worksGate
            )
            let registeredLots = occupancy.footprints.filter { $0.tag == .parkingLot }.map(\.rect)
            let registeredAprons = occupancy.footprints.filter { $0.tag == .parkingDriveway }.map(\.rect)
            let registeredStalls = occupancy.footprints.filter { $0.tag == .parkingStall }.map(\.rect)
            for (index, lot) in lots.enumerated() {
                for rect in [lot.rect, lot.drivewayRect] {
                    XCTAssertTrue(bounds.contains(rect), "\(lot.id) extends beyond the terrain")
                    XCTAssertFalse(obstacles.contains { $0.intersects(rect) }, "\(lot.id) overlaps a plot, bridge or camp")
                    XCTAssertFalse(occupancy.touchesWater(rect, margin: 0), "\(lot.id) overlaps the river")
                    XCTAssertFalse(chasm?.intersects(rect) ?? false, "\(lot.id) overlaps the civic chasm")
                }
                XCTAssertFalse(lots.dropFirst(index + 1).contains { $0.rect.intersects(lot.rect) }, "\(lot.id) overlaps another lot")
                XCTAssertFalse(roads.contains { $0.intersects(lot.rect.insetBy(dx: 0.001, dy: 0.001)) },
                               "\(lot.id) encroaches on a road")
                XCTAssertTrue(registeredLots.contains(lot.rect))
                XCTAssertTrue(registeredAprons.contains(lot.drivewayRect))
                XCTAssertTrue(lot.rect.contains(lot.aisleRect))
                XCTAssertFalse(lot.stalls.isEmpty)
                 for stall in lot.stalls {
                     XCTAssertTrue(lot.rect.contains(stall.rect))
                     XCTAssertTrue(registeredStalls.contains(stall.rect))
                     let truck = CityActorFootprints.roadVehicleBounds(center: stall.center, heading: stall.heading, style: .serviceTruck)
                     XCTAssertTrue(stall.rect.insetBy(dx: 0.24, dy: 0.27).contains(truck), "\(lot.id) needs clearance at the bumper, sides and wheel stop")
                 }

                XCTAssertTrue(cityPaint?.contains(IsoProjection.project(lot.roadAccess.x, lot.roadAccess.y)) ?? false,
                              "\(lot.id) driveway misses painted street asphalt")
                XCTAssertTrue(lot.aisleRect.insetBy(dx: -0.001, dy: -0.001).contains(lot.aisleEntrance))
                let connector = [lot.rect, lot.drivewayRect] + roads
                let dx = lot.aisleEntrance.x - lot.roadAccess.x
                let dy = lot.aisleEntrance.y - lot.roadAccess.y
                let steps = max(1, Int(ceil(hypot(dx, dy) / 0.1)))
                for step in 0...steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    let point = CGPoint(x: lot.roadAccess.x + dx * t, y: lot.roadAccess.y + dy * t)
                    XCTAssertTrue(connector.contains { $0.insetBy(dx: -0.001, dy: -0.001).contains(point) },
                                  "\(lot.id) has a break between asphalt and aisle at \(point)")
                }
            }
        }
    }

    func testParkingPaintFlaresRoadMouthWithoutWideningThroatAndShowsWheelStopFaces() throws {
        for world in worlds {
            let paint = world.paths.parkingPaint
            for lot in world.scape.parkingLots {
                let drive = lot.drivewayRect
                let alongX = abs(lot.roadAccess.y - drive.midY) < 0.000_001
                let roadIsBefore = alongX ? lot.roadAccess.x < drive.midX : lot.roadAccess.y < drive.midY
                let roadEdge = alongX
                    ? (roadIsBefore ? drive.minX : drive.maxX) : (roadIsBefore ? drive.minY : drive.maxY)
                let insideRoadEdge = roadEdge + (roadIsBefore ? 0.02 : -0.02)
                let outsideShoulder = alongX ? drive.maxY + 0.22 : drive.maxX + 0.22
                let flaredMouth = alongX ? IsoProjection.project(insideRoadEdge, outsideShoulder)
                                         : IsoProjection.project(outsideShoulder, insideRoadEdge)
                let midThroat = alongX ? IsoProjection.project(drive.midX, outsideShoulder)
                                       : IsoProjection.project(outsideShoulder, drive.midY)
                XCTAssertTrue(paint.aprons.contains(flaredMouth), lot.id)
                XCTAssertFalse(paint.aprons.contains(midThroat), lot.id)

                let stall = try XCTUnwrap(lot.stalls.first)
                let head = stall.heading.dy < 0 ? stall.rect.minY : stall.rect.maxY
                let stopY = head - stall.heading.dy * 0.16
                let top = IsoProjection.project(stall.rect.midX, stopY, CityScale.world(3))
                let face = IsoProjection.project(stall.rect.midX, stopY + 0.054, CityScale.world(3) / 2)
                XCTAssertTrue(paint.stopTops.contains(top), lot.id)
                XCTAssertTrue(paint.stopFronts.contains(face), lot.id)
                XCTAssertFalse(paint.stopTops.contains(face), lot.id)
            }
        }
    }

    func testParallelBaysHugWideStreetCurbsClearOfJunctionsAndDriveways() throws {
        for world in worlds {
            let network = world.scape.roadNetwork
            let boulevards = network.segments.filter { $0.layer == .city && $0.hasSidewalks && $0.half >= 2.5 }
            let junctions = network.intersections.map {
                CGRect(x: $0.point.x - $0.verticalHalf, y: $0.point.y - $0.horizontalHalf,
                       width: 2 * $0.verticalHalf, height: 2 * $0.horizontalHalf)
            }
            let keepouts = network.crosswalks.map(\.band) + junctions
                + world.scape.parkingLots.map(\.drivewayRect) + [world.scape.bridgeDeck]
            XCTAssertFalse(world.scape.parkingBays.isEmpty, world.name)
            for bay in world.scape.parkingBays {
                XCTAssertFalse(keepouts.contains { $0.intersects(bay.footprint) }, "\(world.name) obstructed bay at \(bay.center)")
                let street = try XCTUnwrap(boulevards.first { street in
                    guard network.asphaltRect(for: street).contains(bay.footprint) else { return false }
                    if street.isHorizontal, bay.heading.dy == 0 {
                        return street.half - abs(bay.center.y - street.a.y) - bay.footprint.height / 2 < 0.5
                    }
                    if street.isVertical, bay.heading.dx == 0 {
                        return street.half - abs(bay.center.x - street.a.x) - bay.footprint.width / 2 < 0.5
                    }
                    return false
                }, "\(world.name) bay at \(bay.center) must lie parallel to a wide road's edge")
                let lane = CityRoadNetwork.rightLaneBounds(half: street.half, marking: street.marking)
                let curbward = street.isHorizontal ? abs(bay.center.y - street.a.y) : abs(bay.center.x - street.a.x)
                let truck = CityScale.Vehicle.serviceTruck
                XCTAssertGreaterThan(curbward - truck.width / 2, lane.upperBound, "parked truck must not occupy the travel strip")

                let asphalt = network.asphaltRect(for: street)
                let pull = abs((bay.roadAccess.x - bay.center.x) * bay.heading.dx
                              + (bay.roadAccess.y - bay.center.y) * bay.heading.dy)
                func withinManeuver(_ x: CGFloat, _ y: CGFloat) -> Bool {
                    abs((x - bay.center.x) * bay.heading.dx + (y - bay.center.y) * bay.heading.dy) <= pull + 0.001
                }
                let inbound = bay.route.inbound.segments.reversed().prefix { withinManeuver($0.startX, $0.startY) }
                let outbound = bay.route.outbound.segments.prefix { withinManeuver($0.endX, $0.endY) }
                XCTAssertFalse(inbound.isEmpty)
                XCTAssertFalse(outbound.isEmpty)
                for segment in Array(inbound) + outbound {
                    let h = CityVehicleHeading(direction: CGVector(dx: segment.endX - segment.startX,
                                                                   dy: segment.endY - segment.startY)).direction
                    // With fixed yaw, the swept AABB is the union of the endpoint boxes.
                    let start = CityActorFootprints.roadVehicleBounds(center: CGPoint(x: segment.startX, y: segment.startY),
                                                                     heading: h, style: truck)
                    let end = CityActorFootprints.roadVehicleBounds(center: CGPoint(x: segment.endX, y: segment.endY),
                                                                   heading: h, style: truck)
                    let sweep = start.union(end)
                    let innerEdge: CGFloat
                    if street.isHorizontal {
                        innerEdge = bay.center.y > street.a.y ? sweep.minY - street.a.y : street.a.y - sweep.maxY
                    } else {
                        innerEdge = bay.center.x > street.a.x ? sweep.minX - street.a.x : street.a.x - sweep.maxX
                    }
                    XCTAssertGreaterThan(innerEdge, lane.lowerBound, "\(world.name) parking turn crosses the center paint")
                    XCTAssertTrue(asphalt.contains(sweep), "\(world.name) parking turn clips the curb at \(bay.center)")
                    XCTAssertFalse(keepouts.contains { $0.intersects(sweep) }, "\(world.name) parking turn clips a crossing at \(bay.center)")
                    XCTAssertFalse(world.scape.parkingBays.contains { $0.center != bay.center && sweep.intersects($0.footprint) },
                                   "\(world.name) parking turn crosses a neighboring bay at \(bay.center)")
                }
            }
        }
    }

    func testEveryParkedCarFitsAStreetLevelStallOrBay() throws {
        for world in worlds {
            let plan = world.paths.placement
            let registered = world.paths.occupancy.footprints.filter { $0.tag == .parkedCar }.map(\.rect)
            let slabs = slabs(world.scape).map(\.rect)
            let lots = world.scape.parkingLots
            let bays = world.scape.parkingBays
            let commute = plan.commuteSpots.values.flatMap { $0 }
            let reserved = commute + Array(plan.fleetSpots.values)
            XCTAssertFalse(commute.isEmpty, world.name)
            let footprints = reserved.map(\.footprint)
            XCTAssertEqual(registered.count, footprints.count, "Only physical parking reservations belong in occupancy")
            for (index, footprint) in footprints.enumerated() {
                XCTAssertTrue(registered.contains(footprint), "\(world.name) unregistered \(footprint)")
                XCTAssertFalse(slabs.contains { $0.intersects(footprint) }, "\(world.name) \(footprint) clips a slab")
                XCTAssertFalse(footprints.dropFirst(index + 1).contains { $0.intersects(footprint) },
                               "\(world.name) overlapping parking placements at \(footprint)")
            }
            for spot in reserved {
                XCTAssertEqual(spot.surfaceZ, 0, world.name)
                switch spot.target {
                case let .lot(id, index):
                    let lot = try XCTUnwrap(lots.first { $0.id == id })
                    guard lot.stalls.indices.contains(index) else {
                        XCTFail("\(id) has no stall \(index)")
                        continue
                    }
                    let stall = lot.stalls[index]
                    XCTAssertEqual(spot.center, stall.center)
                    XCTAssertEqual(spot.heading, stall.heading)
                    XCTAssertTrue(stall.rect.contains(spot.footprint))
                case .bay:
                    XCTAssertTrue(bays.contains(spot), "\(world.name) commute target is not a street bay")
                }
            }

            let vehicleFrame = settledVehicles(in: world)
            let settled = vehicleFrame.commuteByPlotID
            XCTAssertFalse(settled.values.allSatisfy(\.isEmpty), "\(world.name) never showed a commuter")
            for (plotID, cars) in settled {
                for car in cars {
                    XCTAssertTrue(car.parked, car.id)
                    XCTAssertEqual(car.surfaceZ, 0, car.id)
                    XCTAssertEqual(CityVoxelVehicles.depthBox(for: car).minZ, 0, car.id)
                    let asset = try XCTUnwrap(vehicleFrame.assets[car.id])
                    let assigned = try XCTUnwrap(asset.spot)
                    XCTAssertEqual(asset.plotID, plotID)
                    XCTAssertEqual(asset.phase, .parked)
                    XCTAssertTrue(reserved.contains(assigned), "\(car.id) not in the physical parking inventory")
                    XCTAssertEqual(assigned.center, car.worldPosition)
                    XCTAssertEqual(assigned.heading, car.voxelHeading.direction)
                    XCTAssertTrue(assigned.footprint.contains(car.groundFootprint))
                }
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

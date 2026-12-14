import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelPavilionTests: XCTestCase {
    private func site(frontClearance: CGFloat = 2, crowdedRoof: Bool = false) throws -> (CityPlot, BuildingSpec) {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: .init(timeIntervalSinceReferenceDate: 700_000_000)))
        let source = try XCTUnwrap(scape.plots.first {
            let district = CityAtlasLayout.kind(for: $0.node)
            return district == .large || district == .metropolis
        })
        let building = BuildingSpec(ox: 1, oy: 1, bw: crowdedRoof ? 8 : 3.8, bd: crowdedRoof ? 6.5 : 3.4,
                                    h: 5.4, crackSeed: false, facade: RGB(r: 198, g: 175, b: 147),
                                    fixtures: crowdedRoof ? [.radarDish(dx: 0, dy: 0), .acUnit(dx: 0, dy: 0),
                                                             .waterTower(dx: 0, dy: 0)] : [])
        let plot = CityPlot(node: source.node, gpuIndex: 0, gpuCount: 1, plotID: "roof-test",
                            x: 0, y: 0, w: building.ox + building.bw + 2, d: building.oy + building.bd + frontClearance,
                            mode: .lit, buildings: [building], hasCrane: false)
        return (plot, building)
    }

    func testNoonHasReflectiveGlassAndSharesAStampAcrossOccupancyChanges() throws {
        let (plot, building) = try site()
        let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: 0)
        let plan = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: 10, ruin: nil).first)
        let room = try XCTUnwrap(plan.rooms.first)
        func pavilion(_ t: Double, occupied: Bool = true, era: CityRuntimeEra = .idle) -> CityRenderer.VoxelPavilion {
            let light = CityWindowLight(darkness: CityPalette.sample(t: t).night)
            let mask = RoomEmissionMask(plan: plan, occupied: occupied ? [room.id] : [], powered: true,
                                        light: light, material: .init(heat: 4, owner: true, running: true))
            let activity = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true,
                                                       windowLight: light, emission: mask)
            return .init(design: design, activity: activity, height: design.height, complete: true, plan: plan, era: era)
        }
        let noon = pavilion(0.5), dusk = pavilion(0.775), night = pavilion(0.96)
        let glass = noon.stack(building: building).rasterize(stride: 2).pixels.filter {
            $0.alpha > 0 && $0.material == .glass && $0.emissionGroup == UInt16(room.id.index + 1)
        }
        XCTAssertTrue(glass.contains { ($0.color >> 16) < ($0.color & 255) })
        func intensity(_ pavilion: CityRenderer.VoxelPavilion) -> Int {
            glass.reduce(0) { total, pixel in
                total + Int(pavilion.activity.emission.emission(Int(pixel.emissionGroup), maximum: pixel.emission))
            }
        }
        XCTAssertEqual(intensity(noon), 0)
        XCTAssertGreaterThan(intensity(dusk), 0)
        XCTAssertGreaterThan(intensity(night), intensity(dusk))
        XCTAssertEqual(intensity(pavilion(0.96, occupied: false)), 0)
        XCTAssertTrue(CityVoxelBuildings.lights(design, building: building, activity: noon.activity, night: 0, plan: plan).isEmpty)
        for other in [dusk, night, pavilion(0.96, occupied: false), pavilion(0.96, era: .citadel)] {
            XCTAssertEqual(noon.key(plotID: plot.id), other.key(plotID: plot.id))
            XCTAssertEqual(noon.silhouetteKey(plotID: plot.id), other.silhouetteKey(plotID: plot.id))
        }
        XCTAssertNotEqual(night.activity.emission, dusk.activity.emission)
        XCTAssertEqual(noon.activity.emission, pavilion(0.5, occupied: false).activity.emission)
    }

    func testSettledTiersAddRoomsWithoutRenumberingAndCornersShareOneLightSwitch() throws {
        let (source, _) = try site()
        let tower = BuildingSpec(ox: 1, oy: 1, bw: 7, bd: 6, h: 8, crackSeed: false,
                                 facade: RGB(r: 195, g: 174, b: 145),
                                 tiers: [.init(f0: 0, f1: 0.5, inset: 0), .init(f0: 0.5, f1: 1, inset: 0.3)],
                                 revealStage: 3)
        let plot = CityPlot(node: source.node, gpuIndex: 0, gpuCount: 1, plotID: "tiered",
                            x: 4, y: 10, w: 11, d: 10, mode: .lit, buildings: [tower], hasCrane: false)
        XCTAssertTrue(BuildingPlan.plans(for: plot, stage: 2, ruin: nil).isEmpty)
        let low = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: 3, ruin: nil).first)
        let full = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: 4, ruin: nil).first)
        let raised = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: 4, ruin: nil, reusing: [low]).first)
        XCTAssertEqual(raised.rooms, full.rooms)
        XCTAssertEqual(raised.apertures, full.apertures)
        XCTAssertEqual(BuildingPlan.completedRoomCount(for: plot, visible: []), full.rooms.count)
        XCTAssertEqual(BuildingPlan.completedRoomCount(for: plot, visible: [low]), full.rooms.count)
        XCTAssertGreaterThan(low.roomCapacity, 0)
        XCTAssertGreaterThan(full.roomCapacity, low.roomCapacity)
        XCTAssertEqual(Array(full.rooms.prefix(low.rooms.count)), low.rooms)
        XCTAssertLessThan(try XCTUnwrap(low.roofSockets.first?.anchor.z), try XCTUnwrap(full.roofSockets.first?.anchor.z))
        XCTAssertEqual(full.entrances.count, 1)
        let design = try XCTUnwrap(full.pavilion?.design)
        let ground = try XCTUnwrap(full.apertures.map(\.position.z).min())
        for socket in full.apertures where socket.position.z == ground && !socket.side {
            XCTAssertGreaterThanOrEqual(abs(socket.position.x - design.doorX), (design.doorW + socket.width) / 2 + 2)
        }
        let corner = try XCTUnwrap(full.rooms.first { $0.windows.count == 2 })
        let sockets = corner.windows.map { full.apertures[$0] }
        XCTAssertEqual(Set(sockets.map(\.side)), [true, false])
        XCTAssertTrue(sockets.allSatisfy { $0.room == corner.id })
        let mask = RoomEmissionMask(plan: full, occupied: [corner.id], powered: true, light: .night)
        var lights: [CityPixelLight] = []
        full.appendLights(to: &lights, emission: mask)
        XCTAssertEqual(lights.map(\.position), sockets.map { SIMD3<Float>($0.position) })
        let dark = RoomEmissionMask(plan: full, occupied: [corner.id], powered: false, light: .night)
        XCTAssertEqual(dark.emission(corner.id.index + 1, maximum: 200), 0)
        XCTAssertTrue(full.rooms.allSatisfy { mask.contains($0.id.index + 1) == ($0.id == corner.id) })
        for ruin in [RuinTier.quarantined, .abandoned, .collapsed] {
            let damaged = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: 4, ruin: ruin, reusing: [full]).first)
            XCTAssertEqual(damaged.apertures, full.apertures)
            XCTAssertTrue(damaged.operationalRooms.isEmpty)
            XCTAssertFalse(RoomEmissionMask(plan: damaged, occupied: [corner.id], powered: true, light: .night).hasRooms)
        }
    }

    func testCompletedCapacityMatchesActualMasonryAcrossAllPavilionVariants() throws {
        let (plot, building) = try site(crowdedRoof: true)
        for slot in 0..<10 {
            let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
            let full = CityVoxelBuildings.Masonry(design: design, building: building, height: design.height, complete: true)
            XCTAssertEqual(CityVoxelBuildings.Masonry.completedRoomCount(design: design, building: building),
                           full.inventory.count, "variant \(design.variants)")
        }
    }

    func testRoomMaskDoesNotAliasAcrossWordOrBuildingBoundaries() {
        let id = BuildingID(plotID: "lanes", slot: 1)
        var inventory = MasonryInventory()
        for i in 0..<130 {
            inventory.add(mass: 0, floor: i, side: false, distanceFromCorner: 0,
                          position: SIMD3(0, 0, i), width: 8, height: 8)
        }
        let plan = BuildingPlan(id: id, inventory: inventory, origin: .init(x: 0, y: 0, z: 0), operational: true,
                                entrances: [], roofSockets: [], physicalBounds: .init(x: 0, y: 0, w: 1, d: 1, z1: 4))
        let other = RoomID(building: BuildingID(plotID: id.plotID, slot: 0), index: 2)
        let mask = RoomEmissionMask(plan: plan, occupied: [plan.rooms[0].id, plan.rooms[63].id, plan.rooms[64].id,
                                                           plan.rooms[129].id, other], powered: true, light: .night)
        XCTAssertEqual((1...130).filter { mask.contains($0) }, [1, 64, 65, 130])
    }

    func testRoofReservationsKeepOpposedFixturesAndTelemetryApartOnEveryMasonryVariant() throws {
        let (plot, building) = try site(crowdedRoof: true)
        let activity = CityVoxelBuildings.Activity(state: .allocated, heat: 3, owner: true)
        var dormer = false, crossGable = false, turret = false
        for era in [CityRuntimeEra.idle, .citadel] {
            for slot in 0..<10 {
                let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
                let layout = CityVoxelBuildings.roofLayout(design: design, building: building, activity: activity,
                                                           era: era, telemetry: true)
                for (i, mount) in layout.mounts.enumerated() {
                    XCTAssertFalse(layout.mounts.dropFirst(i + 1).contains { $0.footprint.intersects(mount.footprint) },
                                   "\(era), variant \(design.variants): \(mount.kind)")
                    if case .dormer = mount.kind { dormer = true }
                    if case .crossGable = mount.kind { crossGable = true }
                    if mount.kind == .tower && design.turret { turret = true }
                }
                for kind in [CityVoxelBuildings.RoofLayout.Kind.tank, .pennant, .beacon, .cooler, .radar, .cistern, .chimney] {
                    let point = try XCTUnwrap(layout.point(for: kind), "roomy roof lost \(kind), variant \(design.variants)")
                    XCTAssertGreaterThan(point.z, design.top(building: building).z - 1)
                }
                let light = try XCTUnwrap(CityVoxelBuildings.lights(design, building: building, activity: activity,
                                                                    night: 1, era: era, layout: layout)
                    .first { $0.color == 0xffb43b })
                let owner = try XCTUnwrap(layout.point(for: .ownerLamp))
                XCTAssertEqual(light.position, SIMD3(Float(owner.x), Float(owner.y), Float(owner.z)))
            }
        }
        XCTAssertTrue(dormer && crossGable && turret)
    }

    func testKickoffRemovesFrontAwningButKeepsItBesideARightScaffold() throws {
        let (front, frontBuilding) = try site()
        let (right, rightBuilding) = try site(frontClearance: 0.35)
        func design(_ plot: CityPlot, _ building: BuildingSpec) throws -> CityVoxelBuildings.Design {
            try XCTUnwrap((0..<10).lazy.map { CityVoxelBuildings.Design(plot: plot, building: building, slot: $0) }
                .first { $0.variants == 2 })
        }
        let frontDesign = try design(front, frontBuilding), rightDesign = try design(right, rightBuilding)
        XCTAssertEqual(frontDesign.scaffoldFace, .front)
        XCTAssertEqual(rightDesign.scaffoldFace, .right)
        let activity = CityVoxelBuildings.Activity(state: .free, heat: 0, owner: false)
        func hasAwning(_ design: CityVoxelBuildings.Design, _ building: BuildingSpec, era: CityRuntimeEra) -> Bool {
            CityVoxelBuildings.stack(design: design, building: building, activity: activity, height: design.height,
                                     complete: true, era: era).rasterize().pixels.contains {
                $0.alpha > 0 && $0.material == .matte && $0.color == 0x526e93
            }
        }
        XCTAssertTrue(hasAwning(frontDesign, frontBuilding, era: .idle))
        XCTAssertFalse(hasAwning(frontDesign, frontBuilding, era: .kickoff))
        XCTAssertTrue(hasAwning(rightDesign, rightBuilding, era: .kickoff))
        let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: rightDesign, state: .free, height: rightDesign.height,
                                                           complete: true, era: .kickoff))
        let deck = site.worldRect(origin: .zero, site.deckX, site.deckY, site.deckWidth, site.deckFront - site.deckY)
        let pallet = try XCTUnwrap(rightDesign.kickoffPallet)
        let crates = CGRect(x: CityScale.world(pallet.x - 1), y: CityScale.world(pallet.y - 1),
                            width: CityScale.world(16), height: CityScale.world(30))
        XCTAssertFalse(deck.intersects(crates))
        XCTAssertTrue(CGRect(x: -rightBuilding.ox, y: -rightBuilding.oy, width: right.w, height: right.d).contains(crates))
    }
}

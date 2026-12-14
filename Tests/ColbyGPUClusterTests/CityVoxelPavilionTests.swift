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
        func activity(t: Double, occupancy: Int = 4) -> CityVoxelBuildings.Activity {
            .init(state: .allocated, heat: 4, occupancy: occupancy, owner: true,
                  windowLight: .init(darkness: CityPalette.sample(t: t).night))
        }
        func pavilion(_ activity: CityVoxelBuildings.Activity) -> CityRenderer.VoxelPavilion {
            .init(design: design, activity: activity, height: design.height, complete: true)
        }
        func glass(_ pavilion: CityRenderer.VoxelPavilion) -> [CityVoxelPixel] {
            pavilion.stack(building: building).rasterize(stride: 2).pixels.filter { $0.alpha > 0 && $0.material == .glass }
        }
        let noon = pavilion(activity(t: 0.50))
        let dusk = pavilion(activity(t: 0.775))
        let night = pavilion(activity(t: 0.96))
        let daytimeGlass = glass(noon)
        XCTAssertTrue(daytimeGlass.allSatisfy { $0.emission == 0 })
        XCTAssertTrue(daytimeGlass.contains { ($0.color >> 16) < ($0.color & 255) })
        let middayGlow = daytimeGlass.map(\.emission).max() ?? 0
        let duskGlow = glass(dusk).map(\.emission).max() ?? 0
        let nightGlow = glass(night).map(\.emission).max() ?? 0
        XCTAssertLessThan(middayGlow, duskGlow)
        XCTAssertLessThan(duskGlow, nightGlow)
        XCTAssertTrue(CityVoxelBuildings.lights(design, building: building, activity: noon.activity, night: 0).isEmpty)
        XCTAssertEqual(noon.key(plotID: plot.id), pavilion(activity(t: 0.58, occupancy: 1)).key(plotID: plot.id))
        XCTAssertNotEqual(noon.key(plotID: plot.id), dusk.key(plotID: plot.id))
        XCTAssertNotEqual(dusk.key(plotID: plot.id), night.key(plotID: plot.id))
    }

    func testRoofReservationsKeepOpposedFixturesAndTelemetryApartOnEveryMasonryVariant() throws {
        let (plot, building) = try site(crowdedRoof: true)
        let activity = CityVoxelBuildings.Activity(state: .allocated, heat: 3, occupancy: 4, owner: true)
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
        let activity = CityVoxelBuildings.Activity(state: .free, heat: 0, occupancy: 0, owner: false)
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

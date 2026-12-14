@testable import ColbyGPUCluster
import CoreGraphics
import XCTest

@MainActor
final class CityVoxelTerrainTests: XCTestCase {
    private static let scenarios: [(String, CityScape, CitySceneStaticPaths)] = [
        CityRenderHarness.colbySnapshot(), CityRenderHarness.demoSnapshot(),
    ].enumerated().map { index, snapshot in
        let scape = CityScape.build(snapshot: snapshot)
        return (index == 0 ? "colby" : "demo", scape, CitySceneStaticPaths(scape: scape))
    }

    private func field(occupancy: CityOccupancy = .init(), hills: [CitySceneStaticPaths.Hill] = [],
                       island: [(CGFloat, CGFloat)] = []) -> CityTerrainField {
        CityTerrainField(bounds: CGRect(x: 0, y: 0, width: 100, height: 92), roads: .empty,
                         occupancy: occupancy, reserves: [], hills: hills, island: island)
    }

    func testHighlandsHaveContinuousNorthWestCrestsAndSaddles() throws {
        let terrain = field()
        let north = stride(from: 6.25, through: 70.25, by: 0.5).map { x in
            (5...14).map { terrain.elevation(x, CGFloat($0) + 0.25) }.max() ?? 0
        }
        let west = stride(from: 6.25, through: 65.25, by: 0.5).map { y in
            (5...14).map { terrain.elevation(CGFloat($0) + 0.25, y) }.max() ?? 0
        }
        for arm in [north, west] {
            let low = try XCTUnwrap(arm.min()), high = try XCTUnwrap(arm.max())
            XCTAssertGreaterThan(low, 5, "a valley must not sever the highland ridge into isolated blocks")
            XCTAssertGreaterThan(high - low, 3, "the continuous ridge still needs saddles below its summits")
            XCTAssertTrue(zip(arm, arm.dropFirst()).allSatisfy { abs($0.0 - $0.1) <= 2 }, "no jump at an 8-wu chunk edge")
        }
        XCTAssertLessThan(terrain.elevation(50, 24), terrain.elevation(50, 10))
        XCTAssertLessThanOrEqual(terrain.elevation(48, 57), 1, "meadow shelves stay low")
    }

    func testAuthoredOutcropHeightControlsTerracedTop() {
        let hills = (1...4).map { height in
            CitySceneStaticPaths.Hill(x: 39.25 + CGFloat(height) * 11, y: 56.25, radius: 4.5, height: CGFloat(height))
        }
        let terrain = field(hills: hills)
        for hill in hills {
            XCTAssertEqual(terrain.elevation(hill.x, hill.y), hill.height, accuracy: 0.0001)
            let slope = terrain.elevation(hill.x + 2.5, hill.y)
            XCTAssertGreaterThan(slope, 0)
            XCTAssertLessThan(slope, hill.height)
        }
    }

    func testInfrastructureHasARealGradedSkirtAndRiverIsRecessed() {
        var occupancy = CityOccupancy()
        occupancy.register(rect: CGRect(x: 27, y: 6, width: 4, height: 6), tag: .plot)
        occupancy.register(polygon: [(69, 0), (74, 0), (74, 92), (69, 92)], tag: .river)
        let terrain = field(occupancy: occupancy, island: [(71, 30), (72, 30), (72, 34), (71, 34)])
        XCTAssertEqual(terrain.elevation(30.75, 8.25), 0)
        let inner = terrain.flatMask(31.75, 8.25), outer = terrain.flatMask(32.75, 8.25)
        XCTAssertGreaterThan(inner, 0)
        XCTAssertLessThan(inner, outer)
        XCTAssertLessThan(outer, 1)
        XCTAssertEqual(terrain.flatMask(33.75, 8.25), 1)
        XCTAssertEqual(terrain.elevation(70.5, 8.5), CityWaterline.surfaceZ)
        XCTAssertEqual(terrain.elevation(71.5, 32.5), 0)
        XCTAssertEqual(terrain.elevation(68.95, 8.5), 0, "the exact river polygon keeps dry banks at grade")
        XCTAssertLessThan(terrain.flatMask(67.75, 8.5), terrain.flatMask(66.75, 8.5))
    }

    func testChunkBoundsCoverTheTerrainAndStayLocal() {
        let terrain = field()
        for chunk in terrain.chunks {
            let box = chunk.box
            XCTAssertLessThanOrEqual(box.maxX - box.minX, CityTerrainField.chunkSide)
            XCTAssertLessThanOrEqual(box.maxY - box.minY, CityTerrainField.chunkSide)
            XCTAssertTrue(terrain.projectedBounds.contains(chunk.screenBounds))
            var tallest: CGFloat = 0
            for y in stride(from: box.minY + 0.25, to: box.maxY, by: CityTerrainField.pitch) {
                for x in stride(from: box.minX + 0.25, to: box.maxX, by: CityTerrainField.pitch) {
                    tallest = max(tallest, terrain.elevation(x, y))
                }
            }
            XCTAssertEqual(box.maxZ, tallest, accuracy: 0.0001)
        }
        let corner = IsoProjection.project(10, 10, terrain.elevation(10, 10))
        let crop = CGRect(x: corner.x - 2, y: corner.y - 2, width: 4, height: 4)
        let visible = terrain.visibleChunks(intersecting: crop)
        XCTAssertFalse(visible.isEmpty)
        XCTAssertLessThan(visible.count, terrain.chunks.count / 4)
    }

    func testLiveShoreAndInfrastructureRemainAtTheirAuthoredGrade() {
        for (name, scape, paths) in Self.scenarios {
            XCTAssertEqual(CityVoxelTerrain.auditHills(staticPaths: paths), 0, name)
            let terrain = paths.terrain
            let tags: Set<CityOccupancy.Tag> = [.plot, .parkingLot, .parkingDriveway, .campClearing, .activity]
            let water = paths.occupancy.polygons.filter { $0.tag == .river }
            for feature in paths.occupancy.footprints where tags.contains(feature.tag) {
                let center = CGPoint(x: feature.rect.midX, y: feature.rect.midY)
                guard !water.contains(where: { $0.contains(center) }) else { continue }
                if feature.tag == .plot, let canyon = paths.canyon,
                   canyon.landingSites.values.contains(where: { $0.footprint.contains(center) }) {
                    let elevation = terrain.elevation(center.x, center.y)
                    XCTAssertLessThan(elevation, 0, "\(name): the civic site must span the recessed riverbed")
                    XCTAssertGreaterThanOrEqual(elevation, CanyonTerrain.waterZ)
                } else {
                    XCTAssertEqual(terrain.elevation(center.x, center.y), 0, "\(name): \(feature.tag) at \(center)")
                }
            }
            for segment in scape.roadNetwork.segments where segment.hasSidewalks {
                let mid = CGPoint(x: (segment.a.x + segment.b.x) / 2, y: (segment.a.y + segment.b.y) / 2)
                let offset = segment.half + CityRoadNetwork.sidewalkWidth(forHalf: segment.half) * 0.9
                let p = segment.isHorizontal ? CGPoint(x: mid.x, y: mid.y + offset) : CGPoint(x: mid.x + offset, y: mid.y)
                guard !water.contains(where: { $0.contains(p) }) else { continue }
                XCTAssertEqual(terrain.elevation(p.x, p.y), 0, "\(name): sidewalk")
            }
            let corridor = paths.kaijuHabitat.corridor
            XCTAssertGreaterThan(corridor.length, 0, name)
            for leg in corridor.segments {
                let point = CGPoint(x: (leg.startX + leg.endX) / 2, y: (leg.startY + leg.endY) / 2)
                XCTAssertEqual(terrain.elevation(point.x, point.y), 0, "\(name): kaiju's route must not clip a shelf")
            }
            let titan = CityRenderer.sleepingTitanGeometry(worldBounds: terrain.bounds)
            let offset = CityRenderer.titanSpriteWorldOffset(for: titan, scape: scape, staticPaths: paths)
            let pin = CGPoint(x: titan.worldFootprintBounds.midX + offset.width, y: titan.worldFootprintBounds.midY + offset.height)
            for dx: CGFloat in [-14.5, 0, 14.5] {
                for dy: CGFloat in [-13, 0, 13] {
                    let p = CGPoint(x: pin.x + dx, y: pin.y + dy)
                    guard terrain.bounds.contains(p), !water.contains(where: { $0.contains(p) }) else { continue }
                    XCTAssertEqual(terrain.elevation(p.x, p.y), 0, "\(name): golem terrace")
                }
            }
        }
    }

    func testFoothillPinesOccupyBothRimsWithoutTreesOnTheInfrastructureSkirt() {
        var occupancy = CityOccupancy()
        let clearing = CGRect(x: 30, y: 15, width: 12, height: 12)
        occupancy.register(rect: clearing, tag: .campClearing)
        let terrain = field(occupancy: occupancy)
        let pines = terrain.foothillPines(avoiding: [], occupancy: occupancy)
        let north = pines.filter { $0.x > 30 && $0.y < 35 }
        let west = pines.filter { $0.y > 30 && $0.x < 35 }
        XCTAssertGreaterThan(north.count, 8)
        XCTAssertGreaterThan(west.count, 8)
        for tree in pines {
            let point = CGPoint(x: tree.x, y: tree.y)
            XCTAssertFalse(clearing.insetBy(dx: -1.9, dy: -1.9).contains(point))
            XCTAssertEqual(CityVoxelTree.model(for: tree), .pine)
            XCTAssertGreaterThanOrEqual(terrain.elevation(tree.x, tree.y), 2)
        }
    }

    func testAnElevatedPineUsesTheSameSupportForCullingDepthAndContact() throws {
        let (_, _, paths) = Self.scenarios[0]
        let tree = try XCTUnwrap(paths.forest.first { paths.forestSurfaceZ($0) >= 2 && CityVoxelTree.model(for: $0) == .pine })
        let base = paths.terrain.elevation(tree.x, tree.y)
        let entry = try XCTUnwrap(CityRenderer.worldDepthEntries(plots: [], forest: [tree], lamps: [],
                                                                voxel: true, forestSurfaceZ: paths.forestSurfaceZ).first)
        XCTAssertEqual(entry.box.minZ, base)
        let crown = CityVoxelTree.pine.visualBounds(tree, baseZ: base, includeWind: true)
        XCTAssertEqual(entry.screenBounds, crown)
        let foot = IsoProjection.project(tree.x, tree.y, base)
        XCTAssertTrue(try XCTUnwrap(paths.forestShadowReceiver(tree)).contains(foot))
        XCTAssertTrue(paths.forestIndices(intersecting: crown).contains { paths.forest[$0] == tree })
    }
}

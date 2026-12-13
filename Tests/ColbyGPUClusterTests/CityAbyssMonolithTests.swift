import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityAbyssMonolithTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func layout(_ snapshot: ClusterSnapshot) -> (CityFantasyLayout, CitySceneStaticPaths) {
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        return (CityWorldSimulation().fantasyLayout(scape: scape, staticPaths: paths, haunted: []), paths)
    }

    func testColbyAndDemoHaveDistinctClearLagoonMonoliths() throws {
        for snapshot in [CityRenderHarness.colbySnapshot(date: date), CityRenderHarness.demoSnapshot(date: date)] {
            let (layout, paths) = layout(snapshot)
            let site = try XCTUnwrap(layout.abyss)
            let rocks = layout.abyssMonoliths
            XCTAssertTrue((3...5).contains(rocks.count))
            XCTAssertEqual(Set(rocks.map(\.variant)).count, rocks.count)
            XCTAssertEqual(CityFantasyLayout.monolithAudit(rocks, abyss: site, occupancy: paths.occupancy,
                                                           bounds: paths.groundWorldBounds, ward: layout.wardCenter,
                                                           wardRadius: layout.wardRadius), [])
        }
    }

    func testPlacementSkipsAReservedOverhangAndAuditNamesIt() throws {
        let (layout, paths) = layout(CityRenderHarness.demoSnapshot(date: date))
        let site = try XCTUnwrap(layout.abyss)
        let rock = try XCTUnwrap(layout.abyssMonoliths.first)
        let rect = rock.footprint
        // A tiny prop at the outer edge of the silhouette, not at the pivot.
        let prop = CGRect(x: rect.minX, y: rect.midY, width: 0.08, height: 0.08)
        var occupied = paths.occupancy
        occupied.register(rect: prop, tag: .prop)
        let blocked = CityFantasyLayout.monolithAudit(layout.abyssMonoliths, abyss: site, occupancy: occupied,
                                                       bounds: paths.groundWorldBounds, ward: layout.wardCenter,
                                                       wardRadius: layout.wardRadius)
        XCTAssertTrue(blocked.contains("rlyeh[0] x occupancy"), "\(blocked)")
        let replacement = CityFantasyLayout.monolithSites(around: site, occupancy: occupied, bounds: paths.groundWorldBounds,
                                                          ward: layout.wardCenter, wardRadius: layout.wardRadius)
        XCTAssertTrue((3...5).contains(replacement.count))
        XCTAssertFalse(replacement.contains { $0.footprint.intersects(prop) })
    }

    func testAuditRejectsShallowsTrafficAndOverlappingMonoliths() throws {
        let (layout, paths) = layout(CityRenderHarness.demoSnapshot(date: date))
        let site = try XCTUnwrap(layout.abyss)
        let islandPoint = CityScape.riverPoint(CityShoreline.islandMid, lateral: CityScape.riverIslandLateral)
        let samples: [(CGPoint, String)] = [
            (site, "x cthulhu"),
            (CGPoint(x: islandPoint.x, y: islandPoint.y), "x island"),
            (CityVehicleSystem.ferryPath(0.8), "x ferry"),
            (CityRenderer.rowboatWorldAnchor, "x rowboat"),
            (CityVoxelWaterfront.pivot, "x port"),
            (layout.wardCenter, "x golem"),
        ]
        for (point, reason) in samples {
            let rock = CityAbyssMonolith(variant: 0, center: point)
            let failures = CityFantasyLayout.monolithViolations(rock, abyss: site, occupancy: paths.occupancy,
                                                                bounds: paths.groundWorldBounds, ward: layout.wardCenter,
                                                                wardRadius: layout.wardRadius)
            XCTAssertTrue(failures.contains(reason), "\(point): \(failures)")
        }
        let rock = try XCTUnwrap(layout.abyssMonoliths.first)
        let duplicate = CityFantasyLayout.monolithAudit(layout.abyssMonoliths + [rock], abyss: site,
                                                         occupancy: paths.occupancy, bounds: paths.groundWorldBounds,
                                                         ward: layout.wardCenter, wardRadius: layout.wardRadius)
        XCTAssertTrue(duplicate.contains("rlyeh[\(layout.abyssMonoliths.count)] x monolith"), "\(duplicate)")
    }

    func testBasaltCrownsTiltInOppositeDirectionsWithoutEmission() {
        func crownOffset(_ variant: Int) -> Double {
            let raster = CityAbyssBasalt.shapes[variant].stack().rasterize()
            XCTAssertFalse(raster.pixels.contains { $0.alpha > 0 && $0.emission > 0 })
            let rows = max(1, raster.height / 5)
            func meanX(_ span: Range<Int>) -> Double {
                var sum = 0, count = 0
                for y in span {
                    for x in 0..<raster.width {
                        guard raster.pixels[y * raster.width + x].alpha > 0 else { continue }
                        sum += x
                        count += 1
                    }
                }
                return Double(sum) / Double(max(1, count))
            }
            return meanX(0..<rows) - meanX((raster.height - rows)..<raster.height)
        }
        XCTAssertGreaterThan(crownOffset(0), 2)
        XCTAssertLessThan(crownOffset(2), -2)
    }
}

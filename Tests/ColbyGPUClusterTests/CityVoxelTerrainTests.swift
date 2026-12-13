@testable import ColbyGPUCluster
import CoreGraphics
import XCTest

@MainActor
final class CityVoxelTerrainTests: XCTestCase {
    private static let scenarios: [(String, CitySceneStaticPaths)] = [
        ("colby", CitySceneStaticPaths(scape: CityScape.build(snapshot: CityRenderHarness.colbySnapshot()))),
        ("demo", CitySceneStaticPaths(scape: CityScape.build(snapshot: CityRenderHarness.demoSnapshot()))),
    ]

    private struct Bounds {
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min, maxZ = Int.min

        init(_ bricks: [CityVoxelTerrain.Brick]) {
            for b in bricks {
                minX = min(minX, b.x); maxX = max(maxX, b.x + b.w)
                minY = min(minY, b.y); maxY = max(maxY, b.y + b.d)
                maxZ = max(maxZ, b.z + b.h)
            }
        }
    }

    /// Every stamp stays inside the footprint and height it reports, since
    /// the live queue sorts and culls it by exactly that box.
    private func assertFits<Stamp: CityTerrainStamp>(_ stamp: Stamp, file: StaticString = #filePath, line: UInt = #line) {
        let bricks = stamp.bricks()
        XCTAssertFalse(bricks.isEmpty, stamp.key, file: file, line: line)
        XCTAssertFalse(stamp.build().isEmpty, stamp.key, file: file, line: line)
        let bounds = Bounds(bricks)
        let texels = CityScale.groundTexelsPerWorldUnit / Stamp.scale
        let half = Int((stamp.halfExtent * texels).rounded())
        XCTAssertGreaterThanOrEqual(bounds.minX, -half, stamp.key, file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxX, half, stamp.key, file: file, line: line)
        XCTAssertGreaterThanOrEqual(bounds.minY, -half, stamp.key, file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.maxY, half, stamp.key, file: file, line: line)
        XCTAssertLessThanOrEqual(CGFloat(bounds.maxZ), stamp.height * texels + 1, stamp.key, file: file, line: line)
        XCTAssertGreaterThanOrEqual(CGFloat(bounds.maxZ), stamp.height * texels * 0.75, "\(stamp.key) is too flat",
                                    file: file, line: line)
    }

    func test_everyMassifFitsItsBoxAndKeepsSnowAboveTheSnowLine() {
        let massifs = CityVoxelTerrain.Massif.all
        XCTAssertEqual(Set(massifs.map(\.key)).count, massifs.count)
        for massif in massifs {
            assertFits(massif)
            let snow = massif.bricks().filter { CityVoxelTerrain.snowColors.contains($0.color) }
            if let line = massif.snowLine {
                XCTAssertFalse(snow.isEmpty, "\(massif.key) should carry snow")
                XCTAssertTrue(snow.allSatisfy { $0.z >= line }, "\(massif.key) has snow below its snow line")
            } else {
                XCTAssertTrue(snow.isEmpty, "\(massif.key) is a bare foothill")
            }
        }
    }

    func test_everyKnollIsALowMeadowMound() {
        let knolls = CityVoxelTerrain.Knoll.all
        XCTAssertEqual(Set(knolls.map(\.key)).count, knolls.count)
        for knoll in knolls {
            assertFits(knoll)
            XCTAssertLessThanOrEqual(knoll.height, 1.2, knoll.key)
        }
    }

    func test_peaksStayInsideTheirReservedTerrainSquares() {
        for (name, paths) in Self.scenarios {
            XCTAssertFalse(paths.mountains.isEmpty, name)
            for mountain in paths.mountains {
                let peaks = CityVoxelTerrain.peaks(of: mountain)
                XCTAssertEqual(peaks.count, 2)
                let reserved = [(mountain.companionX, mountain.companionY, mountain.companionRadius),
                                (mountain.x, mountain.y, mountain.radius)]
                for (peak, square) in zip(peaks, reserved) {
                    XCTAssertEqual(peak.x, square.0)
                    XCTAssertEqual(peak.y, square.1)
                    XCTAssertLessThanOrEqual(peak.massif.halfExtent, square.2 + 1, "\(name) peak @\(peak.x),\(peak.y)")
                    XCTAssertTrue(CityVoxelTerrain.Massif.all.contains(peak.massif))
                    XCTAssertEqual(peak.angle % 4, 0)
                }
            }
        }
    }

    func test_keptHillsAvoidRoadsPlotsLotsAndWater() {
        let infrastructure: Set<CityOccupancy.Tag> = [
            .road, .avenue, .intersection, .plot, .plotCore, .parkingLot, .parkingDriveway, .parkingStall,
            .bridge, .campground, .campClearing, .activity, .river,
        ]
        for (name, paths) in Self.scenarios {
            XCTAssertEqual(CityVoxelTerrain.auditHills(staticPaths: paths), 0, name)
            for hill in paths.hills {
                let rect = CityVoxelTerrain.hillFootprint(hill)
                XCTAssertTrue(CityVoxelTerrain.Knoll.all.contains(CityVoxelTerrain.Knoll(hill: hill)))
                XCTAssertLessThanOrEqual(CityVoxelTerrain.Knoll(hill: hill).halfExtent, hill.radius)
                XCTAssertFalse(paths.occupancy.touchesWater(rect, margin: CityVoxelTerrain.hillShoreMargin),
                               "\(name) hill @\(hill.x),\(hill.y) touches water")
                for footprint in paths.occupancy.footprints where infrastructure.contains(footprint.tag) {
                    XCTAssertFalse(footprint.rect.intersects(rect),
                                   "\(name) hill @\(hill.x),\(hill.y) overlaps \(footprint.tag.rawValue)")
                }
                for other in paths.hills where other != hill {
                    XCTAssertFalse(CityVoxelTerrain.hillFootprint(other).intersects(rect), "\(name) hills overlap")
                }
            }
        }
        XCTAssertFalse(Self.scenarios[0].1.hills.isEmpty, "the Colby meadow keeps some knolls")
    }
}

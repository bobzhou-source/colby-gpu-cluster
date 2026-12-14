import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

final class CityVoxelOutcropGeometryTests: XCTestCase {
    func testRadiusAndHeightControlIndependentTerrainDimensions() {
        let terrain = field()
        let y: CGFloat = 56.25
        let small: CGFloat = 40.25, wide: CGFloat = 60.25, tall: CGFloat = 80.25

        XCTAssertEqual(terrain.elevation(small, y), 4)
        XCTAssertEqual(terrain.elevation(wide, y), 4)
        XCTAssertEqual(terrain.elevation(tall, y), 5)
        XCTAssertGreaterThan(terrain.elevation(wide + 4.5, y), terrain.elevation(small + 4.5, y))
        XCTAssertLessThan(terrain.elevation(wide + 4.5, y), terrain.elevation(wide, y))
    }

    func testTranslatingTerrainMovesItsCellsAndCullingBoundsTogether() {
        let first = field()
        let second = field(dx: 7, dy: 11)
        let y: CGFloat = 56.25
        let peak: CGFloat = 40.25
        let origin = IsoProjection.project(0, 0, 0)
        let shifted = IsoProjection.project(7, 11, 0)
        let shift = CGPoint(x: shifted.x - origin.x, y: shifted.y - origin.y)

        for d in stride(from: CGFloat(-4), through: 4, by: CityTerrainField.pitch) {
            XCTAssertEqual(second.elevation(peak + d + 7, y + 11), first.elevation(peak + d, y))
        }
        let crest = IsoProjection.project(peak + 7, y + 11, second.elevation(peak + 7, y + 11))
        let local = CGRect(x: crest.x - 1, y: crest.y - 1, width: 2, height: 2)
        XCTAssertTrue(second.visibleChunks(intersecting: local).contains { index in
            let chunk = second.chunks[index]
            return chunk.box.footprint.contains(CGPoint(x: peak + 7, y: y + 11))
                && chunk.screenBounds.contains(crest)
                && chunk.box.maxZ >= 4
        })
        XCTAssertEqual(second.projectedBounds.minX, first.projectedBounds.minX + shift.x, accuracy: 1e-5)
        XCTAssertEqual(second.projectedBounds.minY, first.projectedBounds.minY + shift.y, accuracy: 1e-5)
        XCTAssertFalse(second.contactSurface(x: peak + 7, y: y + 11, radius: 1, z: 4).isEmpty)
    }

    private func field(dx: CGFloat = 0, dy: CGFloat = 0) -> CityTerrainField {
        let hills = [
            CitySceneStaticPaths.Hill(x: 40.25 + dx, y: 56.25 + dy, radius: 4, height: 4),
            CitySceneStaticPaths.Hill(x: 60.25 + dx, y: 56.25 + dy, radius: 8, height: 4),
            CitySceneStaticPaths.Hill(x: 80.25 + dx, y: 56.25 + dy, radius: 4, height: 5),
        ]
        return CityTerrainField(bounds: CGRect(x: dx, y: dy, width: 100, height: 92), roads: .empty,
                                occupancy: CityOccupancy(), reserves: [], hills: hills, island: [])
    }
}

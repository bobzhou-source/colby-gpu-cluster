import XCTest
@testable import ColbyGPUCluster

final class CityVoxelCampfireTests: XCTestCase {
    func testFourCampfireFramesHaveDistinctEmissiveSilhouettes() {
        let frames = (0..<CityVoxelProps.campfireFlameFrameCount).map {
            CityVoxelProps.campfire(frame: $0).rasterize()
        }
        XCTAssertEqual(frames.count, 4)

        let silhouettes = frames.map { frame in
            Set(frame.pixels.indices.compactMap { index -> SIMD2<Int>? in
                guard frame.pixels[index].emission > 0 else { return nil }
                return SIMD2(index % frame.width - Int(frame.anchor.x), index / frame.width - Int(frame.anchor.y))
            })
        }
        XCTAssertTrue(silhouettes.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(silhouettes).count, 4)
    }

    func testCoalsStayLowerAndSmallerThanEveryFlameFrame() throws {
        func extent(_ stack: CityVoxelStack) throws -> (top: CGFloat, count: Int) {
            let buffer = stack.rasterize()
            let top = try XCTUnwrap(buffer.pixels.firstIndex { $0.emission > 0 }) / buffer.width
            return (CGFloat(top) - buffer.anchor.y, buffer.pixels.count { $0.emission > 0 })
        }
        let coals = try extent(CityVoxelProps.campfireCoals())
        for frame in 0..<CityVoxelProps.campfireFlameFrameCount {
            let flame = try extent(CityVoxelProps.campfire(frame: frame))
            XCTAssertGreaterThan(coals.top, flame.top)
            XCTAssertLessThan(coals.count, flame.count)
        }
    }

    func testWeatherFXUsesProjectedGroundTexelPitch() {
        XCTAssertEqual(CityWeatherFX.fxTexel, IsoProjection.s / 36, accuracy: 0.000_001)
        XCTAssertEqual(CityWeatherFX.fxBlock, 2 * CityWeatherFX.fxTexel, accuracy: 0.000_001)
    }
}

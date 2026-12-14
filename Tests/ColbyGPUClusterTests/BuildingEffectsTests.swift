import XCTest
@testable import ColbyGPUCluster

final class BuildingEffectsTests: XCTestCase {
    func testLowLiftIslandCrystalsDoNotExtendBelowBedrock() {
        let thickness = CityVoxelProps.settledIslandDepth + 0.04
        let rock = CityVoxelProps.islandRockHeight(thickness)
        for waterfall in [false, true] {
            let model = CityVoxelProps.floatingIsland(width: 264, depth: 216, variant: 3, waterfall: waterfall,
                                                      era: .campus, crystalCount: 7, rockHeight: rock)
            let box = model.worldBox(at: .zero, scale: CityScale.islandScale)
            XCTAssertGreaterThanOrEqual(box.minZ, -thickness)
        }
    }

    func testExhaustOnlyThrowsSparksAtTheHotThreshold() {
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: nil), .cool)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 64.9), .cool)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 65), .warm)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 77.9), .warm)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 78), .ember)
    }
}

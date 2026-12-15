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

    func testThermalStrikeExcavatesOnlyItsTargetThenHeals() {
        let node = ClusterNode(name: "tower", gres: [], state: "allocated", status: .busy, stateLabel: "Allocated", jobs: [])
        let building = BuildingSpec(ox: 1, oy: 2, bw: 4, bd: 4, h: 8, crackSeed: false, facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 1, inset: 0)])
        let plot = CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 9, y: 12, w: 12, d: 9, mode: .lit, buildings: [building], hasCrane: false)
        let design = Pavilion.Design(plot: plot, building: building, slot: 0), id = BuildingID(plotID: plot.id, slot: 0)
        let origin = Pavilion.origin(plot: plot, building: building), hit = CGPoint(x: origin.x + 4, y: origin.y + 2)
        let pose = KaijuPose(x: hit.x + 12, y: hit.y, heading: -1, bob: 0, target: hit, strike: id, targetZ: 6.5)
        var activity = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: false)
        var tower: CityRenderer.VoxelPavilion { .init(design: design, activity: activity, height: design.height, complete: true) }
        func render() -> CityVoxelBuffer { tower.stack(building: building).rasterize(stride: 2) }
        func depth(_ image: CityVoxelBuffer) -> Float {
            let point = IsoProjection.project(4, 2, pose.targetZ), scale = CityScale.groundTexelsPerWorldUnit / (2 * IsoProjection.s)
            let x = Int(image.anchor.x + (point.x - IsoProjection.ox) * scale)
            let y = Int(image.anchor.y + (point.y - IsoProjection.oy) * scale)
            return image.pixels[y * image.width + x].z * 2 }
        let healthy = render(), intact = tower.silhouetteKey(plotID: plot.id)
        activity.aim(pose, scorch: 1, id: .init(plotID: plot.id, slot: 1), origin: origin)
        XCTAssertEqual(tower.silhouetteKey(plotID: plot.id), intact)
        activity.aim(pose, scorch: 1, id: id, origin: origin)
        let blasted = render(), silhouette = tower.silhouetteKey(plotID: plot.id)
        XCTAssertNotEqual(silhouette, intact)
        XCTAssertFalse(tower.separateFittings)
        XCTAssertLessThan(depth(blasted), depth(healthy) - 12, "The ray through the targeted facade must reach the recessed interior")
        XCTAssertTrue(blasted.pixels.contains { $0.z > 70 && $0.color == CityVoxelRuins.char && $0.material == .slate })
        XCTAssertTrue(blasted.pixels.contains { $0.z > 70 && $0.color == CityVoxelRuins.emberCore && $0.emission > 180 })
        activity.aim(pose, scorch: 0.01, id: id, origin: origin)
        XCTAssertEqual(tower.silhouetteKey(plotID: plot.id), silhouette)
        activity.aim(pose, scorch: 0, id: id, origin: origin)
        XCTAssertEqual(tower.silhouetteKey(plotID: plot.id), intact)
        XCTAssertTrue(tower.separateFittings)
        let healed = render()
        XCTAssertEqual(healed.anchor, healthy.anchor)
        XCTAssertTrue(healed.pixels.elementsEqual(healthy.pixels) {
            $0.alpha == $1.alpha && $0.z == $1.z && $0.color == $1.color && $0.emission == $1.emission })
    }

    func testExhaustOnlyThrowsSparksAtTheHotThreshold() {
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: nil), .cool)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 64.9), .cool)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 65), .warm)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 77.9), .warm)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 78), .ember)
    }
}

import XCTest
import VoxelEngine
import WorldSim
@testable import GodWorld
@testable import ColbyGPUCluster

final class CityPlaceArtTests: XCTestCase {
    private let art = CityPlaceArt()

    func testGroveAndCampUseOriginalGeometry() {
        let tree = art.tree(.blossom, variant: 0)
        XCTAssertEqual(tree.boxes, CityVoxelTree.cherry.build().engineBoxes())
        XCTAssertEqual(tree.scale, Float(CityVoxelTree.cherry.scale(Tree(x: 0, y: 0, size: Tree.plotSizes.lowerBound))))
        XCTAssertEqual(art.shrub(2), CityVoxelTree.shrub(variant: 2).engineBoxes())
        let tent = Houses.Look(kind: "house", seed: 1)
        for lit in [true, false] {
            XCTAssertEqual(Houses.model(tent, art: art, lit: lit).boxes, CityVoxelProps.campTent(index: 1, occupied: lit).engineBoxes())
        }
    }

    func testConstructionAndRuinRetainLowerSilhouette() {
        var look = Houses.Look(kind: "house", tier: 3)
        func height() -> Float { Houses.model(look, art: art, lit: false).boxes.map(\.high.z).max() ?? 0 }
        let finished = height()
        look.stage = 4
        let rising = height()
        look.stage = -1
        let ruin = height()
        XCTAssertGreaterThan(finished, rising)
        XCTAssertGreaterThan(rising, ruin)
        XCTAssertGreaterThan(ruin, 0)
    }

    func testHelmedBoatsNeverSwapHullOnChangingPosture() throws {
        var models: [ModelID: [VoxelEngine.Box]] = [:]
        for case let .define(id, boxes) in Figures.boats(art) { models[id] = boxes }
        let ferry = CityVoxelWatercraft.boardedFerry(lit: false, port: nil, starboard: nil, trim: 0).engineBoxes()
        XCTAssertEqual(Houses.model(.init(kind: "ferryBoat"), art: art, lit: false).boxes, ferry)
        for kind in [BodyKind.fishingBoat, .tradeBoat, .ferryBoat] {
            let costumes = Figures.costumes.filter { $0.kind == kind.rawValue }
            for posture in FiguresMonsters.Act.allCases.flatMap(\.postures) {
                let costume = try XCTUnwrap(costumes.first { $0.posture == posture.rawValue })
                for frame in costume.frames.flatMap({ $0 }) { XCTAssertFalse(try XCTUnwrap(models[frame]).isEmpty) }
                if kind == .ferryBoat && !costume.fallen { XCTAssertEqual(models[costume.frames[0][0]], ferry) }
            }
        }
    }
}

import XCTest
import VoxelEngine
import WorldSim
@testable import GodWorld
@testable import ColbyGPUCluster

final class CityPlaceArtTests: XCTestCase {
    private let art = CityPlaceArt()

    func testGrowthHasColourAndShading() {
        for g in GodWorld.Growth.allCases where g.isPlant || g == .coral {
            for b in GodWorld.Biome.allCases { for v in 0..<3 { for stage in 0...(g == .wheat ? 2 : 0) {
                for condition in Plants.Condition.allCases where g == .tree || condition == .healthy || condition == .tainted {
                    let boxes = Plants.model(g, b, v, stage, condition, art: art).boxes
                    let colours = Set(boxes.map(\.color))
                    XCTAssertTrue(colours.contains { max($0 >> 16, $0 >> 8 & 255, $0 & 255) > 64 }, "\(g) \(b) \(condition)")
                    XCTAssertGreaterThan(colours.count, 1, "\(g) \(b) \(condition)")
                }
            } } }
        }
    }

    func testGroveAndCampUseOriginalGeometry() {
        let tree = Plants.model(.tree, .blossom, 0, 2, art: art)
        XCTAssertEqual(tree.boxes, CityVoxelTree.cherry.build().engineBoxes())
        XCTAssertEqual(tree.scale, Float(CityVoxelTree.cherry.scale(Tree(x: 0, y: 0, size: Tree.plotSizes.lowerBound))))
        XCTAssertEqual(Plants.model(.bush, .meadow, 2, 2, art: art).boxes, CityVoxelTree.shrub(variant: 2).engineBoxes())
        let sapling = Plants.model(.tree, .blossom, 0, 0, art: art)
        XCTAssertLessThan((sapling.boxes.map(\.high.z).max() ?? 0) * sapling.scale * Picture.plantScale(.tree, 0), (tree.boxes.map(\.high.z).max() ?? 0) * tree.scale)
        for state in [Plants.Condition.charred, .smouldering] {
            let stump = Plants.model(.tree, .blossom, 0, 2, state, art: art)
            XCTAssertFalse(stump.boxes.contains { $0.material == .foliage })
            XCTAssertEqual(stump.boxes.contains { $0.emission > 0 }, state == .smouldering)
        }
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

    func testThunderTracksBothStrikePointsOnce() {
        var tracker = CitySoundscape.Tracker(), slot = CitySoundscape.Slot()
        slot.scene.simTime = 5
        slot.scene.center = [250, 30]
        slot.scene.halfW = 100
        slot.scene.radius = 500
        let hits = [LightningStrike(id: 1, at: [2, 4, 1], since: 4.9, age: 0.1, pulse: 0.3),
                    LightningStrike(id: 2, at: [4, 2, 0], since: 4.9, age: 0.1, pulse: 0.3)]
        tracker.thunder(hits, in: slot.scene)
        tracker.thunder(hits, in: slot.scene)
        let result = tracker.finish(&slot)
        XCTAssertEqual(result.scene.events, 2)
        let a = result.events.0, b = result.events.1
        XCTAssertEqual(a.simTime, 4.9, accuracy: 0.0001)
        XCTAssertLessThan(a.pan * b.pan, 0)
        let p = IsoProjection.project(2, 4, 1)
        XCTAssertTrue([a.source, b.source].contains(SIMD2(Float(p.x), Float(p.y))))
    }

    func testCityStrikeAndDecay() {
        for time in [0.0, 0.12, 0.16, 0.27, 0.41] {
            XCTAssertEqual(art.lightning(age: time), Float(CityWeatherFX.lightningPulse(time)))
        }
        XCTAssertNotNil(art.blast(at: .zero, id: 1, age: 0, energy: 27))
        XCTAssertNil(art.blast(at: .zero, id: 1, age: 0.4, energy: 27))
    }

    func testFerryQuarterTurnAndPassengerLimit() throws {
        let a = art.ferryLamp(.zero, yaw: 0).position, b = art.ferryLamp(.zero, yaw: 4).position
        XCTAssertEqual(b.x, -a.y, accuracy: 0.0001)
        XCTAssertEqual(b.y, a.x, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(art.ferrySeat(0, at: .zero, yaw: 4)).heading, 64)
        XCTAssertEqual(try XCTUnwrap(art.ferrySeat(1, at: .zero, yaw: 4)).heading, 192)
        XCTAssertNil(art.ferrySeat(2, at: .zero, yaw: 4))
        XCTAssertEqual(art.prop("ferryBoat", variant: 0, lit: false, load: 2), art.prop("ferryBoat", variant: 0, lit: false, load: 0))
    }

    func testHelmedBoatsNeverSwapHullOnChangingPosture() throws {
        var models: [ModelID: [VoxelEngine.Box]] = [:]
        for case let .define(id, boxes) in Figures.boats(art) { models[id] = boxes }
        let ferry = CityVoxelWatercraft.boardedFerry(lit: false, port: nil, starboard: nil, trim: 0).engineBoxes()
        XCTAssertEqual(Houses.model(.init(kind: "ferryBoat"), art: art, lit: false).boxes, ferry)
        for kind in [BodyKind.fishingBoat, .tradeBoat, .ferryBoat] {
            let costumes = Figures.costumes.filter { $0.kind == kind.rawValue }
            func hull(_ pose: Posture, _ beat: Int = 0) throws -> [VoxelEngine.Box] {
                let costume = try XCTUnwrap(costumes.first { $0.posture == pose.rawValue })
                return try XCTUnwrap(models[costume.frames[0][beat]])
            }
            let floating = try hull(.standing), wreck = try hull(.dead)
            XCTAssertNotEqual(try hull(.walking), try hull(.walking, 1))
            XCTAssertNotEqual(try hull(.striking, 1), floating)
            XCTAssertLessThan(wreck.map(\.high.z).max() ?? 0, floating.map(\.high.z).max() ?? 0)
            XCTAssertTrue(floating.allSatisfy { $0.low.z >= 0 })
            for posture in FiguresMonsters.Act.allCases.flatMap(\.postures) {
                let costume = try XCTUnwrap(costumes.first { $0.posture == posture.rawValue })
                for frame in costume.frames.flatMap({ $0 }) { XCTAssertFalse(try XCTUnwrap(models[frame]).isEmpty) }
                if kind == .ferryBoat && !costume.fallen { XCTAssertEqual(models[costume.frames[0][0]], ferry) }
            }
        }
    }
}

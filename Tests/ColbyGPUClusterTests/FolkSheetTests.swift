import XCTest
import VoxelEngine
import WorldSim
@testable import GodWorld
@testable import ColbyGPUCluster

final class FolkSheetTests: XCTestCase {
    func testInventory() throws {
        guard let out = ProcessInfo.processInfo.environment["CGC_STRIP"] else { throw XCTSkip() }
        let city = CityWardrobe.shared
        Figures.fitCity(city.models, city.costumes)
        let costumes = CityWardrobe.realm.costumes + Figures.costumes
        var models: [ModelID: [Box]] = [:], text = ""
        let clothes: [FiguresPeoples.Wear] = [.init(dress: .child), .init(dress: .crown, weapon: .sword), .init(dress: .armour, weapon: .axe), .init(tool: .pick)]
        for case let .define(id, boxes) in CityWardrobe.realm.models + Figures.models { models[id] = boxes }
        func record(_ group: String, _ name: String, _ boxes: [Box], _ cloth: SIMD2<UInt32> = .zero, scale: Float = 1) {
            for b in boxes { let l = b.low * scale, h = b.high * scale, c = b.color == CrowdCostume.coat ? cloth.x : b.color == CrowdCostume.trousers ? cloth.y : b.color == CrowdCostume.metal ? 0xACB9C6 : b.color
                text += "\(group) \(name) \(l.x) \(l.y) \(l.z) \(h.x) \(h.y) \(h.z) \(c) \(b.emission)\n" }
        }
        func add(_ kind: BodyKind, _ posture: Posture, _ group: String, build: Int = 0, onlyCity: Bool = false) {
            guard let c = (onlyCity ? city.costumes : costumes).last(where: { $0.kind == kind.rawValue && $0.posture == posture.rawValue }), !c.frames.isEmpty, let id = c.frames[build % c.frames.count].first, let boxes = models[id] else { return }
            record(group, "\(kind)", boxes, c.cloth.first ?? .zero)
        }
        for k in BodyKind.allCases where k.rawValue < 10 || k.isOfTheRealm {
            if k.rawValue < 10 { add(k, .standing, "city", onlyCity: true); add(k, .walking, "cityWalk", onlyCity: true) }
            add(k, .standing, "game"); add(k, .walking, "walk"); add(k, .sleeping, "sleep"); add(k, .dead, "dead")
        }
        for w in clothes { add(.civilian, w.tool == nil ? .standing : .working, "wear\(w.byte)", build: Int(w.byte)) }
        for k in [BodyKind.crystalfolk, .elf] {
            for case let .define(id, b) in FiguresPeoples.define(k, look: 4 << 8) { models[id] = b }
        }
        for k in [BodyKind.civilian, .crystalfolk, .elf] {
            for (p, group) in [(Posture.dead, "childDead"), (.sleeping, "childSleep"), (.walking, "childWalk"), (.standing, "child")] { add(k, p, group, build: 4) }
        }
        record("city", "butterfly", [CityCast.spark(CityCast.butterfly(0), glow: 0)])
        record("city", "firefly", [CityCast.spark(0xF6FFA2, glow: 255)])
        for c in city.costumes {
            for (id, r) in c.close where !r.lies {
                let gun = r.coarse.filter { $0.material == .metal }
                if gun.count >= 5 { XCTAssertTrue(gun.contains { $0.high - $0.low == SIMD3<Float>(5, 3, 4) }, id) }
            }
        }
        record("city", "alien", CityVoxelFantasy.scout(beat: 0, walking: false, scanning: false).engineBoxes())
        record("city", "crow", CityBirdModels.woodBird(beat: 0).engineBoxes(), scale: Float(CityScale.woodBirdScale))
        record("city", "swift", CityVoxelFantasy.dragonSwift(beat: 0).engineBoxes(), scale: Float(CityVoxelFantasy.dragonSwiftScale))
        record("city", "gull", CityBirdModels.stack(beat: 0).engineBoxes(), scale: Float(CityBirdModels.scale))
        record("city", "fairyRing", CityVoxelFantasy.fairyRing(lush: true).engineBoxes())
        try text.write(to: URL(fileURLWithPath: out).appendingPathComponent("figures.txt"), atomically: true, encoding: .utf8)
    }
}

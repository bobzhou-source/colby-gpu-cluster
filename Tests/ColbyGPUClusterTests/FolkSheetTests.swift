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
        let costumes = city.costumes + Figures.costumes
        var models: [ModelID: [Box]] = [:], text = ""
        let clothes: [FiguresPeoples.Wear] = [.init(dress: .child), .init(dress: .crown, weapon: .sword), .init(dress: .armour, weapon: .axe), .init(tool: .pick)]
        for case let .define(id, boxes) in city.models + Figures.models + clothes.flatMap({ FiguresPeoples.define(.civilian, look: UInt16($0.byte) << 8) }) { models[id] = boxes }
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
        record("city", "alien", CityVoxelFantasy.scout(beat: 0, walking: false, scanning: false).engineBoxes())
        record("city", "crow", CityBirdModels.woodBird(beat: 0).engineBoxes(), scale: Float(CityScale.woodBirdScale))
        record("city", "swift", CityVoxelFantasy.dragonSwift(beat: 0).engineBoxes(), scale: Float(CityVoxelFantasy.dragonSwiftScale))
        record("city", "gull", CityBirdModels.stack(beat: 0).engineBoxes(), scale: Float(CityBirdModels.scale))
        record("city", "fairyRing", CityVoxelFantasy.fairyRing(lush: true).engineBoxes())
        try text.write(to: URL(fileURLWithPath: out).appendingPathComponent("figures.txt"), atomically: true, encoding: .utf8)
    }
}

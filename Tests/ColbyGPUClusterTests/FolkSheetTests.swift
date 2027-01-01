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
        for k in [BodyKind.hazmat, .rifle, .heavy] {
            for p in [Posture.standing, .walking, .working] {
                add(k, p, "city-\(p)", onlyCity: true); add(k, p, "game-\(p)")
            }
        }
        for k in [BodyKind.civilian, .orc, .elf, .dwarf, .crystalfolk, .mossfolk, .skeleton, .vampire, .bat] {
            for case let .define(id, b) in FiguresPeoples.define(k, look: 4 << 8) { models[id] = b }
            for p in [Posture.standing, .dead, .running] {
                guard let c = costumes.last(where: { $0.kind == k.rawValue && $0.posture == p.rawValue }) else { continue }
                for build in [0, 4] where build < c.frames.count {
                    guard let id = c.frames[build].first, let b = models[id] else { continue }
                    for size in [21, 26, 32, 38, 44] {
                        let body = FigureSize.cut(b, size: Float(size) / 32, joints: c.joints[id])
                        record("size-\(p)-\(build)-\(size)", "\(k)", body.boxes, c.cloth.first ?? .zero)
                    }
                }
            }
        }
        var table = [String]()
        for (name, species) in Lore.species {
            let entry = Lore.find(.species, name)
            var add = entry?.add[.size] ?? 0, times = entry?.times[.size] ?? 1
            for t in species.traits { let m = Lore.find(.trait, t); add += m?.add[.size] ?? 0; times *= m?.times[.size] ?? 1 }
            let raw = (Stats.plain[.size] + add) * times, size = Figures.stature(raw, species: name)
            func extent(_ p: Posture) -> String {
                let available = costumes.filter { $0.kind == species.kind.rawValue }
                guard let c = available.last(where: { $0.posture == p.rawValue }) ?? available.last(where: { $0.posture == 0 }), let id = c.frames.first?.first, let b = models[id] else { return "missing" }
                let body = FigureSize.cut(b, size: size, joints: c.joints[id]).boxes
                return String(Int(((body.map(\.high.z).max() ?? 0) - (body.map(\.low.z).min() ?? 0)).rounded()))
            }
            table.append("\(name)\t\(species.kind)\t\(raw)\t\(size)\t\(extent(.standing))\t\(extent(.dead))\t1/36\t1/36")
        }
        try table.joined(separator: "\n").write(to: URL(fileURLWithPath: out).appendingPathComponent("heights.tsv"), atomically: true, encoding: .utf8)
        record("city", "alien", CityVoxelFantasy.scout(beat: 0, walking: false, scanning: false).engineBoxes())
        record("city", "crow", CityBirdModels.woodBird(beat: 0).engineBoxes(), scale: Float(CityScale.woodBirdScale))
        record("city", "swift", CityVoxelFantasy.dragonSwift(beat: 0).engineBoxes(), scale: Float(CityVoxelFantasy.dragonSwiftScale))
        record("city", "gull", CityBirdModels.stack(beat: 0).engineBoxes(), scale: Float(CityBirdModels.scale))
        record("city", "fairyRing", CityVoxelFantasy.fairyRing(lush: true).engineBoxes())
        try text.write(to: URL(fileURLWithPath: out).appendingPathComponent("figures.txt"), atomically: true, encoding: .utf8)
    }
}

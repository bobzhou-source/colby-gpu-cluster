import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class GiftsLooseTests: XCTestCase {
    private func puts(_ r: Realm) -> [(InstanceID, Instance)] {
        r.news.scene.compactMap { if case let .put(id, x) = $0, x.model.hasPrefix("god.gear.") { return (id, x) }; return nil }
    }

    func testLegendOutlastsThePuffAndGoesIntoTheHand() throws {
        let t = Trial(), r = t.r, land = r.part(LandDomain.self), gear = r.part(GiftsDomain.self).loose
        t.wield("gifts.legend", 20, 20)
        let k = try XCTUnwrap(r.items.values.first { $0.rarity == .legendary }?.id)
        t.run(4.0 / 30); land.draw(r)
        let (id, x) = try XCTUnwrap(puts(r).first)
        XCTAssertTrue(x.castsShadow); XCTAssertFalse(x.solid)
        XCTAssertTrue(r.news.scene.contains { if case let .define(m, b) = $0, m == x.model { return b.contains { $0.emission > 0 } }; return false })
        r.news.scene.removeAll()
        t.run(68.0 / 30); land.draw(r)
        XCTAssertEqual(r.steps, 72); XCTAssertEqual(r.items[k]?.holder, .ground(r.land.index([20, 20])!))
        XCTAssertNotNil(gear.bounds[k]); XCTAssertFalse(r.news.scene.contains { if case .remove(id) = $0 { return true }; return false })
        print("step 72: \(r.items[k]!.kind), \(r.items[k]!.holder), \(x.model)")
        let u = Trial(), (s, l) = try Realm.read(r.saved()); try u.r.open(s, l)
        u.r.part(LandDomain.self).draw(u.r)
        XCTAssertEqual(puts(u.r).first?.1.model, x.model)
        let owner = try XCTUnwrap(r.create("human", at: [20, 20]))
        r.give(k, to: owner); land.draw(r)
        XCTAssertNil(gear.bounds[k]); XCTAssertEqual(r.items[k]?.holder, .being(owner))
        XCTAssertTrue(r.news.scene.contains { if case .remove(id) = $0 { return true }; return false })
    }

    func testDryGearLastsUntilEtchantConsumesIt() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self), land = r.part(LandDomain.self)
        let k = try XCTUnwrap(g.forge("sword", of: "copper", for: .ground(10), r))
        land.draw(r); let id = try XCTUnwrap(puts(r).first?.0)
        // A year and a half in the grass.
        for _ in 0..<90 { g.tidy(r, age: true) }
        XCTAssertEqual(r.items[k]?.wear ?? 0, 0.75, accuracy: 0.01)
        r.land.edit(10) { $0.cover = .etchant; $0.depth = 3 }
        g.tidy(r, age: true); land.draw(r)
        XCTAssertEqual(r.items[k]?.wear ?? 0, 0.5, accuracy: 0.01); XCTAssertNotNil(g.loose.bounds[k])
        for _ in 0..<3 { g.tidy(r, age: true) }
        land.draw(r)
        XCTAssertNil(r.items[k]); XCTAssertNil(g.loose.bounds[k])
        XCTAssertEqual(r.counts["dissolved in etchant"], 1)
        XCTAssertTrue(r.news.scene.contains { if case .remove(id) = $0 { return true }; return false })
    }

    func testWhatNobodyTakesWeathersAwayAndALegendDoesNot() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self)
        let k = try XCTUnwrap(g.forge("sword", of: "copper", for: .ground(10), r)), old = try XCTUnwrap(g.forge("hammer", of: "moonstone", for: .ground(12), qualities: ["heavy": 5], r))
        for _ in 0..<400 { g.tidy(r, age: true) }
        XCTAssertNil(r.items[k]); XCTAssertEqual(r.counts["weathered away"], 1); XCTAssertEqual(r.items[old]?.wear, 1)
    }

    func testPileShowsTheLegendAndMakesRoomAfterPickup() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self), land = r.part(LandDomain.self)
        for kind in ["boots", "axe", "amulet", "ring"] { g.forge(kind, of: "brass", for: .ground(99), r) }
        let k = try XCTUnwrap(g.forge("hammer", of: "gold", for: .ground(99), qualities: ["heavy": 5], r))
        land.draw(r)
        let pile = g.loose.bounds.values.sorted { $0.low.y < $1.low.y }
        XCTAssertEqual(pile.count, 3); XCTAssertNotNil(g.loose.bounds[k])
        for (a, b) in zip(pile, pile.dropFirst()) { XCTAssertLessThan(a.high.y, b.low.y) }
        let owner = try XCTUnwrap(r.create("human", at: [20, 20]))
        r.give(k, to: owner); land.draw(r)
        XCTAssertNil(g.loose.bounds[k]); XCTAssertEqual(g.loose.bounds.count, 3)
        r.news.scene.removeAll(); land.draw(r, whole: true)
        XCTAssertEqual(puts(r).count, 3)
    }

    func testHandAndGrassShareTheBlade() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self)
        let owner = try XCTUnwrap(r.create("human", at: [20, 20]) { $0.isGrown = true })
        let k = try XCTUnwrap(g.forge("sword", of: "cobalt", for: .being(owner), r))
        let wear = Figures.wear(r.souls[owner]!, 0, r)
        var tuning = t.hamlet.bodies[Int(owner.index)].tuning
        tuning.metal = 0; Figures.dress(owner, &tuning, r)
        let rig = FiguresPeoples.Rig(Figures.townFit, wear, .stand, 0)
        var hand = FiguresPeoples.Clay()
        FiguresPeoples.hold(&hand, wear.weapon, [3, 4, 12], .zero, rig)
        g.lay(k, .ground(99), r); r.part(LandDomain.self).draw(r)
        let model = try XCTUnwrap(puts(r).first?.1.model)
        let ground = try XCTUnwrap(r.news.scene.compactMap { c -> [Box]? in if case let .define(m, b) = c, m == model { return b }; return nil }.first)
        XCTAssertEqual(hand.boxes.count, ground.count); XCTAssertEqual(tuning.metal, 0x3F6FD8)
        for (a, b) in zip(hand.boxes, ground) {
            let d = a.high - a.low
            XCTAssertEqual(SIMD3(d.z, d.x, d.y), b.high - b.low)
            XCTAssertEqual(a.color == FiguresPeoples.metal ? tuning.metal : a.color, b.color)
            XCTAssertEqual(a.material, b.material); XCTAssertEqual(b.emission, 0)
        }
    }

    func testPointerMissesEmptyCornersOfGearAndBones() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self)
        let k = try XCTUnwrap(g.forge("hammer", of: "brass", for: .ground(100), r))
        r.land.edit(110) { $0.growth = .bones }
        r.part(LandDomain.self).draw(r)
        let aim = AimWorld(r, names: nil)
        let gear = try XCTUnwrap(aim.gear[k])
        let slope: Float = 3.4 / 5.5
        let empty = SIMD2(gear.low.x + 0.005, gear.high.y - 0.005)
        XCTAssertNil(aim.loose(at: empty, height: 0, slope: slope))
        let bone = try XCTUnwrap(aim.bones[110])
        let corner = r.land.middle(110) + SIMD2<Float>(repeating: 0.49)
        XCTAssertNil(aim.loose(at: corner, height: 0, slope: slope))
        for (shape, subject) in [(gear, Subject.item(k)), (bone, .tile(110))] {
            let box = try XCTUnwrap(shape.boxes.first)
            let p = shape.at + (box.low + box.high) * (shape.scale / 72)
            XCTAssertEqual(aim.loose(at: SIMD2(p.x, p.y) - p.z / (2 * slope), height: 0, slope: slope), subject)
        }
    }

    func testSwordCannotRecolourTheHelmetOrBreastplate() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self)
        let id = try XCTUnwrap(r.create("elf", at: [20, 20]) { $0.isGrown = true })
        g.forge("helmet", of: "gold", for: .being(id), r)
        g.forge("armour", of: "copper", for: .being(id), r)
        g.forge("sword", of: "cobalt", for: .being(id), r)
        var tuning = Tuning(); Figures.dress(id, &tuning, r)
        let body = try XCTUnwrap(r.people.being(id))
        let frames = FiguresPeoples.define(body.kind, look: body.look)
        for (key, colour) in [(CrowdCostume.plate, UInt32(0xD07A45)), (CrowdCostume.helm, 0xF6C343), (CrowdCostume.metal, 0x3F6FD8)] {
            XCTAssertTrue(frames.contains { if case let .define(_, boxes) = $0 { return boxes.contains { $0.color == key } }; return false })
            XCTAssertEqual(CrowdCostume.forged(key, tuning.metal), colour)
        }
    }
    func testEveryKindOnFourSurfaces() throws {
        let t = Trial(), r = t.r, g = r.part(GiftsDomain.self)
        var samples: [(Entry, Ref, UInt32)] = []
        for (row, e) in Lore.all(.item).enumerated() {
            for column in 0..<4 {
                let i = row * 64 + column
                r.land.edit(i) { tile in
                    switch column { case 0: tile.biome = .meadow; case 1: tile.soil = .sand; case 2: tile.biome = .frostrack; default: tile.cover = .road }
                }
                let k = try XCTUnwrap(g.forge(e.id, of: ["cobalt", "copper", "gold", "silicon", "moonstone"][row % 5], for: .ground(i), r))
                samples.append((e, k, GroundLook.ground(r.land[i], fresh: false).base))
            }
        }
        r.part(LandDomain.self).draw(r)
        let pictures = puts(r)
        XCTAssertEqual(pictures.count, samples.count)
        var models: [String: [Box]] = [:], sheet: [[String: Any]] = []
        for case let .define(m, b) in r.news.scene where m.hasPrefix("god.gear.") { models[m] = b }
        for (e, k, base) in samples {
            let span = try XCTUnwrap(g.loose.bounds[k], e.id)
            let middle = (span.low + span.high) / 2
            let x = try XCTUnwrap(pictures.first { abs($0.1.position.x - middle.x) < 0.001 && abs($0.1.position.y - middle.y) < 0.001 }?.1)
            let b = try XCTUnwrap(models[x.model])
            XCTAssertFalse(b.isEmpty, e.id); XCTAssertTrue(b.allSatisfy { $0.low.z >= 0 && $0.emission == 0 }, e.id)
            XCTAssertGreaterThan(max(span.high.x - span.low.x, span.high.y - span.low.y), 0.25, e.id)
            if ProcessInfo.processInfo.environment["CGC_STRIP"] != nil {
                let boxes: [[Any]] = b.map { [$0.low.x, $0.low.y, $0.low.z, $0.high.x, $0.high.y, $0.high.z, $0.color] }
                sheet.append(["name": e.name, "base": base, "scale": x.scale, "boxes": boxes])
            }
        }
        if let out = ProcessInfo.processInfo.environment["CGC_STRIP"] {
            try JSONSerialization.data(withJSONObject: sheet).write(to: URL(fileURLWithPath: out + "/gear.json"))
        }
    }
    func testBusyField() throws {
        let t = Trial(seed: 17), r = t.r, land = r.part(LandDomain.self), gifts = r.part(GiftsDomain.self)
        var ids: [Ref] = []
        for i in 0..<500 {
            let k = try XCTUnwrap(gifts.forge(Things.items[i % Things.items.count].id, of: "brass", for: .ground(100 + i), r))
            ids.append(k)
        }
        for i in 0..<100 { r.create("human", at: [Float(i % 10 + 20), Float(i / 10 + 20)]) }
        func draw() -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            land.draw(r)
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        let cold = draw()
        XCTAssertEqual(puts(r).count, 500)
        t.run(0.5); _ = draw()
        var busy = 0.0, idle = 0.0, elapsed = 0.0
        for step in 0..<120 {
            r.news.scene.removeAll(keepingCapacity: true)
            let start = DispatchTime.now().uptimeNanoseconds
            r.step(1.0 / 30)
            // A skirmish damages a dozen different things every step.
            for j in 0..<12 { r.items[ids[(step * 12 + j) % 500]]?.wear -= 0.001 }
            busy += draw()
            elapsed += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            r.news.scene.removeAll(keepingCapacity: true)
            idle += draw()
            XCTAssertFalse(r.news.scene.contains { if case let .put(_, x) = $0 { return x.model.hasPrefix("god.gear.") }; return false })
        }
        print("500 items ms: cold field \(cold), busy step including draw \(elapsed / 120), busy draw \(busy / 120), still draw \(idle / 120)")
        XCTAssertLessThan(busy / 120, 4)
    }
}

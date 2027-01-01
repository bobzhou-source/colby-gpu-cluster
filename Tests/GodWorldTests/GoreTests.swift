import simd
import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

/// Blood, limbs, graves. TEST DATA throughout.
final class GoreTests: XCTestCase {
    func person(_ t: Trial, _ x: Float, _ y: Float, _ name: String = "Ada") -> BodyID { t.r.create("human", at: [x, y]) { $0.name = name; $0.isGrown = true }! }
    func gore(_ t: Trial) -> GoreDomain { t.r.part(GoreDomain.self) }
    func testBloodDrawsTheHungryAndTheHunter() { let t = Trial(), r = t.r, wolf = r.create("wolf", at: [30, 30])!, full = r.create("wolf", at: [30, 34])!, h = person(t, 40, 30); r.souls[wolf]![.food] = 0.3; r.gain(h, "hunter"); t.wield("gore.blood", 36, 30, radius: 1); XCTAssertTrue(r.has(status: "scenting", wolf)); XCTAssertTrue(r.has(status: "scenting", h)); var closest = [wolf: Float.infinity, h: Float.infinity]
        for _ in 0..<45 { t.run(0.2); for id in [wolf, h] { closest[id] = min(closest[id]!, simd_distance(r.place(id)!, [36, 30])) }; XCTAssertFalse(r.has(status: "scenting", full)) }
        for id in [wolf, h] { XCTAssertLessThan(closest[id]!, 2.5, "\(id) never reached the blood") } }
    func testGoreOffTakesTheBloodAwayAndNothingElse() { var ends: [(Float, Float, Bool)] = []
        for law in ["gore.full", "gore.off"] { let t = Trial(), r = t.r, a = person(t, 30, 30), wolf = r.create("wolf", at: [22, 30])!; r.souls[wolf]![.food] = 0.3; r.setLaw(law, true); t.run(0.2); XCTAssertEqual(["gore.off", "gore.some", "gore.full"].filter(r.isLaw), [law]); r.harm(a, 30, .bullet); t.run(6); let i = r.land.index([30, 30])!
            Picture().draw(r)
            var seen = 0
            for change in r.news.scene { if case let .patch(_, _, _, _, _, skin) = change { seen += skin.reduce(0) { $0 + $1[.blood] } } }
            XCTAssertGreaterThan(r.land.tiles.reduce(0) { $0 + Int($1.blood) }, 50)
            if law == "gore.off" { XCTAssertEqual(seen, 0) } else { XCTAssertGreaterThan(seen, 0) }
            ends.append((r.people.being(a)!.health, r.level(.blood, at: i), r.has(status: "bleeding", a))) }
        XCTAssertEqual(ends[0].0, ends[1].0, accuracy: 0.001); XCTAssertEqual(ends[0].1, ends[1].1, accuracy: 0.02); XCTAssertEqual(ends[0].2, ends[1].2); XCTAssertLessThan(ends[0].0, 0.7, "it goes on bleeding") }
    func testTemperAndTalentChangeNobodysBlood() {
        let t = Trial(), r = t.r, a = person(t, 30, 30); r.driven = [a]; t.run(1.5)
        for x in ["fragile", "orenose", "sunny"] { r.gain(a, x); XCTAssertTrue(r.has(a, x), x) }
        XCTAssertEqual(gore(t).juice(a, r), .red)
    }
    func testBloodDriesAndRainTakesItSooner() { let t = Trial(), r = t.r; t.wield("gore.blood", 30, 30, radius: 1); let i = r.land.index([30, 30])!; let first = r.level(.blood, at: i); t.run(30); let later = r.level(.blood, at: i); XCTAssertLessThan(later, first); XCTAssertGreaterThan(later, 0); t.run(150); XCTAssertEqual(r.level(.blood, at: i), 0) }
    func testBleedingDoesNotLoseTheAttackerBetweenDrops() throws {
        let t = Trial(), r = t.r
        for law in Realm.lawBook { r.setLaw(law.id, law.id == "hand.run.gore") }
        let wolf = try XCTUnwrap(r.create("wolf", at: [10, 10])), victim = person(t, 30, 30)
        r.harm(victim, 1, .drained, by: wolf)
        r.people.hurt(victim, 0.95, push: .zero, cause: .claw); r.afflict(victim, "bleeding", for: 20)
        t.run(2); XCTAssertTrue(r.isAlive(victim)); XCTAssertEqual(r.lastBlow[victim]?.by, wolf)
        t.run(10); XCTAssertFalse(r.isAlive(victim)); XCTAssertEqual(r.souls[wolf]?.kills, 1)
    }
    func testALostLegCostsAndBrassGivesItBack() {
        let t = Trial(), r = t.r, a = person(t, 30, 30)
        // An unaided traveller, not a founder with village supplies and inherited clan healing.
        r.setLaw("towns.found", false)
        // What the leg costs is asked here, not what somebody does about the loss: whoever cries or mopes walks slower for that alone.
        r.souls[a]!.hushed = Set(Lore.urges.map(\.id))
        t.run(1); let pace = r.stats(a)[.pace]
        gore(t).cut(a, .leftLeg, r); t.run(1.0 / 30)
        XCTAssertTrue(r.has(status: "bleeding", a))
        t.run(29.0 / 30)
        XCTAssertEqual(r.souls[a]!.lost, Part.leftLeg.mark)
        XCTAssertTrue(r.has(a, "oneleg"))
        XCTAssertTrue(r.has(status: "bleeding", a))
        XCTAssertLessThan(r.stats(a)[.pace], pace * 0.7)
        r.cure(a, "bleeding"); r.cure(a, "pale")
        t.wield("gore.brass", 30, 30, hit: .being(a)); t.run(1)
        XCTAssertFalse(r.has(a, "oneleg")); XCTAssertTrue(r.has(a, "brassleg"))
        XCTAssertEqual(r.souls[a]!.brass, Part.leftLeg.mark)
        XCTAssertGreaterThan(r.stats(a)[.pace], pace * 0.8)
        t.wield("gore.mend", 30, 30, hit: .being(a)); t.run(2)
        XCTAssertFalse(r.has(a, "brassleg"))
        XCTAssertEqual(r.souls[a]!.brass, 0); XCTAssertEqual(r.souls[a]!.lost, 0)
    }
    func testKinBuryTheirOwnAndTheGraveHasAName() { let t = Trial(), r = t.r, a = person(t, 30, 30, "Ada"), b = person(t, 33, 30, "Ben"); r.souls[b]!.lover = a; r.harm(a, 9999, .crush); t.run(40); let g = r.structures.values.first { $0.kind == "grave" }; XCTAssertEqual(g?.name, "Here lies Ada"); XCTAssertNil(r.souls[a]); XCTAssertTrue(gore(t).remains.isEmpty); XCTAssertFalse(r.page(.structure(g?.id ?? 0)).sections.isEmpty) }
    func testTheUnburiedRiseTheBuriedDoNot() { let t = Trial(), r = t.r; for i in 0..<r.land.tiles.count { r.land.edit(i) { $0.biome = .nightGarden } }; r.skip(60); let a = person(t, 30, 30, "Ada"); r.harm(a, 9999, .crush); t.run(1); XCTAssertEqual(gore(t).remains.count, 1); XCTAssertTrue(gore(t).raise(a, into: "ghoul", r)); t.run(1); XCTAssertTrue(r.isAlive(a)); XCTAssertEqual(r.souls[a]!.name, "Ada"); XCTAssertEqual(r.souls[a]!.species, "ghoul"); XCTAssertTrue(gore(t).remains.isEmpty)
        let b = person(t, 50, 50, "Bea"); r.harm(b, 9999, .crush); t.run(0.5); t.wield("gore.bury", 50, 50); t.run(60); XCTAssertNil(r.souls[b]); XCTAssertEqual(r.structures.values.filter { $0.kind == "grave" }.map(\.name), ["Here lies Bea"]) }
    func testWhatNobodyBuriesEndsAsBones() { let t = Trial(), r = t.r, a = person(t, 30, 30); r.setLaw("gore.risen", false); r.setLaw("land.seeds", false); r.harm(a, 9999, .crush); let i = r.land.index([30, 30])!; var bones = false; for _ in 0..<85 { t.run(1); if r.land[i].growth == .bones { bones = true } }; XCTAssertNil(r.souls[a]); XCTAssertTrue(bones) }
    func testUndoOfABurialGivesTheDeadBack() { let t = Trial(), r = t.r, a = person(t, 30, 30); r.setLaw("gore.risen", false); r.harm(a, 9999, .crush); t.run(1); t.wield("gore.bury", 30, 30); XCTAssertEqual(r.structures.count, 1); _ = r.undo(); XCTAssertTrue(r.structures.isEmpty); XCTAssertEqual(gore(t).remains.count, 1) }
    func testGravesAndRemainsAreKept() throws { let t = Trial(), r = t.r, a = person(t, 30, 30, "Ada"), b = person(t, 50, 50, "Bea"); r.harm(a, 9999, .crush); t.run(0.5); t.wield("gore.bury", 30, 30); r.harm(b, 9999, .crush); t.run(1); let (s, l) = try Realm.read(r.saved()); try r.open(s, l); t.run(1); XCTAssertEqual(gore(t).graves.values.map(\.name), ["Ada"]); XCTAssertEqual(gore(t).remains.count, 1); XCTAssertNotNil(gore(t).remains.first?.body.flatMap { r.souls[$0] }) }
}

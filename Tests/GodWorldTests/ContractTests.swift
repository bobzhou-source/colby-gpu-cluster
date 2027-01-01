import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class ContractTests: XCTestCase {
    func testEveryPowerIsNamedOnceAndBelongsToItsPart() { var seen = Set<String>()
        for k in Realm.kinds { for p in k.powers { XCTAssertTrue(p.id.hasPrefix(k.name + "."), p.id); XCTAssertTrue(seen.insert(p.id).inserted, "twice: \(p.id)"); XCTAssertTrue(p.icon.isEmpty || p.icon.count == 8 && p.icon.allSatisfy { $0.count == 8 && $0.allSatisfy { Icon.palette[$0] != nil } }, p.id) }
            for u in k.urges { XCTAssertTrue(u.id.hasPrefix(k.name + "."), u.id) } }
        XCTAssertEqual(Set(Realm.lawBook.map(\.id)).count, Realm.lawBook.count); XCTAssertEqual(Lore.byKey.count, Lore.entries.count, "an entry is written twice") }
    func testEverySpeciesHasItsEntryAndOthersItNames() { for s in Lore.species.values { XCTAssertNotNil(Lore.find(.species, s.id), s.id) }; XCTAssertEqual(Lore.species.count, Realm.kinds.flatMap { $0.species }.count) }

    func testAWorldOpensAsItWasKept() throws { let a = Trial(); let w = a.r.create("wolf", at: [20, 20])!, h = a.r.create("human", at: [24, 20]) { $0.name = "Ada"; $0.immunityGene = 0.75; $0.nutrition = 0.25; $0.traits = ["greedy"] }!
        let v = a.r.found(.village, "Lower Fanside", by: h); a.r.join(h, .village, v); a.r.feel(h, for: w, -0.7); a.r.land.edit(70) { $0.cover = .solder; $0.depth = 3 }; a.r.land.owner[70] = v
        let gore = a.r.part(GoreDomain.self)
        gore.spill(a.r, at: a.r.land.middle(70), 0.3, .red)
        a.r.land.edit(70) { $0.blood = 0 }
        XCTAssertEqual(gore.smell(70), 0, "No scent should survive cleaning the tile")
        let (s, l) = try Realm.read(a.r.saved()), b = Trial(seed: 9); let spare = try XCTUnwrap(b.hamlet.spawn(.hen, at: .zero, look: 0))
        b.hamlet.remove(spare); try b.r.open(s, l)
        XCTAssertEqual(b.r.land[70].cover, .solder); XCTAssertEqual(b.r.land.owner[70], v)
        XCTAssertEqual(b.r.land[70].blood, 0); XCTAssertEqual(b.r.part(GoreDomain.self).smell(70), gore.smell(70))
        let ada = try XCTUnwrap(b.r.souls.first { $0.value.name == "Ada" }), wolf = try XCTUnwrap(b.r.souls.first { $0.value.species == "wolf" })
        XCTAssertEqual(ada.value.immunityGene, 0.75); XCTAssertEqual(ada.value.nutrition, 0.25)
        XCTAssertEqual(b.r.immunityGene(wolf.key), a.r.immunityGene(w))
        XCTAssertNotEqual(ada.key, h); XCTAssertNotEqual(wolf.key, w); XCTAssertEqual(ada.value.feelings, [wolf.key: -0.7], "a grudge must follow the wolf to its new number"); XCTAssertEqual(b.r.groups[v]?.leader, ada.key); XCTAssertEqual(b.r.members[v], [ada.key]) }

    func testTraitsChangeNumbersAndDriveOutTheirOpposite() { let t = Trial(), a = t.r.create("human", at: [9, 9])!, was = t.r.stats(a)[.stewardship]; t.r.gain(a, "generous"); t.r.gain(a, "greedy"); XCTAssertEqual(t.r.stats(a)[.stewardship], was + 2); XCTAssertFalse(t.r.has(a, "generous")); t.r.lose(a, "greedy"); XCTAssertEqual(t.r.stats(a)[.stewardship], was) }
    // Isolate passive fire and water rules: a mobile person otherwise rolls out the fire first.
    func testFireHurtsAndWaterPutsItOut() { let t = Trial(), a = t.r.create("human", at: [9.5, 9.5])!; t.r.people.order(a, .stay); t.r.souls[a]!.hushed = ["life.wander", "gifts.douse"]; t.r.afflict(a, "burning", for: 60); t.run(3); let hurt = t.r.people.being(a)!.health; XCTAssertLessThan(hurt, 1)
        for i in t.r.land.under([9.5, 9.5], Brush(radius: 3)) { t.r.land.edit(i) { $0.water = 200 } }; t.run(2); XCTAssertFalse(t.r.has(status: "burning", a)); XCTAssertTrue(t.r.has(status: "wet", a)) }
    func testVoicesOverlapAndLeaveTheOriginalCharm() throws {
        let t = Trial(), a = try XCTUnwrap(t.r.create("human", at: [10, 10]))
        let charm = t.r.stats(a)[.charm], loud = t.r.has(a, tag: .loud)
        t.r.afflict(a, "singing", for: 10); t.r.afflict(a, "laughing", for: 10)
        let together = t.r.stats(a)[.charm]
        XCTAssertGreaterThan(together, charm); XCTAssertTrue(t.r.has(a, tag: .loud))
        t.r.renew(a); XCTAssertEqual(t.r.stats(a)[.charm], together)
        t.r.cure(a, "singing"); XCTAssertTrue(t.r.has(a, tag: .loud))
        XCTAssertLessThan(t.r.stats(a)[.charm], together)
        t.r.cure(a, "laughing"); XCTAssertEqual(t.r.stats(a)[.charm], charm)
        XCTAssertEqual(t.r.has(a, tag: .loud), loud)
    }
    func testGroundActsOnWhoeverStandsThere() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; t.r.souls[a]!.hushed = ["life.wander"]; t.run(0.1); for i in 0..<t.r.land.tiles.count { t.r.land.edit(i) { $0.biome = .emberfield } }; XCTAssertFalse(t.r.has(a, Biome.emberfield.bornTrait)); t.r.lose(a, "fireproof"); t.run(1); XCTAssertGreaterThan(t.r.tally["biome.emberfield"] ?? 0, 0); XCTAssertLessThan(t.r.people.being(a)!.health, 1) }
    func testRepeatedExposureDoesNotPostponeRecovery() throws {
        let t = Trial(), id = try XCTUnwrap(t.r.create("human", at: [20, 20]))
        t.r.afflict(id, "coughing", for: 0.25)
        XCTAssertTrue(t.r.has(status: "coughing", id))
        for _ in 0..<15 { t.r.afflict(id, "coughing", for: 20); t.run(0.1) }
        XCTAssertTrue(t.r.has(id, "immune-coughing"))
        XCTAssertFalse(t.r.has(status: "coughing", id))
    }
    func testAHungryWolfKillsAndWitnessesRemember() { let t = Trial(), w = t.r.create("wolf", at: [20, 20])!, h = t.r.create("human", at: [22, 20])!, eye = t.r.create("human", at: [23, 21])!; t.r.souls[w]![.food] = 0.1; for x in [h, eye] { t.r.souls[x]!.hushed = ["life.wander"] }
        t.run(20); let fell = [h, eye].filter { !t.r.isAlive($0) }; XCTAssertFalse(fell.isEmpty, "the wolf went hungry"); XCTAssertGreaterThan(t.r.souls[w]!.kills, 0)
        if let left = [h, eye].first(where: t.r.isAlive) { XCTAssertTrue(t.r.souls[left]!.memories.contains { $0.other == w }); XCTAssertLessThan(t.r.regard(left, w), 0) } }
    func testWhoeverIsTurnedComesBackAsThemselves() { let t = Trial(), a = t.r.create("human", at: [9, 9]) { $0.name = "Bo"; $0.traits = ["greedy"] }!; t.r.turn(a, into: "wolf", forSeconds: 3); XCTAssertEqual(t.r.people.being(a)!.kind, .wolf); XCTAssertTrue(t.r.has(a, tag: .wolfish)); t.run(5); XCTAssertEqual(t.r.souls[a]!.species, "human"); XCTAssertEqual(t.r.people.being(a)!.kind, .civilian); XCTAssertEqual(t.r.souls[a]!.name, "Bo"); XCTAssertTrue(t.r.has(a, "greedy")); XCTAssertNil(t.r.souls[a]!.was) }
    func testAHushedMindStandsStill() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; t.r.souls[a]!.hushed = Set(Lore.urges.map(\.id)); t.run(5); XCTAssertEqual(t.r.place(a), [9, 9]) }
    func testASeedAlwaysTellsTheSameStory() { func story() -> [SIMD3<Float>] { let t = Trial(seed: 4); for k in 0..<30 { t.r.create(k % 6 == 0 ? "wolf" : "human", at: [Float(10 + k), Float(10 + k * 7 % 40)]) { $0.needs[0] = 0.3 } }; t.run(20); return t.hamlet.bodies.map(\.b.place) }; XCTAssertEqual(story(), story()) }
    func testAVillageWithoutPeopleKeepsItsName() { let t = Trial(), a = t.r.create("human", at: [9, 9])!, v = t.r.found(.village, "Rackham", by: a); t.r.join(a, .village, v); t.r.erase(a); XCTAssertEqual(t.r.members[v], []); XCTAssertEqual(t.r.groups[v]?.name, "Rackham") }

    func testUndoTakesBackWhatAStrokeMadeAndNothingElse() throws { let t = Trial(), a = t.r.create("human", at: [9, 9])!; let s = Stroke("land.none", at: [9, 9])
        t.r.beforehand(s); let g = t.r.found(.village, "Mistake", by: a); t.r.join(a, .village, g); let sword = t.r.ref(); t.r.items[sword] = Item(id: sword, kind: "sword", slot: .weapon, name: "Oops", material: "slag", holder: .ground(0)); t.r.give(sword, to: a); let c = t.r.ref(); t.r.clouds[c] = Cloud(id: c, kind: "rain", at: .zero, drift: .zero, size: 3, left: 60); t.r.afterwards(s)
        let later = t.r.found(.village, "Its own idea"); _ = t.r.undo()
        XCTAssertNil(t.r.groups[g]); XCTAssertNil(t.r.items[sword]); XCTAssertNil(t.r.clouds[c]); XCTAssertEqual(t.r.souls[a]?[.village], 0); XCTAssertEqual(t.r.souls[a]?.items[.weapon], nil); XCTAssertNotNil(t.r.groups[later], "the world's own village must stay"); XCTAssertNil(t.r.groups[later]?.ended) }

    func testASurvivorsLoveFindsWhoeverComesBack() throws { let t = Trial(), a = t.r.create("human", at: [9, 9])!, b = t.r.create("human", at: [10, 9])!; t.r.souls[a]!.lover = b; t.r.souls[a]!.feelings[b] = 0.9
        var s = Stroke("hand.none", at: [9, 9]); s.chosen = [a, b]; t.r.beforehand(s); t.r.harm(a, 1, .hand); t.r.erase(b); t.r.afterwards(s); _ = t.r.undo()
        let back = try XCTUnwrap(t.r.souls.keys.first { $0 != a }); XCTAssertEqual(t.r.souls[a]?.lover, back); XCTAssertEqual(t.r.souls[a]?.feelings[back], 0.9) }

    /// Rows a world cannot do without: who is tied to nothing. The full book must pass at the end; until then this names what is missing.
    func testLonersAreFound() { let a = Entry(.trait, "x", "X", ""), b = Entry(.status, "burning", "", "") { $0.rules = [Rule(.always, if: [.ground(.water, above: 0)], .cure("wet"))] }; XCTAssertEqual(Lore.loners([a, b]).count, 2)
        let signals = Set(Event.allCases.map { "event.\($0)" } + Field.allCases.map { "field.\($0)" } + Need.allCases.map { "need.\($0)" })
        let missing = Lore.entries.flatMap { $0.affects + $0.affectedBy }.filter { Lore.byKey[$0] == nil && !signals.contains($0) }; XCTAssertEqual(missing, [], "named but not written")
        let loners = Lore.loners(); print("LONERS \(loners.count) of \(Lore.entries.count)"); loners.forEach { print("LONER", $0) }; XCTAssertEqual(loners, []) }
    /// 5,000 souls thinking. A measurement: prints, and fails only when it is hopeless.
    func testCostOfFiveThousand() { let t = Trial(side: 200); for k in 0..<5000 { t.r.create(k % 20 == 0 ? "wolf" : "human", at: [Float(k % 199) + 0.5, Float(k / 199 * 7 % 199) + 0.5]) }; t.run(0.5); let a = Date(); for _ in 0..<60 { t.r.step(1.0 / 30) }; let ms = Date().timeIntervalSince(a) / 60 * 1000; print("COST \(ms) ms a step, 5000 souls"); XCTAssertLessThan(ms, 100) }
}

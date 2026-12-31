import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class HandTests: XCTestCase {
    /// As one stroke, whatever it does.
    func stroke(_ t: Trial, _ s: Stroke = Stroke("land.none"), _ f: () -> Void) { t.r.beforehand(s); f(); t.r.afterwards(s) }

    func testTheErasedComeBackAsThemselves() throws { let t = Trial(), a = t.r.create("human", at: [9, 9]) { $0.name = "Ada"; $0.traits = ["greedy"] }!, b = t.r.create("human", at: [12, 9]) { $0.name = "Bo"; $0.isFavourite = true }!, v = t.r.found(.village, "Rackham", by: a)
        for x in [a, b] { t.r.join(x, .village, v) }; t.r.souls[b]!.lover = a; t.r.souls[a]!.lover = b; t.r.feel(b, for: a, 0.9); let n = t.r.ref(); t.r.items[n] = Item(id: n, kind: "sword", slot: .weapon, name: "Tin Opener", material: "copper", holder: .ground(0)); t.r.give(n, to: a)
        stroke(t) { t.r.groups[v]!.name = "Rackham"; t.r.erase(a) }; XCTAssertNil(t.r.souls[a]); XCTAssertNil(t.r.items[n]); XCTAssertEqual(t.r.undo(), "Taken back.")
        let c = try XCTUnwrap(t.r.souls.first { $0.value.name == "Ada" }?.key); XCTAssertEqual(t.r.place(c), [9, 9]); XCTAssertTrue(t.r.has(c, "greedy")); XCTAssertEqual(t.r.souls[b]!.lover, c, "Bo still loves the one who came back"); XCTAssertEqual(t.r.souls[b]!.feelings, [c: 0.9]); XCTAssertEqual(Set(t.r.members[v]!), [b, c]); XCTAssertEqual(t.r.items[n]?.holder, .being(c)); XCTAssertEqual(t.r.souls[c]!.items[.weapon], n) }
    func testTheKilledRiseWithTheHealthTheyHad() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; t.r.harm(a, 40, .claw); let was = t.r.people.being(a)!.health; stroke(t) { t.r.harm(a, 500, .hand) }; XCTAssertFalse(t.r.isAlive(a)); _ = t.r.undo(); XCTAssertTrue(t.r.isAlive(a)); XCTAssertEqual(t.r.people.being(a)!.health, was, accuracy: 0.01) }
    func testAnEditDoesNotRaiseWhoeverDiedSince() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; stroke(t) { t.r.gain(a, "greedy") }; t.r.harm(a, 500, .claw); _ = t.r.undo(); XCTAssertFalse(t.r.isAlive(a)) }
    func testAnEndedVillageHasItsPeopleAndLeaderAgain() { let t = Trial(), a = t.r.create("human", at: [9, 9])!, b = t.r.create("human", at: [10, 9])!, v = t.r.found(.village, "Rackham", by: a); for x in [a, b] { t.r.join(x, .village, v) }; t.r.land.owner[70] = v
        stroke(t) { t.r.end(v); t.r.land.owner[70] = 0 }; XCTAssertEqual(t.r.souls[a]![.village], 0); _ = t.r.undo(); XCTAssertEqual(Set(t.r.members[v]!), [a, b]); XCTAssertNil(t.r.groups[v]!.ended); XCTAssertEqual(t.r.groups[v]!.leader, a); XCTAssertEqual(t.r.land.owner[70], v) }
    func testADragIsTakenBackAtOnceAndNeverMoreThanIt() { let t = Trial(); stroke(t) { t.r.land.edit(5) { $0.water = 9 } }; stroke(t) {}; var s = Stroke("land.none"); s.isFirst = false; for i in [70, 71] { stroke(t, s) { t.r.land.edit(i) { $0.water = 9 } } }
        _ = t.r.undo(); XCTAssertEqual(t.r.land[70].water, 0); XCTAssertEqual(t.r.land[71].water, 0); XCTAssertEqual(t.r.land[5].water, 9, "the deed before stays"); _ = t.r.undo(); XCTAssertEqual(t.r.land[5].water, 0) }
    func testWhatOneTouchOfADragMadeAndTheNextChangedIsGone() { let t = Trial(); var g: Ref = 0; stroke(t) { g = t.r.found(.village, "Mistake") }; var s = Stroke("land.none"); s.isFirst = false; stroke(t, s) { t.r.heed(.group(g)); t.r.groups[g]!.name = "Bigger mistake" }; _ = t.r.undo(); XCTAssertNil(t.r.groups[g]) }
    func testNaturalBirthsAreNotTakenBack() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; stroke(t) { t.r.land.edit(5) { $0.water = 9 } }; _ = t.r.undo(); XCTAssertNotNil(t.r.souls[a]) }
    func testWarsAndLawsAreTakenBack() { let t = Trial(), a = t.r.found(.kingdom, "A"), b = t.r.found(.kingdom, "B"); stroke(t) { t.r.setWar(a, b, true); t.r.setAge(.smog) }; _ = t.r.undo(); XCTAssertFalse(t.r.isAtWar(a, b)); XCTAssertEqual(t.r.age, .morning); XCTAssertTrue(t.hamlet.wars.isEmpty) }
}

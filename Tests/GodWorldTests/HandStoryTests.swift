import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

/// What you do is felt, remembered, answered and, when you take it back, forgotten.
final class HandStoryTests: XCTestCase {
    private func person(_ t: Trial, _ name: String, _ x: Float, _ y: Float, _ more: @escaping (inout Soul) -> Void = { _ in }) -> BodyID {
        t.r.create("human", at: [x, y]) { s in s.name = name; s.traits = []; s.born = -25; s.isGrown = true; s.sex = .female; more(&s) }!
    }
    private func hand(_ t: Trial) -> HandDomain { t.r.part(HandDomain.self) }
    private func yours(_ t: Trial, _ id: BodyID) -> [String] { t.r.souls[id]?.memories.filter(\.isYours).compactMap(\.what) ?? [] }
    private func told(_ t: Trial, _ s: Happening.Section = .god) -> [String] { t.r.history.filter { $0.section == s }.map(\.text) }

    func testAMotherKneelsWhenHerChildIsHealed() {
        let t = Trial(), r = t.r, mother = person(t, "Ann", 20, 20) { $0.awe = 0.4 }, child = person(t, "Tom", 22, 20) { $0.mother = mother; $0.sex = .male }, far = person(t, "Bo", 55, 55)
        r.harm(child, r.stats(child)[.health] * 0.7, .claw); t.run(0.1)
        t.wield("hand.heal", 22, 20, radius: 0, hit: .being(child))
        XCTAssertTrue(yours(t, mother).contains { $0.contains("my child Tom") }, "\(yours(t, mother))")
        XCTAssertGreaterThan(r.souls[mother]?.awe ?? 0, 0.4)
        XCTAssertEqual(hand(t).tasks[mother]?.kind, .kneel)
        XCTAssertNil(r.souls[far]?.awe)
        XCTAssertTrue(told(t).contains { $0.hasPrefix("You healed Tom.") && $0.contains("mother saw it") }, "\(told(t))")
        t.run(1.5); XCTAssertEqual(r.souls[mother]?.task, "Kneeling")
        t.run(8); XCTAssertNil(hand(t).tasks[mother]); XCTAssertNotEqual(r.souls[mother]?.task, "Kneeling")
    }

    func testAKillingLeavesMournersWhoKnowIt() {
        let t = Trial(), r = t.r, mother = person(t, "Ann", 20, 20), child = person(t, "Tom", 22, 20) { $0.mother = mother; $0.sex = .male }
        XCTAssertEqual(t.wield("hand.kill", 22, 20, radius: 0, hit: .being(child)), "Switched off."); t.run(0.2)
        XCTAssertFalse(r.isAlive(child))
        XCTAssertLessThan(r.souls[mother]?.awe ?? 0, -0.1)
        XCTAssertTrue(yours(t, mother).contains { $0.contains("took my child Tom") }, "\(yours(t, mother))")
        XCTAssertTrue([HandDomain.Task.Kind.hide, .curse].contains(hand(t).tasks[mother]?.kind ?? .walk))
        t.run(6)
        XCTAssertEqual(told(t).filter { $0.contains("switched off Tom") }.count, 1); XCTAssertTrue(told(t).contains { $0.contains("His mother knows it was you.") }, "\(told(t))")
    }

    func testUndoTakesTheAweBackToo() {
        let t = Trial(), r = t.r, mother = person(t, "Ann", 20, 20), child = person(t, "Tom", 22, 20) { $0.mother = mother }
        t.wield("hand.kill", 22, 20, radius: 0, hit: .being(child)); t.run(0.2)
        XCTAssertNotNil(r.souls[mother]?.awe)
        _ = r.undo()
        XCTAssertTrue(r.isAlive(child)); XCTAssertEqual(r.souls[mother]?.awe ?? 0, 0, accuracy: 0.001); XCTAssertEqual(yours(t, mother), [])
        XCTAssertNil(hand(t).tasks[mother]); t.run(6)
        XCTAssertFalse(told(t).contains { $0.contains("switched off") })
    }

    func testNothingIsSwitchedOffBehindAShield() {
        let t = Trial(), a = person(t, "Ann", 20, 20); t.r.afflict(a, "shielded", for: 60)
        let said = t.wield("hand.kill", 20, 20, radius: 0, hit: .being(a)) ?? ""
        XCTAssertTrue(t.r.isAlive(a)); XCTAssertTrue(said.hasPrefix("Nothing happens."), said)
    }

    func testSomebodyRubbedOutIsMissed() {
        let t = Trial(), r = t.r, ann = person(t, "Ann", 20, 20), bo = person(t, "Bo", 22, 20) { $0.lover = ann; $0.sex = .male }; r.souls[ann]!.lover = bo
        t.wield("hand.erase", 22, 20, radius: 0, hit: .being(bo))
        XCTAssertNil(r.souls[bo]); XCTAssertNil(r.souls[ann]?.lover); XCTAssertTrue(r.has(status: "mourning", ann))
        XCTAssertFalse(yours(t, ann).contains { $0.contains("Bo") }, "Nobody can say who it was")
        XCTAssertTrue(told(t).contains { $0.hasPrefix("You rubbed out Bo.") })
        _ = r.undo(); XCTAssertEqual(r.souls.values.filter { $0.name == "Bo" }.count, 1); XCTAssertNotNil(r.souls[ann]?.lover); XCTAssertFalse(r.has(status: "mourning", ann))
    }

    func testWhoeverYouSetDownWasNotBorn() {
        let t = Trial(), before = t.r.counts["event.born"] ?? 0
        t.wield("hand.spawn.human", 20, 20, radius: 0); t.run(2)
        XCTAssertFalse(t.r.souls.isEmpty); XCTAssertEqual(t.r.counts["event.born"] ?? 0, before)
    }

    func testTwoYouBroughtTogetherAreAStory() {
        let t = Trial(), r = t.r, a = person(t, "Ann", 20, 20), b = person(t, "Bo", 21, 20) { $0.sex = .male }
        t.wield("hand.love", 21, 20, from: .being(a), hit: .being(b))
        XCTAssertEqual(hand(t).stories.map(\.kind), [.love])
        r.souls[a]!.lover = b; r.souls[b]!.lover = a; t.run(1.1)
        XCTAssertEqual(told(t).filter { $0.contains("Ann and Bo fell in love") }.count, 1)
        _ = r.create("human", at: [20, 21]) { $0.name = "Cy"; $0.mother = a; $0.father = b }; t.run(0.1)
        XCTAssertTrue(told(t).contains("Ann and Bo have a child. You introduced them."), "\(told(t))")
        XCTAssertTrue(hand(t).stories.isEmpty)
    }

    func testAPlaceYouStruckIsToldOfOnceAndAgainLater() {
        let t = Trial(), r = t.r; var folk: [BodyID] = []; for i in 0..<4 { folk.append(person(t, "P\(i)", 20 + Float(i), 20)) }
        let v = r.found(.village, "Maple Hollow", by: folk[0]); for id in folk { r.join(id, .village, v) }
        for i in r.land.tiles.indices where simd_distance(r.land.middle(i), [22, 20]) < 8 { r.land.owner[i] = v }
        let deed = 999; hand(t).acts = [.init(deed: deed, power: "ruin.meteor", at: [20, 20], time: r.time)]
        r.inYourName(deed) { r.harm(folk[0], 9_999, .blast); r.harm(folk[1], 9_999, .blast) }; t.run(0.2)
        XCTAssertLessThan(r.souls[folk[2]]?.awe ?? 0, 0)
        t.run(25)
        XCTAssertEqual(told(t).filter { $0 == "Your meteor hit Maple Hollow. Two people died." }.count, 1, "\(told(t))")
        t.run(110)
        XCTAssertEqual(told(t).filter { $0.contains("after your meteor") || $0.contains("got over your meteor") }.count, 1, "\(told(t))")
        XCTAssertTrue(hand(t).stories.isEmpty)
    }

    func testFavouritesAreWrittenDownByName() {
        let t = Trial(), r = t.r, a = person(t, "Ann", 20, 20) { $0.isFavourite = true }
        r.tell(Tiding(.maimed, a, at: [20, 20], word: "leftLeg")); t.run(0.1)
        _ = r.create("human", at: [20, 21]) { $0.name = "Cy"; $0.mother = a }; t.run(0.1)
        r.harm(a, 9_999, .claw); t.run(0.2)
        XCTAssertEqual(told(t, .favourites), ["Ann has lost a leg.", "Ann has a child, Cy.", "Ann died."])
    }

    func testAweIsKeptWithTheWorldAndFades() throws {
        let t = Trial(), a = person(t, "Ann", 20, 20) { $0.awe = 0.4 }; t.run(30)
        let awe = try XCTUnwrap(t.r.souls[a]?.awe); XCTAssertLessThan(awe, 0.4); XCTAssertGreaterThan(awe, 0.25)
        let d = HandDomain(); hand(t).acts = [.init(deed: 3, power: "hand.kill", at: [1, 1], time: 2)]
        try d.load(hand(t).save(t.r), t.r); XCTAssertEqual(d.acts.map(\.deed), [3])
    }
}

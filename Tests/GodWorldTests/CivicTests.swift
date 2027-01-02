import XCTest
import VoxelEngine
import WorldSim
@testable import GodWorld

final class CivicTests: XCTestCase {
    private func person(_ name: String, _ x: Float, _ r: Realm) throws -> BodyID {
        try XCTUnwrap(r.create("human", at: [x, 20]) {
            $0.name = name; $0.isGrown = true; $0.born = -24; $0.traits = []; $0[.food] = 0.9
        })
    }

    func testAFormerGuestSpeaksForANewcomerAtAClosedDoor() throws {
        let t = Trial(), r = t.r, towns = r.part(TownsDomain.self), states = r.part(StatesDomain.self)
        let host = try person("Kit", 18, r), sponsor = try person("May", 19, r)
        let old = r.found(.village, "Mill", by: host)
        r.join(host, .village, old); r.groups[old]!.goods[.bread] = 4; r.souls[sponsor]![.food] = 0.08
        states.hospitalityMonth(old, [host], r)
        XCTAssertEqual(states.onceAGuest(r.souls[sponsor]!)?.other, host)

        let keeper = try person("Tim", 21, r), v = try XCTUnwrap(towns.settle(keeper, at: [20, 20], r))
        let c = r.found(.culture, "The Wall", by: keeper), guest = try person("Jo", 22, r)
        r.setTrait(c, "closedhouse", true); r.groups[v]!.numbers["culture"] = Double(c)
        r.join(sponsor, .village, v); for id in [keeper, sponsor] { r.join(id, .culture, c) }
        func admitted() -> Bool { towns.welcomes(r.souls[guest]!, to: v, among: towns.people(v, r), r, id: guest) }
        r.afflict(sponsor, "asleep", for: 10); XCTAssertFalse(admitted())
        r.cure(sponsor, "asleep"); XCTAssertTrue(admitted())
        XCTAssertEqual(towns.pursue("towns.found", guest, r), .done)
        XCTAssertEqual(r.souls[guest]?[.village], v)
        XCTAssertGreaterThan(r.souls[guest]?.feelings[sponsor] ?? 0, 0)
        XCTAssertEqual(r.groups[old]?.goods[.bread], 3, "Vouching is not another meal")
    }

    func testPeopleCanChangeTheirMindsWithoutOutvotingEveryoneElse() throws {
        let t = Trial(), r = t.r, towns = r.part(TownsDomain.self)
        let a = try person("May", 19, r), b = try person("Jo", 20, r), guest = try person("Val", 21, r)
        let v = r.found(.village, "Hill", by: a), c = r.found(.culture, "The Wall", by: a)
        r.setTrait(c, "closedhouse", true); r.groups[v]!.numbers["culture"] = Double(c)
        for id in [a, b] { r.join(id, .village, v); r.join(id, .culture, c) }
        func admitted() -> Bool { towns.welcomes(r.souls[guest]!, to: v, among: [a, b], r, id: guest) }
        for _ in 0..<4 { r.civicChoice(a, .hospitality, in: v, supports: true) }
        XCTAssertFalse(admitted())
        r.civicChoice(b, .hospitality, in: v, supports: true); XCTAssertTrue(admitted())
        r.civicChoice(a, .hospitality, in: v, supports: false); XCTAssertFalse(admitted())
        r.civicChoice(a, .hospitality, in: v, supports: true); r.time += 11 * Realm.year
        XCTAssertFalse(admitted()); XCTAssertTrue(r.groups[c]!.traits.contains("closedhouse"))
    }

    func testReopeningRemapsThePeopleOnBothSidesOfEveryRecord() throws {
        let t = Trial(), r = t.r
        let a = try person("May", 19, r), b = try person("Jo", 20, r), x = try person("Val", 21, r)
        let v = r.found(.village, "Hill", by: a), k = r.found(.kingdom, "Hills", by: a)
        r.groups[v]!.parent = k
        for id in [a, b, x] { r.join(id, .village, v); r.join(id, .kingdom, k) }
        r.souls[b]?.bond = Bond(holder: a, crown: k)
        r.souls[x]?.murders = MurderPattern(village: v, target: b, readers: [a])
        r.souls[x]?.trialCase = TrialCase(village: v, crime: "theft", filed: r.time, victim: b, name: "Jo", witnesses: [.init(id: a, saw: true)])
        r.civicMemory(x, "May helped me.", about: a, mood: 0.1, feeling: 0.4)
        for id in [a, b] { r.civicChoice(id, .justice, in: v, supports: true) }
        let (world, land) = try Realm.read(r.saved()), next = Trial(seed: 9), opened = next.r
        let spare = try XCTUnwrap(next.hamlet.spawn(.hen, at: .zero, look: 0)); next.hamlet.remove(spare)
        try opened.open(world, land)
        let owner = try XCTUnwrap(opened.reborn[a]), worker = try XCTUnwrap(opened.reborn[b]), accused = try XCTUnwrap(opened.reborn[x])
        XCTAssertNotEqual(owner, a); XCTAssertEqual(opened.souls[worker]?.bond?.holder, owner)
        let s = try XCTUnwrap(opened.souls[accused])
        XCTAssertEqual(s.trialCase?.witnesses.first?.id, owner); XCTAssertEqual(s.trialCase?.victim, worker)
        XCTAssertEqual(s.murders?.target, worker); XCTAssertEqual(s.murders?.readers, [owner])
        XCTAssertGreaterThan(opened.civicResolve(accused, toward: owner), opened.civicResolve(accused, toward: worker))
        XCTAssertGreaterThan(opened.civicPressure(.justice, in: v), 0)
        opened.civicChoice(owner, .justice, in: v, supports: false)
        XCTAssertEqual(opened.civicPressure(.justice, in: v), 0)
        let double = try XCTUnwrap(opened.part(HandDomain.self).double(accused, at: [24, 20], opened))
        XCTAssertNil(opened.souls[double]?.trialCase); XCTAssertNil(opened.souls[double]?.murders)
    }
}

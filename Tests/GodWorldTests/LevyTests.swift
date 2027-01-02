import XCTest
import WorldSim
@testable import GodWorld

final class LevyTests: XCTestCase {
    private struct Watch {
        let t: Trial, r: Realm, states: StatesDomain, home: Ref, kingdom: Ref, enemy: Ref, army: Ref, captain: BodyID, child: BodyID
        init(childTraits: Set<String> = ["brave", "loyal"], captainTraits: Set<String> = ["wicked"]) {
            let t = Trial(), r = t.r, states = r.part(StatesDomain.self)
            let k = r.found(.kingdom, "West"), enemy = r.found(.kingdom, "East")
            let culture = r.found(.culture, "Watchkeepers") { $0.traits = ["earlyboot", "loadtest"] }
            let v = r.found(.village, "Hill") { $0.middle = [18, 18]; $0.parent = k; $0.numbers["culture"] = Double(culture); $0.goods[.bread] = 400 }
            let other = r.found(.village, "Ford") { $0.middle = [46, 46]; $0.parent = enemy }
            r.groups[k]!.seat = v; r.groups[enemy]!.seat = other
            let captain = r.create("human", at: [18, 18]) { $0.name = "Ash"; $0.traits = captainTraits; $0.office = "captain"; $0.job = "soldier"; $0.born = -27 }!
            let child = r.create("human", at: [18, 19]) { $0.name = "Pip"; $0.traits = childTraits; $0.isGrown = false }!
            let age = BodyDomain.grownAt(Double(r.stats(child)[.lifespan])) * 0.95
            r.souls[child]!.born = -age
            for id in [captain, child] { r.join(id, .kingdom, k); r.join(id, .village, v); r.join(id, .culture, culture) }
            let a = r.found(.army, "Hill Watch", by: captain) { $0.seat = v; $0.parent = k }
            r.join(captain, .army, a)
            let attackers = r.found(.army, "Ford Watch") { $0.seat = other; $0.parent = enemy }
            for _ in 0..<2 {
                let id = r.create("human", at: [20, 18]) { $0.job = "soldier"; $0.born = -25 }!
                r.join(id, .village, other); r.join(id, .kingdom, enemy); r.join(id, .army, attackers)
            }
            states.list(r)
            self.t = t; self.r = r; self.states = states; home = v; kingdom = k; self.enemy = enemy; army = a; self.captain = captain; self.child = child
        }
        func siege() throws -> Ref {
            let war = try XCTUnwrap(states.attack(enemy, on: kingdom, "conquest", r))
            states.watch(home, r); XCTAssertGreaterThan(states.num(home, "capture", r), 0); return war
        }
        func hire() { states.hire(home, states.adults(home, r), r) }
    }

    func testChildActuallyDefendsAndComesOffTheRollAtPeace() throws {
        let w = Watch(), r = w.r, s = w.states, war = try w.siege()
        w.hire(); s.muster(w.army, r)
        XCTAssertEqual(r.souls[w.child]?[.army], w.army); XCTAssertEqual(r.souls[w.child]?.job, "soldier")
        XCTAssertTrue(s.isFoe(w.child, of: w.enemy, r)); XCTAssertTrue(r.has(status: "mustered", w.child))
        XCTAssertLessThan(r.souls[w.child]![.safety], 1); XCTAssertTrue(r.souls[w.child]!.memories.contains { $0.other == w.captain })
        s.watch(w.home, r); XCTAssertEqual(s.num(w.home, "capture", r), 0, "The second defender should break the siege")
        r.souls[w.child]!.urge = "states.fight"; _ = s.fight(w.child, r)
        XCTAssertNotNil(w.t.hamlet.bodies[Int(w.child.index)].errand)
        s.endWar(war, "Truce", winner: nil, r)
        XCTAssertEqual(r.souls[w.child]?[.army], 0); XCTAssertEqual(r.souls[w.child]?.job, "")
        XCTAssertFalse(r.has(status: "mustered", w.child)); XCTAssertNil(w.t.hamlet.bodies[Int(w.child.index)].errand)
        XCTAssertEqual(r.souls[w.captain]?[.army], w.army)
    }

    func testRefusalHoldsUnderTheSameSiegeAndCostsTheWatch() throws {
        let w = Watch(childTraits: ["peaceful"]), r = w.r, s = w.states
        _ = try w.siege(); w.hire()
        XCTAssertEqual(r.souls[w.child]?[.army], 0); XCTAssertLessThan(r.souls[w.child]!.feelings[w.captain] ?? 0, 0)
        let opinion = r.souls[w.captain]!.feelings[w.child], capture = s.num(w.home, "capture", r)
        XCTAssertNotNil(opinion); XCTAssertNotNil(s.civicLoyalty(w.home, r))
        s.watch(w.home, r); w.hire()
        XCTAssertGreaterThan(s.num(w.home, "capture", r), capture); XCTAssertEqual(r.souls[w.captain]!.feelings[w.child], opinion)
    }

    func testParentLeavesWorkToTakeTheChildsPlace() throws {
        let w = Watch(), r = w.r
        let mother = try XCTUnwrap(r.create("human", at: [17, 18]) { $0.traits = ["kindhearted", "brave"]; $0.job = "farmer"; $0.born = -32 })
        r.join(mother, .village, w.home); r.join(mother, .kingdom, w.kingdom); r.souls[w.child]!.mother = mother
        r.feel(mother, for: w.child, 0.9)
        _ = try w.siege(); w.hire()
        XCTAssertEqual(r.souls[w.child]?[.army], 0); XCTAssertEqual(r.souls[mother]?[.army], w.army)
        XCTAssertEqual(r.souls[mother]?.job, "soldier"); XCTAssertGreaterThan(r.souls[w.child]!.feelings[mother] ?? 0, 0)
        XCTAssertLessThan(r.souls[mother]!.feelings[w.captain] ?? 0, 0)
    }

    func testCommanderCanDefyTheSameMartialCustom() throws {
        let w = Watch(captainTraits: ["peaceful", "kindhearted"]), r = w.r
        r.feel(w.captain, for: w.child, 0.9)
        _ = try w.siege(); w.hire()
        XCTAssertEqual(r.souls[w.child]?[.army], 0); XCTAssertGreaterThan(r.souls[w.child]!.feelings[w.captain] ?? 0, 0)
    }

    func testOrdinaryHiringWarWithoutLossesAndArmiesLaw() throws {
        let w = Watch(), r = w.r, s = w.states
        for _ in 0..<14 {
            let adult = try XCTUnwrap(r.create("human", at: [16, 18]) { $0.born = -20 })
            r.join(adult, .village, w.home); r.join(adult, .kingdom, w.kingdom)
        }
        w.hire(); XCTAssertGreaterThan(s.soldiers(w.kingdom, r), 1)
        _ = try XCTUnwrap(s.attack(w.enemy, on: w.kingdom, "conquest", r))
        for _ in 0..<5 { w.hire() }
        XCTAssertNil(r.souls[w.child]?.levied); XCTAssertEqual(r.souls[w.child]?[.army], 0)
        let pressed = Watch(); _ = try pressed.siege(); pressed.r.setLaw("states.armies", false); pressed.hire()
        XCTAssertNil(pressed.r.souls[pressed.child]?.levied); XCTAssertFalse(pressed.states.lives(pressed.army, pressed.r))
    }

    func testOutnumberedArmyNeedsActualLossesAndReleasesAtAdulthood() throws {
        let w = Watch(), r = w.r, s = w.states
        let enemyArmy = try XCTUnwrap(s.armies(of: w.enemy, r).first)
        let third = try XCTUnwrap(r.create("human", at: [46, 46]) { $0.job = "soldier"; $0.born = -25 })
        r.join(third, .kingdom, w.enemy); r.join(third, .army, enemyArmy)
        for _ in 0..<5 {
            let resident = try XCTUnwrap(r.create("human", at: [17, 17]) { $0.born = -25 })
            r.join(resident, .village, w.home); r.join(resident, .kingdom, w.kingdom)
        }
        let war = try XCTUnwrap(s.attack(w.enemy, on: w.kingdom, "conquest", r))
        w.hire(); XCTAssertNil(r.souls[w.child]?.levied)
        r.groups[war]!.numbers["dead1"] = 2
        w.hire(); XCTAssertEqual(r.souls[w.child]?[.army], w.army)
        r.souls[w.child]!.isGrown = true; s.muster(w.army, r)
        XCTAssertEqual(r.souls[w.child]?[.army], 0); XCTAssertEqual(r.souls[w.child]?.job, "")
        XCTAssertTrue(r.isAtWar(w.kingdom, w.enemy))
    }

    func testNoInfantsEggsOrAbsentChildrenAndNoChildCaptain() throws {
        let w = Watch(), r = w.r, s = w.states
        _ = try w.siege(); let born = r.souls[w.child]!.born
        r.souls[w.child]!.born = r.years; w.hire(); XCTAssertNil(r.souls[w.child]?.levied)
        r.souls[w.child]!.born = born; r.souls[w.child]!.isEgg = true; w.hire(); XCTAssertNil(r.souls[w.child]?.levied)
        r.souls[w.child]!.isEgg = false; r.held.insert(w.child); w.hire(); XCTAssertNil(r.souls[w.child]?.levied)
        r.held.remove(w.child); w.hire(); XCTAssertEqual(r.souls[w.child]?[.army], w.army)
        r.join(w.captain, .army, 0); s.muster(w.army, r)
        XCTAssertFalse(s.lives(w.army, r)); XCTAssertEqual(r.souls[w.child]?[.army], 0); XCTAssertNotEqual(r.souls[w.child]?.office, "captain")
    }
}

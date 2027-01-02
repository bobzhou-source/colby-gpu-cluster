import XCTest
import simd
import WorldSim
@testable import GodWorld

final class MurdersTests: XCTestCase {
    /// Leave the states calendar, minds, combat resolution and actual event witnesses running.
    private final class Camp {
        let t: Trial, v: Ref, k: BodyID
        var r: Realm { t.r }
        var states: StatesDomain { r.part(StatesDomain.self) }
        init() {
            let trial = Trial(side: 64, seed: 1), world = trial.r
            t = trial
            for part in Realm.kinds where part.name != "states" { world.laws["hand.run." + part.name] = false }
            v = world.found(.village, "Crossing") { $0.middle = [20, 20] }
            k = world.create("human", at: [20, 20]) {
                $0.name = "Ash"; $0.born = -25; $0.traits = ["wicked", "clever", "sharpeyed"]
                $0.hushed = Set(Lore.urges.map(\.id)); $0.hushed.remove("states.shadow")
            }!
            world.join(k, .village, v)
        }
        func person(_ name: String, x: Float = 21, traits: Set<String> = [], grown: Bool = true) -> BodyID {
            let o = r.create("human", at: [x, 20]) {
                $0.name = name; $0.born = grown ? -25 : -8; $0.isGrown = grown; $0.traits = traits
                $0.hushed = Set(Lore.urges.map(\.id))
            }!
            r.join(o, .village, v); return o
        }
        func month() { states.murderMonth(v, states.adults(v, r), r) }
        func encounter() { _ = states.pursue("states.shadow", k, r) }
        func plan(_ o: BodyID) {
            r.feel(k, for: o, -0.8); month(); encounter(); month()
        }
        func strike() { encounter(); r.step(1.0 / 30) }
    }

    func testASecondNameRequiresAnotherPursuitAndAnotherRealDeath() throws {
        let c = Camp(), a = c.person("Fern", x: 23), b = c.person("Moss", x: 45), r = c.r
        r.feel(c.k, for: a, -0.9); r.feel(c.k, for: b, -0.7)
        c.t.run(9)
        XCTAssertTrue(r.isAlive(a)); XCTAssertEqual(r.souls[c.k]?.murders?.target, a)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(r.place(c.k)), [23, 20]), 2)
        c.t.run(9)
        XCTAssertFalse(r.isAlive(a)); XCTAssertTrue(r.isAlive(b))
        XCTAssertEqual(r.souls[c.k]?.murders?.victims.compactMap(\.id), [a])
        XCTAssertNil(r.souls[c.k]?.trialCase); XCTAssertLessThan(try XCTUnwrap(r.souls[c.k]?.spark), 1)
        XCTAssertEqual(r.souls[c.k]?.murders?.target, b)
        let p = try XCTUnwrap(r.place(c.k)); c.t.hamlet.place(b, at: SIMD3(p + [1, 0], 0))
        c.t.run(14)
        XCTAssertFalse(r.isAlive(b)); XCTAssertEqual(r.souls[c.k]?.kills, 2)
        XCTAssertEqual(r.souls[c.k]?.murders?.victims.compactMap(\.id), [a, b])
        XCTAssertNil(r.souls[c.k]?.trialCase)
    }

    func testSameWrongButARescueRememberedOrFriendshipRestoredChangesTheChoice() {
        let c = Camp(), a = c.person("Fern"), r = c.r
        r.feel(c.k, for: a, -0.4); c.month()
        XCTAssertEqual(r.souls[c.k]?.murders?.target, a)
        c.encounter(); r.souls[c.k]?.friend = a; c.month(); c.encounter()
        XCTAssertTrue(r.isAlive(a)); XCTAssertNotNil(r.souls[c.k]?.murders?.stopped)
        let d = Camp(), b = d.person("Fern")
        d.r.feel(d.k, for: b, -0.4)
        d.r.civicMemory(d.k, "Fern once saved me.", about: b, mood: 0.5)
        d.month()
        XCTAssertNil(d.r.souls[d.k]?.murders); XCTAssertTrue(d.r.isAlive(b))
    }

    func testAProtectorCanInterveneAndADistantEyewitnessCanTestify() throws {
        let c = Camp(), a = c.person("Fern"), w = c.person("Ivy", traits: ["brave"])
        c.plan(a); c.strike()
        XCTAssertTrue(c.r.isAlive(a)); XCTAssertNotNil(c.r.souls[c.k]?.murders?.stopped)
        XCTAssertGreaterThan(c.r.souls[a]?.feelings[w] ?? 0, 0); XCTAssertNil(c.r.souls[c.k]?.trialCase)
        let d = Camp(), b = d.person("Fern"), far = d.person("Ivy", x: 26, traits: ["brave"])
        d.plan(b); d.strike()
        XCTAssertFalse(d.r.isAlive(b)); XCTAssertEqual(d.r.souls[d.k]?.murders?.victims.last?.id, b)
        let charge = try XCTUnwrap(d.r.souls[d.k]?.trialCase)
        XCTAssertEqual(charge.victim, b); XCTAssertTrue(charge.witnesses.contains { $0.id == far && $0.saw })
        XCTAssertTrue(d.r.souls[far]?.memories.contains { $0.event == .killed && $0.other == d.k } == true)
    }

    func testASealedRollNeedsARealReaderAndAReaderCanProtectAFriend() throws {
        let c = Camp(), a = c.person("Fern"), r = c.r
        c.plan(a); c.strike()
        let friend = c.person("Ivy", traits: ["clever"]), stranger = c.person("Moss"), remote = c.person("Oak", x: 31, traits: ["clever", "brave"])
        r.souls[friend]?.friend = c.k; c.month()
        XCTAssertNil(r.souls[c.k]?.trialCase); XCTAssertEqual(r.souls[c.k]?.murders?.readers, [friend])
        let distrust = try XCTUnwrap(r.souls[friend]?.feelings[c.k]); XCTAssertLessThan(distrust, 0)
        c.month(); XCTAssertEqual(r.souls[friend]?.feelings[c.k], distrust)
        r.afflict(remote, "asleep", for: 10); c.t.hamlet.place(remote, at: [21, 20, 0]); c.month()
        XCTAssertNil(r.souls[c.k]?.trialCase)
        r.cure(remote, "asleep"); c.month()
        let charge = try XCTUnwrap(r.souls[c.k]?.trialCase)
        XCTAssertEqual(charge.victim, a); XCTAssertEqual(charge.witnesses.map(\.id), [remote])
        XCTAssertFalse(charge.witnesses[0].saw); XCTAssertNil(r.souls[stranger]?.feelings[c.k])
        XCTAssertEqual(r.souls[c.k]?.murders?.exposed, true); XCTAssertNotNil(r.souls[c.k]?.murders?.stopped)
    }

    func testTheCustomOfSilenceCanBeDefied() throws {
        let c = Camp(), a = c.person("Fern"), r = c.r
        c.plan(a); c.strike()
        for name in ["Ivy", "Moss"] { r.civicChoice(c.person(name, x: 40), .murder, in: c.v, supports: false) }
        let quiet = c.person("Oak", traits: ["clever"]), honest = c.person("Elm", traits: ["clever", "straight"])
        c.month()
        let charge = try XCTUnwrap(r.souls[c.k]?.trialCase)
        XCTAssertEqual(charge.witnesses.map(\.id), [honest]); XCTAssertLessThan(r.souls[quiet]?.mood ?? 0, 0)
    }

    func testAPlanCannotClaimAnOrdinaryKillOrASurvivor() {
        let c = Camp(), a = c.person("Fern")
        c.plan(a); c.r.harm(a, 1000, .crush, by: c.k); c.r.step(1.0 / 30); c.month()
        XCTAssertFalse(c.r.isAlive(a)); XCTAssertEqual(c.r.souls[c.k]?.kills, 1)
        XCTAssertEqual(c.r.souls[c.k]?.murders?.victims.count, 0)
        let d = Camp(), b = d.person("Fern")
        d.plan(b); d.r.afflict(b, "shielded", for: 10); d.strike()
        XCTAssertTrue(d.r.isAlive(b)); XCTAssertEqual(d.r.souls[d.k]?.murders?.victims.count, 0)
        XCTAssertLessThan(d.r.souls[b]?[.safety] ?? 1, 0.5); XCTAssertNotNil(d.r.souls[d.k]?.murders?.stopped)
    }

    func testChildrenBlowsAndDepartedTargetsAreNotScoresToSettle() {
        let c = Camp(), child = c.person("Elm", grown: false), a = c.person("Fern")
        c.r.feel(c.k, for: child, -1); c.r.feel(c.k, for: a, -1, isBlow: true); c.month()
        XCTAssertNil(c.r.souls[c.k]?.murders)
        let b = c.person("Moss"); c.plan(b); c.r.join(b, .village, 0); c.encounter(); c.month()
        XCTAssertTrue(c.r.isAlive(b)); XCTAssertNil(c.r.souls[c.k]?.murders?.target)
    }
}

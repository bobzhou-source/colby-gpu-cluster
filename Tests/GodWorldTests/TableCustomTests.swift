import WorldSim
import XCTest
@testable import GodWorld

final class TableCustomTests: XCTestCase {
    private let square: SIMD2<Float> = [24, 24]

    private func person(_ name: String, in v: Ref, _ r: Realm, traits: Set<String> = []) -> BodyID {
        let id = r.create("human", at: square) { $0.name = name; $0.born = -30; $0.traits = traits }!
        r.join(id, .village, v); return id
    }

    private func fallen(_ t: Trial) -> BodyID {
        let id = person("Elm", in: 0, t.r)
        t.r.harm(id, 10_000, .hunger); t.run(1.0 / 30)
        return id
    }

    /// Run a real meal at arm's length, advancing only the meal clock between
    /// its two decisions. The next step dispatches both horror and village news.
    private func eat(_ id: BodyID, _ dead: BodyID, _ t: Trial, urge: String = "body.desperate") {
        let r = t.r, body = r.part(BodyDomain.self)
        XCTAssertEqual(body.pursue(urge, id, r), .going)
        r.skip(3.2)
        XCTAssertEqual(body.pursue(urge, id, r), .done)
        XCTAssertNil(r.souls[dead]); t.run(1.0 / 30)
    }

    private func village(_ t: Trial) -> (Ref, BodyID, BodyID) {
        let r = t.r, states = r.part(StatesDomain.self), v = r.found(.village, "Willow") { $0.middle = [24, 24] }
        let a = person("Ash", in: v, r, traits: ["coldhearted"]), b = person("Birch", in: v, r, traits: ["coldhearted"])
        r.groups[v]?.numbers["famine"] = 0
        for id in [a, a, b] {
            let dead = fallen(t); r.souls[id]![.food] = 0.04
            eat(id, dead, t); states.tableMonth(v, [a, b], r)
            XCTAssertEqual(states.keepsTable(v, r), id == b, "One person cannot make a village custom by eating repeatedly")
            XCTAssertFalse(r.has(id, "cannibal")); XCTAssertTrue(r.has(status: "hollow", id))
        }
        r.groups[v]?.numbers["famine"] = nil; r.groups[v]?.goods = [.bread: 8]
        return (v, a, b)
    }

    func testTheTableSurvivesTheHarvestButPeopleCanOverturnIt() {
        let t = Trial(), r = t.r, states = r.part(StatesDomain.self), body = r.part(BodyDomain.self)
        let (v, a, b) = village(t)
        let c = person("Cedar", in: v, r, traits: ["greedy"]), d = person("Dawn", in: v, r, traits: ["kindhearted", "strongminded"])
        let dead = fallen(t); r.souls[c]![.food] = 0.3; r.souls[d]![.food] = 0.3
        XCTAssertEqual(body.pursue("body.provisions", d, r), .done)
        XCTAssertEqual(r.groups[v]?.goods[.bread], 7); XCTAssertNotNil(r.souls[dead])
        eat(c, dead, t, urge: "body.provisions")
        XCTAssertEqual(r.groups[v]?.goods[.bread], 7); XCTAssertGreaterThan(r.souls[c]![.food], 0.9)
        XCTAssertNotNil(r.souls[c]?.tableYear); XCTAssertNil(r.souls[d]?.tableYear)
        XCTAssertFalse(r.has(c, "cannibal")); XCTAssertFalse(r.has(status: "hollow", c)); XCTAssertEqual(r.souls[c]![.village], v)
        XCTAssertLessThan(r.souls[d]?.feelings[c] ?? 0, 0)
        let next = fallen(t)
        for id in [a, b, c] {
            r.lose(id, "coldhearted"); r.gain(id, "kindhearted"); r.gain(id, "strongminded")
            r.souls[id]![.food] = 0.3; XCTAssertEqual(body.pursue("body.provisions", id, r), .done)
        }
        states.tableMonth(v, [a, b, c, d], r)
        XCTAssertNotNil(r.souls[next]); XCTAssertEqual(r.groups[v]?.goods[.bread], 4)
        XCTAssertFalse(states.keepsTable(v, r)); XCTAssertLessThan(r.civicPressure(.table, in: v), 0)
    }

    func testOneRemainingPortionCannotFeedTwoOrMakeAnUnseenCustom() {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self), v = r.found(.village, "Willow") { $0.middle = [24, 24] }
        let a = person("Ash", in: v, r, traits: ["coldhearted"]), b = person("Birch", in: v, r, traits: ["coldhearted"]), dead = fallen(t)
        XCTAssertTrue(r.part(GoreDomain.self).eatBody(dead, 0.5, r))
        for id in [a, b] { r.souls[id]![.food] = 0.04; XCTAssertEqual(body.pursue("body.desperate", id, r), .going) }
        r.skip(3.2)
        XCTAssertEqual(body.pursue("body.desperate", a, r), .done); XCTAssertEqual(body.pursue("body.desperate", b, r), .failed)
        XCTAssertEqual(r.souls[a]![.food], 0.39, accuracy: 0.001); XCTAssertEqual(r.souls[b]![.food], 0.04, accuracy: 0.001)
        r.people.place(b, at: [54, 54, 0]); t.run(1.0 / 30)
        XCTAssertNil(r.souls[a]?.tableYear); XCTAssertEqual(r.civicPressure(.table, in: v), 0)
        XCTAssertTrue(r.has(status: "hollow", a)); XCTAssertEqual(r.souls[a]![.village], v)
    }

    func testKinRefuseAndWitnessesCanDriveOutTheEater() {
        let t = Trial(), r = t.r, v = r.found(.village, "Willow") { $0.middle = [24, 24] }
        let a = person("Ash", in: v, r, traits: ["coldhearted"]), b = person("Birch", in: v, r, traits: ["coldhearted"])
        let c = person("Cedar", in: v, r, traits: ["strongminded", "peaceful"]), dead = fallen(t)
        r.souls[b]?.father = dead
        for id in [a, b, c] { r.souls[id]![.food] = 0.04 }
        for id in [b, c] { XCTAssertEqual(r.part(BodyDomain.self).pursue("body.desperate", id, r), .failed) }
        XCTAssertNotNil(r.souls[dead]); eat(a, dead, t)
        XCTAssertEqual(r.souls[a]![.village], 0); XCTAssertLessThan(r.souls[b]?.feelings[a] ?? 0, 0)
        XCTAssertGreaterThan(r.part(HorrorDomain.self).dread(of: v), 0)
    }

    func testAnUnusedTableLapsesEvenWithoutAnOpponent() {
        let t = Trial(), r = t.r, states = r.part(StatesDomain.self), (v, a, b) = village(t)
        r.skip(6 * Realm.year); states.tableMonth(v, [a, b], r)
        XCTAssertFalse(states.keepsTable(v, r)); XCTAssertTrue(states.tablePages(.group(v), r).isEmpty)
    }
}

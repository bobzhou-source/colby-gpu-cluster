import XCTest
import WorldSim
@testable import GodWorld

final class KinChoiceTests: XCTestCase {
    // Conceive while food is plentiful. Run the carrier's actual body turn at the
    // start of the rota, before unrelated town work can replenish the stores.
    private struct Household {
        let trial: Trial, r: Realm, body: BodyDomain, mother: BodyID, father: BodyID, village: Ref
        init(near: Bool = false) throws {
            let t = Trial(), realm = t.r, bodies = realm.part(BodyDomain.self)
            let a = try XCTUnwrap(realm.create("human", at: [24, 24]) { $0.name = "Ash"; $0.sex = .female; $0.born = -22 })
            let b = try XCTUnwrap(realm.create("human", at: near ? [24, 24] : [44, 44]) { $0.name = "Birch"; $0.sex = .male; $0.born = -23 })
            let v = realm.found(.village, "Brook") { $0.middle = [24, 24] }
            let make = realm.found(.make, "Brook folk") {
                $0.make = Make(species: "human", diet: .all)
                $0.make!.genes = BodyGenes.natural(Lore.species["human"]!)
                $0.traits = ["reason", "feeling", "memory", "speech", "eatsall", "stomach", "pairs", "carries", "carry3"]
            }
            bodies.settle(make, realm)
            for id in [a, b] { realm.join(id, .make, make); realm.join(id, .village, v) }
            bodies.bear(a, b, realm)
            XCTAssertTrue(realm.has(status: "pregnant", a))
            trial = t; r = realm; body = bodies; mother = a; father = b; village = v
        }
        func shortage(_ who: BodyID) {
            r.groups[village]!.numbers["famine"] = r.years
            r.souls[who]![.food] = 0.1; r.souls[who]!.nutrition = 0.2
        }
        func deliver() throws -> BodyID {
            XCTAssertNil(r.giveBirth(mother)); body.step(r)
            return try XCTUnwrap(r.told.first { $0.event == .born && $0.other == mother }?.who)
        }
    }

    func testTerminationReleasesOnlyTheReservationAndKeepsRest() throws {
        let h = try Household(), r = h.r, a = h.mother
        let due = try XCTUnwrap(h.body.more[a]?.due), rest = try XCTUnwrap(h.body.more[a]?.lastBirth)
        h.shortage(a); h.body.step(r)
        XCTAssertFalse(r.has(status: "pregnant", a)); XCTAssertNil(h.body.more[a]?.due); XCTAssertNil(h.body.more[a]?.sire)
        XCTAssertEqual(r.souls[a]?.statuses["afterglow"], rest); XCTAssertEqual(h.body.crowd["human"], 2)
        XCTAssertEqual(r.souls[a]?.children, 0); XCTAssertNil(h.body.more[a]?.buried); XCTAssertNil(r.souls[a]?.trialCase)
        XCTAssertFalse(r.part(StatesDomain.self).kinPages(.being(a), r).isEmpty)
        r.time = due + 1; h.body.step(r)
        XCTAssertFalse(r.told.contains { $0.event == .killed || $0.event == .died || $0.event == .born && $0.other == a })
        XCTAssertEqual(r.souls.count, 2)
    }

    func testSameShortageCanBeMetWithAPromiseThatHolds() throws {
        let h = try Household(), r = h.r, a = h.mother
        r.gain(a, "sunny"); h.shortage(a); h.body.step(r)
        XCTAssertTrue(r.has(status: "pregnant", a)); XCTAssertEqual(h.body.crowd["human"], 3)
        r.lose(a, "sunny"); r.gain(a, "wicked"); h.body.step(r)
        XCTAssertTrue(r.has(status: "pregnant", a))
        let baby = try h.deliver()
        XCTAssertTrue(r.isAlive(baby)); XCTAssertEqual(r.souls[baby]?.father, h.father); XCTAssertEqual(r.souls[a]?.kills, 0)
        XCTAssertNil(h.body.more[a]?.carriedOn)
    }

    func testHelpRequiresTrustAndConsumesSupperAndRestOnce() throws {
        for trusted in [true, false] {
            let h = try Household(near: true), r = h.r, a = h.mother, b = h.father
            r.gain(b, "generous"); h.shortage(a)
            h.body.more[b, default: .init()].ration = .bread
            if !trusted { r.feel(a, for: b, -0.8) }
            h.body.step(r); h.body.step(r)
            XCTAssertEqual(r.has(status: "pregnant", a), trusted)
            XCTAssertEqual(h.body.more[b]?.ration, trusted ? nil : .bread)
            XCTAssertEqual(r.souls[b]![.sleep], trusted ? 0.8 : 1, accuracy: 0.001)
            XCTAssertEqual(r.souls[a]![.food] > 0.5, trusted)
            XCTAssertEqual((r.souls[a]?.feelings[b] ?? 0) > 0, trusted)
            XCTAssertEqual(r.civicPressure(.kin, in: h.village) > 0, trusted)
        }
    }

    func testAParentMayProtectOrKillInTheSameLateFamine() throws {
        for cruel in [false, true] {
            let h = try Household(), r = h.r, a = h.mother
            r.gain(a, cruel ? "wicked" : "kindhearted"); h.shortage(a)
            let child = try h.deliver()
            XCTAssertEqual(r.isAlive(child), !cruel); XCTAssertEqual(r.souls[a]?.kills, cruel ? 1 : 0)
            XCTAssertEqual(r.has(status: "shielded", child), !cruel)
            XCTAssertEqual(r.told.filter { $0.event == .killed && $0.who == child && $0.other == a }.count, cruel ? 1 : 0)
            h.trial.run(1.0 / 30)
            XCTAssertEqual(h.body.more[a]?.buried ?? 0, cruel ? 1 : 0)
            XCTAssertEqual(r.has(status: "mourning", a), cruel)
        }
    }

    func testNearbyParentCanDefyTheOtherAndPayToProtect() throws {
        let h = try Household(near: true), r = h.r, a = h.mother, b = h.father
        r.gain(b, "wicked"); r.gain(a, "brave"); h.shortage(b)
        let baby = try h.deliver()
        XCTAssertTrue(r.isAlive(baby)); XCTAssertTrue(r.has(status: "shielded", baby)); XCTAssertEqual(r.souls[b]?.kills, 0)
        XCTAssertLessThan(r.souls[a]![.sleep], 1); XCTAssertLessThan(r.souls[a]?.feelings[b] ?? 0, -0.4)
        XCTAssertTrue(r.souls[b]!.memories.contains { $0.other == a && $0.civicTrust != nil })
    }

    func testPastChoicesCanTipTheBalanceButNotDictateIt() throws {
        for estranged in [false, true] {
            let h = try Household(), r = h.r, a = h.mother
            r.gain(a, "wicked"); h.shortage(a)
            let custom = r.found(.culture, "Children first") { $0.traits = ["youthfirst"] }
            r.join(a, .culture, custom)
            let neighbor = try XCTUnwrap(r.create("human", at: [25, 24]) { $0.born = -25; $0.traits = ["brave"] })
            r.join(neighbor, .village, h.village)
            for id in [neighbor, h.father] { r.civicChoice(id, .kin, in: h.village, supports: true) }
            if estranged { r.feel(a, for: h.father, -0.9) }
            let child = try h.deliver()
            XCTAssertEqual(r.isAlive(child), !estranged)
            h.trial.run(1.0 / 30)
            XCTAssertEqual(r.souls[a]?.trialCase?.victim, estranged ? child : nil)
        }
    }

    func testTheHandAndAnAvailableMealForestallDesperation() throws {
        for directed in [false, true] {
            let h = try Household(), r = h.r, a = h.mother
            h.shortage(a); r.gain(a, "wicked")
            if directed { r.driven = [a] } else { r.groups[h.village]!.goods[.bread] = 1 }
            h.body.step(r)
            XCTAssertTrue(r.has(status: "pregnant", a))
            let baby = try h.deliver()
            XCTAssertTrue(r.isAlive(baby)); XCTAssertNil(h.body.more[a]?.kinStory)
        }
    }

    func testExistingProtectionAndOrdinaryBirthsAreRespected() throws {
        for famine in [true, false] {
            let h = try Household(), r = h.r, a = h.mother
            r.gain(a, "wicked")
            if famine { h.shortage(a); r.setTrait(r.souls[a]![.make], "parentalcare", true) }
            let baby = try h.deliver()
            XCTAssertTrue(r.isAlive(baby)); XCTAssertEqual(r.souls[a]?.kills, 0)
            XCTAssertFalse(r.told.contains { $0.event == .killed || $0.event == .died })
            if !famine { XCTAssertTrue(r.part(StatesDomain.self).kinPages(.being(a), r).isEmpty) }
        }
    }
}

import XCTest
import WorldSim
@testable import GodWorld

final class JusticeTests: XCTestCase {
    private struct Court {
        let t: Trial, r: Realm, state: StatesDomain, v: Ref, hall: Ref
        let accused: BodyID, victim: BodyID, witness: BodyID, judge: BodyID

        init() {
            let trial = Trial(), world = trial.r, towns = world.part(TownsDomain.self)
            t = trial; r = world; state = world.part(StatesDomain.self)
            func person(_ name: String, _ x: Float) -> BodyID {
                world.create("human", at: [x, 24]) { $0.name = name; $0.born = -30 }!
            }
            let j = person("Hazel", 32), a = person("Ash", 24), b = person("Beech", 25), w = person("Willow", 26)
            judge = j; accused = a; victim = b; witness = w
            let village = towns.settle(j, at: [27, 24], world)!
            v = village
            for x in [a, b, w] { world.join(x, .village, village) }
            hall = towns.raise("hall", world.land.index([27, 26])!, village, done: 1, world)!
            world.gain(w, "brave"); world.gain(a, "greedy")
            world.groups[village]?.goods = [.bread: 4]
        }

        func theft() -> Tiding {
            r.souls[victim]?.money = 3
            r.act(.pocket(1), Moment(me: accused, other: victim, at: r.place(victim), key: "trait.greedy"))
            return r.told.last { $0.event == .stole }!
        }
        func hear(after months: Double = 1) {
            r.time += months * Realm.month
            state.justiceMonth(v, state.adults(v, r), r)
        }
    }

    func testWitnessedKillingOpensCaseNotPrison() throws {
        let c = Court(), r = c.r
        r.harm(c.victim, 10_000, .curse, by: c.accused)
        c.t.run(1.0 / 30)
        let charge = try XCTUnwrap(r.souls[c.accused]?.trialCase)
        XCTAssertEqual(charge.victim, c.victim); XCTAssertEqual(charge.crime, "murder")
        XCTAssertEqual(charge.witnesses.map(\.id), [c.witness])
        XCTAssertFalse(charge.imprisoned)
        r.erase(c.witness); c.hear()
        XCTAssertNil(r.souls[c.accused]?.trialCase)
        XCTAssertTrue(r.canAct(c.accused))
    }

    func testConfinementTakesAwayDutiesCostsFoodAndExpires() throws {
        let c = Court(), r = c.r, a = c.accused
        let k = r.found(.kingdom, "Reeds"), army = r.found(.army, "Watch", by: a), plot = r.found(.plot, "Intrigue", by: a)
        r.groups[c.v]?.parent = k; r.groups[k]?.heir = a; r.groups[army]?.seat = c.v
        r.join(a, .kingdom, k); r.join(a, .army, army); r.join(a, .plot, plot)
        r.souls[a]?.job = "soldier"; c.state.office(a, "captain", r); r.people.order(a, .attack(c.victim))
        c.state.justiceEvidence(c.theft(), [c.witness], r)
        c.hear(after: 0); XCTAssertEqual(r.souls[a]?[.army], army)
        c.hear(); let term = try XCTUnwrap(r.souls[a]?.trialCase)
        XCTAssertTrue(term.imprisoned); XCTAssertEqual(term.judge, c.judge); XCTAssertFalse(r.canAct(a))
        XCTAssertNil(r.groups[army]?.leader); XCTAssertNil(r.groups[k]?.heir); XCTAssertNil(r.groups[plot]?.leader)
        XCTAssertEqual(r.souls[a]?[.plot], 0); XCTAssertEqual(r.souls[a]?[.army], 0)
        XCTAssertEqual(r.souls[a]?.job, ""); XCTAssertEqual(r.souls[a]?.office, "")
        XCTAssertEqual(r.part(TownsDomain.self).inside[a]?.thing, c.hall)
        XCTAssertEqual(c.t.hamlet.bodies[Int(a.index)].errand, .stay)
        XCTAssertEqual(r.people.being(a)?.isIndoors, true)
        r.souls[a]?[.food] = 0.2; c.state.prisonTurn(a, r); c.state.prisonTurn(a, r)
        XCTAssertGreaterThan(r.souls[a]![.food], 0.45); XCTAssertEqual(r.groups[c.v]?.goods[.bread], 3)
        r.time = term.until; c.state.prisonTurn(a, r)
        XCTAssertNil(r.souls[a]?.trialCase); XCTAssertTrue(r.canAct(a))
        XCTAssertEqual(r.people.being(a)?.isIndoors, false); XCTAssertNil(c.t.hamlet.bodies[Int(a.index)].errand)
    }

    func testWitnessCanProtectOrTestifyAgainstFriend() {
        for brave in [false, true] {
            let c = Court(), r = c.r
            r.souls[c.witness]?.friend = c.accused
            if !brave { r.gain(c.witness, "coward") }
            c.state.justiceEvidence(c.theft(), [c.witness], r)
            XCTAssertEqual(r.souls[c.accused]?.trialCase != nil, brave)
            c.hear(); XCTAssertEqual(r.souls[c.accused]?.isConfined, brave)
            if brave { XCTAssertLessThan(r.souls[c.accused]?.feelings[c.witness] ?? 0, 0) }
            else { XCTAssertLessThan(r.souls[c.witness]!.mood, 0) }
        }
    }

    func testConflictingTestimonyCanDefeatCharge() {
        let c = Court(), r = c.r
        let other = r.create("human", at: [24, 25]) { $0.born = -25 }!
        r.join(other, .village, c.v); r.souls[other]?.friend = c.accused
        c.state.justiceEvidence(c.theft(), [c.witness, other], r); c.hear()
        XCTAssertNil(r.souls[c.accused]?.trialCase)
        XCTAssertLessThan(c.state.civicLoyalty(c.v, r)?.weight ?? 0, 0)
        XCTAssertGreaterThan(r.souls[c.accused]?.feelings[other] ?? 0, 0)
    }

    func testSameTheftSameCustomDifferentJudges() {
        for kind in [true, false] {
            let c = Court(), r = c.r
            let culture = r.found(.culture, "Meadow")
            r.setTrait(culture, "peaceable", true); r.join(c.judge, .culture, culture)
            c.state.set(c.v, "culture", Double(culture), r)
            r.gain(c.judge, kind ? "generous" : "coldhearted")
            c.state.justiceEvidence(c.theft(), [c.witness], r); c.hear()
            XCTAssertEqual(r.souls[c.accused]?.isConfined, !kind)
            XCTAssertEqual(c.state.civicLoyalty(c.v, r) != nil, kind)
            XCTAssertEqual(r.canAct(c.accused), kind)
        }
    }

    func testNoCaseFromWarPlayerActionsOrImaginaryWitnesses() {
        let c = Court(), r = c.r
        let a = r.found(.kingdom, "North"), b = r.found(.kingdom, "South")
        r.join(c.accused, .kingdom, a); r.join(c.victim, .kingdom, b); r.setWar(a, b, true)
        var t = c.theft(); c.state.justiceEvidence(t, [c.witness], r)
        r.setWar(a, b, false); c.state.justiceEvidence(t, [c.accused, c.victim, c.judge], r)
        r.driven = [c.accused]; c.state.justiceEvidence(t, [c.witness], r); r.driven = []
        t.deed = 1; c.state.justiceEvidence(t, [c.witness], r)
        XCTAssertNil(r.souls[c.accused]?.trialCase)
        c.state.accuse(c.accused, of: "murder", witness: c.witness, victim: c.victim, in: c.v, r)
        XCTAssertNil(r.souls[c.accused]?.trialCase)
    }

    func testDiscoveryRequiresIndependentCorroboration() {
        for corroborated in [false, true] {
            let c = Court(), r = c.r
            r.harm(c.victim, 10_000, .curse, by: c.accused)
            let other = r.create("human", at: [24, 25]) { $0.born = -25 }!
            r.join(other, .village, c.v); r.gain(other, "brave")
            for w in [c.witness, corroborated ? other : c.witness] {
                c.state.accuse(c.accused, of: "murder", witness: w, victim: c.victim, in: c.v, r)
            }
            XCTAssertNotNil(r.souls[c.accused]?.trialCase)
            c.hear(); XCTAssertEqual(r.souls[c.accused]?.isConfined, corroborated)
        }
    }

    func testNoPressureCanReplaceAnIndependentJudge() {
        let c = Court(), r = c.r
        r.souls[c.accused]?.mother = c.judge
        r.civicChoice(c.witness, .justice, in: c.v, supports: true)
        r.civicChoice(c.judge, .justice, in: c.v, supports: true)
        c.state.justiceEvidence(c.theft(), [c.witness], r); c.hear()
        XCTAssertEqual(r.souls[c.accused]?.trialCase?.imprisoned, false)
        c.hear(after: 11)
        XCTAssertNil(r.souls[c.accused]?.trialCase); XCTAssertTrue(r.canAct(c.accused))
    }

    func testAStarvingPrisonCannotHoldSomeoneWithoutRations() {
        let c = Court(), r = c.r
        c.state.justiceEvidence(c.theft(), [c.witness], r); c.hear()
        XCTAssertEqual(r.souls[c.accused]?.isConfined, true)
        r.groups[c.v]?.goods = [.wood: 3]; r.souls[c.accused]?[.food] = 0.1
        c.state.prisonTurn(c.accused, r)
        XCTAssertTrue(r.canAct(c.accused)); XCTAssertEqual(r.groups[c.v]?.goods[.wood], 3)
        XCTAssertEqual(r.souls[c.accused]?[.food], 0.1)
    }

    func testNoJudgmentInAbsentiaAndNoPrisonWithoutJurisdiction() {
        let c = Court(), r = c.r
        c.state.justiceEvidence(c.theft(), [c.witness], r)
        r.held.insert(c.accused); c.hear()
        XCTAssertEqual(r.souls[c.accused]?.trialCase?.imprisoned, false)
        r.held.remove(c.accused); r.join(c.accused, .village, 0); c.state.justiceDeparted(c.accused, c.v, r)
        XCTAssertNil(r.souls[c.accused]?.trialCase)
        r.join(c.accused, .village, c.v); c.state.justiceEvidence(c.theft(), [c.witness], r); c.hear()
        XCTAssertEqual(r.souls[c.accused]?.isConfined, true)
        r.batter(c.hall, 2); c.state.prisonTurn(c.accused, r)
        XCTAssertTrue(r.canAct(c.accused)); XCTAssertEqual(r.people.being(c.accused)?.isIndoors, false)
    }
}

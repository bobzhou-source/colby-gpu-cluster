import XCTest
import WorldSim
@testable import GodWorld

final class BondageTests: XCTestCase {
    /// Vale runs the real StatesDomain on Trial, with wages under the test's control.
    private final class Siege {
        let w: Vale, r: Realm, village: Ref, crown: Ref, home: Ref, king: BodyID, worker: BodyID, neighbour: BodyID
        init(_ temperament: String = "greedy") {
            let w = Vale(), r = w.r
            self.w = w; self.r = r
            king = w.person([10, 10]); crown = r.found(.kingdom, "West", by: king)
            r.join(king, .kingdom, crown); w.s.office(king, "king", r); r.gain(king, temperament)
            home = r.found(.kingdom, "East")
            _ = w.village(1, 60, 60, under: home)
            let old = home
            village = r.found(.village, "Crossing") { $0.parent = old; $0.middle = [32, 32] }
            worker = w.person([32, 32], village); neighbour = w.person([32, 33], village)
            r.souls[worker]?.job = "farmer"; r.gain(worker, "coward")
            w.t.run(0.2)
        }
        func take() {
            r.afflict(worker, "mustered", for: 4)
            w.s.take(village, by: crown, r); w.t.run(0.2)
        }
        func month() { w.s.bondMonth(village, w.s.adults(village, r), r) }
        func earn(_ n: Int) { r.part(TownsDomain.self).earn(worker, n, r) }
    }

    func testConquestIsNotConsentAndOnlyDefendersAtTheHallAreAtRisk() {
        for temperament in ["greedy", "generous"] {
            let x = Siege(temperament), r = x.r
            let young = x.w.person([32, 32], x.village, age: 12), away = x.w.person([50, 32], x.village)
            r.souls[young]?.isGrown = false
            for person in [young, away] { r.afflict(person, "mustered", for: 4) }
            x.take()
            XCTAssertEqual(r.groups[x.village]?.parent, x.crown)
            for person in [young, away, x.neighbour] { XCTAssertNil(r.souls[person]?.bond) }
            XCTAssertNil(r.souls[x.worker]?.owner)
            XCTAssertEqual(r.souls[x.worker]?.job, "farmer")
            XCTAssertEqual(r.souls[x.worker]?.isCivicFree, temperament == "generous")
            x.earn(6); x.month()
            XCTAssertEqual(r.souls[x.worker]?.loot, temperament == "generous" ? 6 : 0)
        }
    }

    func testPrecedentCanSwayTheCourtButDoesNotEraseAPersonalDebt() {
        for helped in [false, true] {
            let x = Siege("clever"), r = x.r, culture = r.found(.culture, "Keepers")
            r.setTrait(culture, "closedhouse", true); x.w.s.set(x.crown, "culture", Double(culture), r)
            let second = x.w.person([32, 33], x.village)
            for person in [second, x.neighbour] { r.civicChoice(person, .bondage, in: x.village, supports: true) }
            if helped { r.civicMemory(x.king, "They cared for me when I was hurt.", about: x.worker, mood: 0.2, feeling: 0.4) }
            x.take()
            XCTAssertEqual(r.souls[x.worker]?.isCivicFree, helped)
        }
    }

    func testSaleConservesCoinRedirectsRealWagesAndCanBeRenounced() throws {
        let x = Siege(), r = x.r, buyer = x.neighbour
        x.take(); r.gain(buyer, "greedy"); r.souls[buyer]?.money = 1
        x.earn(3); x.month()
        XCTAssertEqual(r.souls[x.worker]?.bond?.holder, x.king)
        XCTAssertEqual(r.souls[x.king]?.money, 3)
        r.souls[buyer]?.money = 20; r.setLaw("towns.trade", false); x.month()
        XCTAssertEqual(r.souls[buyer]?.money, 20); XCTAssertEqual(r.souls[x.king]?.money, 3)
        r.setLaw("towns.trade", true); x.month()
        let sold = try XCTUnwrap(r.souls[x.worker]?.bond)
        XCTAssertEqual(sold.holder, buyer); XCTAssertGreaterThan(sold.price, 0)
        XCTAssertEqual(r.souls[buyer]?.money, 20 - sold.price); XCTAssertEqual(r.souls[x.king]?.money, 3 + sold.price)
        XCTAssertNil(r.souls[x.worker]?.owner); XCTAssertEqual(r.souls[x.worker]?.job, "farmer")
        x.earn(5); x.month(); x.month()
        XCTAssertEqual(r.souls[buyer]?.money, 25 - sold.price); XCTAssertEqual(r.souls[x.worker]?.bond?.taken, 8)
        XCTAssertGreaterThan(r.civicPressure(.bondage, in: x.village), 0)
        r.gain(buyer, "generous"); r.souls[buyer]?.friend = x.worker
        x.earn(4); x.month()
        XCTAssertNil(r.souls[x.worker]?.bond); XCTAssertEqual(r.souls[x.worker]?.loot, 4)
        XCTAssertEqual(r.souls[buyer]?.money, 25 - sold.price)
    }

    func testAWealthyNeighbourCanRefuseTheSameSale() {
        let x = Siege(), r = x.r
        x.take(); r.gain(x.neighbour, "generous"); r.souls[x.neighbour]?.money = 20
        x.month(); XCTAssertEqual(r.souls[x.worker]?.bond?.holder, x.king); XCTAssertEqual(r.souls[x.neighbour]?.money, 20)
        XCTAssertGreaterThan(r.souls[x.worker]?.feelings[x.neighbour] ?? 0, 0)
        r.gain(x.neighbour, "greedy"); x.month()
        XCTAssertEqual(r.souls[x.worker]?.bond?.holder, x.neighbour); XCTAssertLessThan(r.souls[x.neighbour]!.money, 20)
    }

    func testSolidarityCostsTheHelperAndFlightEndsBothWorkAndAllegiance() {
        let x = Siege(), r = x.r, ally = x.neighbour
        x.take(); r.gain(x.worker, "brave"); r.souls[x.worker]?.friend = ally
        r.souls[ally]?.money = 2; r.gain(ally, "greedy")
        x.earn(2); x.month()
        XCTAssertEqual(r.souls[x.worker]?.bond?.defied, true); XCTAssertEqual(r.souls[x.worker]?.loot, 2)
        XCTAssertEqual(r.souls[ally]?.money, 2); XCTAssertEqual(r.souls[x.king]?.money, 0)
        r.gain(ally, "generous"); x.month()
        XCTAssertNil(r.souls[x.worker]?.bond); XCTAssertEqual(r.souls[x.worker]?[.village], 0); XCTAssertEqual(r.souls[x.worker]?[.kingdom], 0)
        XCTAssertEqual(r.souls[x.worker]?.job, ""); XCTAssertEqual(r.souls[x.worker]?.money, 1); XCTAssertEqual(r.souls[ally]?.money, 1)
        XCTAssertLessThan(r.souls[x.king]?.feelings[ally] ?? 0, 0); XCTAssertGreaterThan(r.souls[x.worker]?.feelings[ally] ?? 0, 0)
    }

    func testCollectiveRefusalFreesEvenThoseWhoCouldNotJoin() {
        let x = Siege(), r = x.r, third = x.w.person([33, 32], x.village)
        for id in [x.neighbour, third] { r.join(id, .kingdom, x.home); r.afflict(id, "mustered", for: 4) }
        x.take(); XCTAssertNotNil(r.souls[third]?.bond)
        for id in [x.worker, x.neighbour] { r.gain(id, "brave"); r.part(TownsDomain.self).earn(id, 2, r) }
        x.month()
        for id in [x.worker, x.neighbour, third] { XCTAssertNil(r.souls[id]?.bond); XCTAssertEqual(r.souls[id]?[.village], x.village) }
        XCTAssertEqual(r.souls[x.king]?.money, 0); XCTAssertLessThan(r.civicPressure(.bondage, in: x.village), 0)
    }

    func testDeathHomecomingAndVillageDissolutionEndClaims() {
        for action in ["death", "homecoming", "dissolution", "departure"] {
            let x = Siege(), r = x.r
            x.take(); XCTAssertNotNil(r.souls[x.worker]?.bond); x.earn(4)
            switch action {
            case "death": r.harm(x.king, 10_000, .hand); x.month()
            case "homecoming": x.w.s.take(x.village, by: x.home, r); x.w.t.run(0.2)
            case "dissolution": r.end(x.village)
            default: r.join(x.worker, .village, 0)
            }
            XCTAssertNil(r.souls[x.worker]?.bond, action); XCTAssertEqual(r.souls[x.worker]?.loot, 4, action)
        }
    }
}

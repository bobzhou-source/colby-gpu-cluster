import simd
import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

final class UndeadTests: XCTestCase {
    private func field() -> Trial {
        let t = Trial(seed: 18)
        t.r.setLaw("towns.found", false); t.r.setLaw("horror.visitors", false); t.r.setLaw("hand.run.land", false)
        return t
    }
    private func walker(_ r: Realm, _ p: SIMD2<Float>, veteran: Bool = false) -> BodyID {
        r.create("zombie", at: p) { s in s[.food] = 0.32; if veteran { s.born -= 12; s.kills = 16 } }!
    }
    func testMeatAndNotMetalThenOnToTheNext() {
        let t = field(), r = t.r, z = walker(r, [20, 20]), machine = r.create("assembler", at: [20.1, 20])!, cow = r.create("cow", at: [20.7, 20])!
        r.driven = [machine, cow]; r.harm(cow, r.stats(cow)[.health] * 0.96, .hand)
        var eating = false
        for _ in 0..<60 { t.run(0.1); if case .feed(cow)? = t.hamlet.bodies[Int(z.index)].errand { eating = true } }
        XCTAssertTrue(eating); XCTAssertFalse(r.isAlive(cow)); XCTAssertGreaterThan(r.souls[z]![.food], 0.65); XCTAssertEqual(r.people.being(machine)?.health, 1)
        let next = r.create("cow", at: r.place(z)!)!; r.driven.append(next); t.run(3)
        XCTAssertLessThan(r.people.being(next)!.health, 1)
    }
    func testFullWoundedAndAloneAgainstTenStillBitesAnOldFriend() {
        let t = field(), r = t.r, z = walker(r, [20, 20]), h = r.part(HorrorDomain.self)
        r.souls[z]![.food] = 1; r.harm(z, r.stats(z)[.health] * 0.82, .hand)
        var people: [BodyID] = []
        for j in 0..<10 {
            let x = r.create("human", at: [21 + Float(j % 5), 20 + Float(j / 5)])!
            h.arm(x, "stake", .weapon, "wood", r); people.append(x)
        }
        r.driven = people; r.souls[z]?.friend = people[0]; r.feel(z, for: people[0], 1)
        t.run(3)
        XCTAssertLessThan(r.people.being(people[0])!.health, 1)
        XCTAssertEqual(h.aim[z], people[0]); XCTAssertEqual(h.risen[z]?.stage, 0)
    }
    func testStoneHidesASilentPersonButNoiseGivesThemAway() {
        let t = field(), r = t.r, z = walker(r, [20.5, 20.5]), human = r.create("human", at: [24.5, 20.5])!
        r.driven = [human]
        for y in 16...24 { r.land.edit(r.land.index([22.5, Float(y)])!) { $0.cover = .wallStone } }
        t.run(2); XCTAssertNil(r.part(HorrorDomain.self).aim[z]); XCTAssertEqual(r.people.being(human)?.health, 1)
        r.afflict(human, "singing", for: Realm.month); t.run(2)
        XCTAssertEqual(r.part(HorrorDomain.self).aim[z], human); XCTAssertLessThan(r.place(z)!.x, 22)
    }
    func testPlankFenceAndDitchHoldOnlyTheDull() {
        for fence in [true, false] {
            for veteran in [true, false] {
                let t = field(), r = t.r; r.setAge(.blackout)
                let z = walker(r, [18.5, 20.5], veteran: veteran), cow = r.create("cow", at: [24.5, 20.5])!
                r.driven = [cow]
                r.land.edit(r.land.index([21.5, 20.5])!) { if fence { $0.cover = .wallPlank } else { $0.rise = -6; $0.water = 210 } }
                t.run(9)
                if veteran { XCTAssertLessThan(r.people.being(cow)!.health, 1) }
                else { XCTAssertGreaterThan(r.place(z)!.x, 20); XCTAssertLessThan(r.place(z)!.x, 21); XCTAssertEqual(r.people.being(cow)?.health, 1) }
            }
        }
    }
    func testThinkingWalkerCanDeclineAMeal() {
        let t = field(), r = t.r; r.setAge(.blackout)
        let z = walker(r, [20, 20], veteran: true), cow = r.create("cow", at: [20.5, 20])!
        r.driven = [cow]; r.souls[z]![.food] = 1; t.run(2)
        XCTAssertEqual(r.people.being(cow)?.health, 1)
    }
    func testTheHerdRuns() {
        let t = field(), r = t.r, z = walker(r, [20, 20]), cow = r.create("cow", at: [24, 20])!
        var fled = false
        for _ in 0..<40 { t.run(0.1); if r.souls[cow]?.urge == "life.flee" { fled = true } }
        XCTAssertTrue(fled); XCTAssertGreaterThan(r.place(cow)!.x, 24); XCTAssertTrue(r.isAlive(z))
    }
    func testOneSupperTwoClaims() {
        let t = field(), r = t.r; r.setAge(.blackout)
        let cow = r.create("cow", at: [20, 20])!; r.harm(cow, 9999, .hand); t.run(0.5)
        let z = walker(r, [20, 20], veteran: true), g = r.create("ghoul", at: [20.5, 20])!
        t.run(2); XCTAssertLessThan(r.regard(g, z), 0); XCTAssertLessThan(r.regard(z, g), 0)
        XCTAssertTrue((r.people.being(g)?.health ?? 0) < 1 || (r.people.being(z)?.health ?? 0) < 1)
    }
    func testCourtProtectsItsFood() {
        let t = field(), r = t.r, h = r.part(HorrorDomain.self); r.setAge(.blackout)
        let a = r.create("human", at: [20, 20])!, b = r.create("human", at: [21, 20])!
        h.makeVampire(a, by: nil, r); h.makeVampire(b, by: a, r)
        r.souls[a]![.blood] = 0.08; r.souls[b]![.blood] = 0.08; t.run(4)
        XCTAssertEqual(r.people.being(a)?.health, 1); XCTAssertEqual(r.people.being(b)?.health, 1); XCTAssertNil(h.bites[a]); XCTAssertNil(h.bites[b])
        XCTAssertTrue(r.isNight); XCTAssertNotNil(h.veins[a]); XCTAssertNotNil(h.veins[b])
        XCTAssertEqual(r.groups[r.souls[a]![.circle]]?.text, "court"); XCTAssertEqual(r.souls[a]?[.circle], r.souls[b]?[.circle])
        let p = r.place(a)!, cow = r.create("cow", at: p + [3, 0])!, z = walker(r, p + [0.5, 0]); r.driven.append(cow)
        t.run(6); XCTAssertTrue(!r.isAlive(z) || r.far(z, cow) > 4 || (r.people.being(z)?.health ?? 1) < 0.8,
            "court \(r.souls[a]?.urge ?? "") \(r.souls[b]?.urge ?? ""), alarms \(h.alarms), health \(r.people.being(z)?.health ?? -1), distance \(r.far(a, z)), \(r.far(b, z))")
        XCTAssertLessThan(r.regard(a, z), 0); XCTAssertLessThan(r.regard(b, z), 0)
    }
    func testOathAndRelease() {
        let t = field(), r = t.r, h = r.part(HorrorDomain.self), lord = r.create("lich", at: [20, 20])!, guardID = r.create("skeleton", at: [25, 20])!
        r.driven.append(lord); t.run(4); XCTAssertEqual(h.risen[guardID]?.master, lord); XCTAssertLessThan(r.far(guardID, lord), 3)
        r.harm(lord, 9999, .hand); t.run(1); XCTAssertNil(h.risen[guardID]?.master); XCTAssertTrue(r.isAlive(guardID))
    }
    func testYearsSinceRisingNotYearsBeforeDeath() throws {
        let t = field(), r = t.r, a = r.create("human", at: [20, 20]) { $0.born -= 40; $0.kills = 20 }!
        r.afflict(a, "infected", for: Realm.year); r.harm(a, 9999, .hand); t.run(6)
        XCTAssertTrue(r.isAlive(a)); XCTAssertEqual(r.souls[a]?.species, "zombie"); XCTAssertEqual(r.part(HorrorDomain.self).risen[a]?.stage, 0)
        let cow = r.create("cow", at: [44, 44])!; r.afflict(cow, "infected", for: Realm.year); r.harm(cow, 9999, .hand); t.run(6)
        XCTAssertTrue(r.isAlive(cow)); XCTAssertEqual(r.souls[cow]?.species, "glitched")
    }
    func testVeteranWaitsAndLeadsAcrossSave() throws {
        let t = field(), r = t.r, h = r.part(HorrorDomain.self), old = walker(r, [18, 20], veteran: true), young = walker(r, [13, 20])
        let cow = r.create("cow", at: [25, 20])!; r.driven.append(cow); t.run(3)
        XCTAssertEqual(r.souls[old]?.task, "Waiting for night"); XCTAssertEqual(h.risen[young]?.leader, old); XCTAssertLessThan(r.far(young, old), 4)
        let (s, l) = try Realm.read(r.saved()), u = field(); try u.r.open(s, l)
        let leader = try XCTUnwrap(u.r.reborn[old]), follower = try XCTUnwrap(u.r.reborn[young]), after = u.r.part(HorrorDomain.self)
        XCTAssertEqual(after.risen[leader]?.stage, 3); XCTAssertEqual(after.risen[follower]?.leader, leader)
        u.r.setAge(.blackout); u.run(2); XCTAssertGreaterThan(u.r.place(leader)!.x, 18)
    }
    func testAlarmDoesNotTurnBackABurningWalker() {
        let t = field(), r = t.r; r.setAge(.blackout)
        let z = walker(r, [18.5, 20.5]), cow = r.create("cow", at: [24.5, 20.5])!
        r.driven = [cow]; t.run(1.1)
        XCTAssertEqual(r.part(HorrorDomain.self).aim[z], cow)
        r.part(GiftsDomain.self).escapeFire(z, from: [21.5, 20.5], r)
        XCTAssertFalse(r.has(status: "afraid", z))
        r.afflict(z, "burning", for: Realm.month); t.run(1)
        XCTAssertEqual(r.souls[z]?.urge, "horror.dead")
        XCTAssertGreaterThan(r.place(z)!.x, 18.5)
    }
    func testFireTeachesOnlyThoseWhoCanLearn() {
        for kind in ["fresh", "dim", "veteran"] {
            let t = field(), r = t.r; r.setAge(.blackout)
            let z = walker(r, [18.5, 20.5], veteran: kind != "fresh"), cow = r.create("cow", at: [24.5, 20.5])!
            if kind == "dim" { r.gain(z, "dim") }; r.driven.append(cow)
            let fire = r.land.index([21.5, 20.5])!; r.land.edit(fire) { $0.fire = 220 }
            var crossed = false
            for _ in 0..<80 { t.run(0.1); if let p = r.place(z), r.land.index(p) == fire { crossed = true } }
            XCTAssertEqual(crossed, kind != "veteran", kind)
            if kind == "veteran" { XCTAssertLessThan(r.far(z, cow), 1.4) }
        }
    }
}

final class UndeadWatch: XCTestCase {
    func testNorth() throws { try watch(1...2) }
    func testEast() throws { try watch(3...4) }
    func testSouth() throws { try watch(5...6) }
    func testWest() throws { try watch(7...8) }
    private func watch(_ seeds: ClosedRange<Int>) throws {
        for seed in seeds {
            let t = Trial(side: 48, seed: UInt64(seed)), r = t.r
            let town = try XCTUnwrap(r.part(TownsDomain.self).settle(nil, at: [24, 24], r))
            for j in 0..<16 { let id = r.create("human", at: [Float(22 + j % 4), Float(22 + j / 4)])!; r.join(id, .village, town) }
            for j in 0..<6 { r.create("cow", at: [Float(28 + j % 3), Float(23 + j / 3)]) }
            for j in 0..<5 { r.create("zombie", at: [34, Float(22 + j)]) { $0[.food] = 0.4 } }
            var events: [String: Int] = [:]
            for year in 1...10 {
                for _ in 0..<Int(Realm.year * 30) {
                    t.run(1.0 / 30)
                    for e in r.tidings where [.died, .hunted, .turned, .bitten, .buried].contains(e.event) {
                        let k = e.who.flatMap { r.souls[$0]?.species } ?? "gone", by = e.other.flatMap { r.souls[$0]?.species } ?? "-"
                        if ["cow", "human", "zombie", "glitched"].contains(k) { events["\(k):\(e.event):\(by):\(String(describing: e.cause))", default: 0] += 1 }
                    }
                }
                let kinds = ["human", "cow", "zombie", "glitched"].map { r.part(LifeDomain.self).census[$0] ?? 0 }
                print("VALLEY", seed, year, kinds, "village", r.members[town]?.count ?? 0, "hunters", r.souls.values.filter { $0.traits.contains("hunter") }.count, events); events = [:]
            }
        }
    }
}

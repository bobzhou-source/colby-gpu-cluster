import VoxelEngine
import WorldSim
import XCTest
import simd
@testable import GodWorld

/// Monthly exposure samples, but every birth, conception and death. Only humans:
/// wildlife turning over in the same valley isn't evidence of a village surviving.
struct HumanHazards {
    private var months = 0, available = 0, partnered = 0, conceptions = 0, pairs = 0, births = 0, living = 0
    private var deaths: [String: Int] = [:]
    private var sickness: [String: SIMD8<Float>] = [:]
    private var pairedAdults = 0, singleAdults = 0, noRoom = 0, noFood = 0, smallFamilies = 0
    /// What people are doing while they starve next to a store with food in it: task, and whether a place to eat stands.
    private var starving: [String: Int] = [:]

    mutating func sample(_ r: Realm) {
        let body = r.part(BodyDomain.self)
        living = 0
        for (id, s) in r.souls where s.species == "human" && r.isAlive(id) {
            living += 1
            if s[.food] < 0.1 {
                let towns = r.part(TownsDomain.self), stores = towns.food(s[.village], r)
                if stores > 0 {
                    let table = r.structures.contains { $0.value.group == s[.village] && ["store", "hall", "fire", "bakery", "market"].contains($0.value.kind) && towns.works($0.key, r) }
                    var why = ""
                    if s.urge == "gifts.helpless" {
                        for status in ["asleep", "stunned", "frozen", "rooting"] where r.has(status: status, id) { why += " " + status }
                        if s[.sleep] <= 0.1 { why += " worn out" }
                        if body.more[id]?.waitingFor != nil { why += " waiting for soup" }
                        if towns.meal(for: id, s, s[.village], r) == nil { why += " nothing it can eat" }
                    }
                    starving["\(s.urge)/\(s.task)\(why)\(table ? "" : " NOTABLE")\(r.people.being(id)?.isIndoors == true ? " indoors" : "")\(stores < 5 ? " scraps" : "")", default: 0] += 1
                }
            }
            if s.sex == .female, s.isGrown, r.years - s.born < Double(r.stats(id)[.lifespan]) * 0.75 {
                if let lover = s.lover, r.isAlive(lover) { pairedAdults += 1 } else { singleAdults += 1 }
                if s[.food] < 0.35 || (s.nutrition ?? s[.food]) < 0.4 { noFood += 1 }
                if (r.groups[s[.village]]?.numbers["room"] ?? 1) <= 0 { noRoom += 1 }
                if s.children - (body.more[id]?.buried ?? 0) >= BodyDomain.most(id, r) { smallFamilies += 1 }
            }
            if s.sex == .female, body.mayBear(id, r) {
                available += 1
                if let lover = s.lover, r.isAlive(lover) { partnered += 1 }
            }
        }
        months += living
    }

    mutating func events(_ r: Realm) {
        for t in r.tidings {
            switch t.event {
            case .born, .died, .mated, .fellInLove:
                guard let id = t.who, let s = r.souls[id], s.species == "human" else { continue }
                switch t.event {
                case .died:
                    deaths[t.cause.map { "\($0)" } ?? "unknown", default: 0] += 1
                    if t.cause == .sickness || t.cause == .hunger {
                        let marks = s.statuses.keys.filter { Illnesses.byStatus[$0] != nil || $0 == "poisoned" }.sorted().joined(separator: "+")
                        let cause = t.cause == .hunger ? "hunger" : t.other.flatMap { r.souls[$0]?.species } ?? (marks.isEmpty ? "unmarked" : marks)
                        let stores = r.part(TownsDomain.self).food(s[.village], r)
                        let measures = SIMD8<Float>(1, r.resistance(id), s.nutrition ?? s[.food], s[.sleep], s[.warmth], s[.food], stores > 0 ? 1 : 0, s[.village] != 0 ? 1 : 0)
                        sickness[cause, default: .zero] += measures
                    }
                case .born: if s.mother != nil { births += 1 }
                case .mated: if t.other != nil, s.sex == .female { conceptions += 1 }
                case .fellInLove: pairs += 1
                default: break
                }
            default: break
            }
        }
    }

    func checkDeaths() {
        XCTAssertNil(deaths["unknown"], "a person died without a cause: \(deaths)")
        XCTAssertFalse(deaths.isEmpty, "a century passed without a recorded human death")
    }

    func report(_ name: String) {
        let years = Double(months) / 12
        func rate(_ n: Int) -> Double { years > 0 ? Double(n) / years : 0 }
        let danger = deaths.reduce(0) { $0 + ($1.key == "age" ? 0 : $1.value) }
        print("HOUSEHOLDS \(name) reproductive woman-months paired=\(pairedAdults) single=\(singleAdults) lowFood=\(noFood) noRoom=\(noRoom) familyLimit=\(smallFamilies)")
        print("STARVING \(name)", starving.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)=\($0.value)" }.joined(separator: "; "))
        for k in sickness.keys.sorted() { let m = sickness[k]!; print("CAUSE \(name) \(k) deaths=\(m[0]) means at death [count, resistance, recent food, rest, warmth, food, store available, in village]", m / m[0]) }
        let wait = conceptions == 0 ? Double.infinity : Double(available) / 12 / Double(conceptions)
        print("HAZARD \(name) humans=\(living) personYears=\(years) nonAge/year=\(rate(danger)) births=\(births) pairs=\(pairs) conceptions=\(conceptions) eligibleYears/conception=\(wait) eligibleMonths=\(available) partneredMonths=\(partnered) deaths/year", deaths.mapValues(rate).sorted { $0.key < $1.key })
    }
}

/// What a life leaves behind, and what it is good for. Everybody in here is held by the hand, so that no other wish gets in between.
final class BodyLivesTests: XCTestCase {
    /// Strangers are given a make and traits of their own a second after they come. This waits for that and leaves plain people.
    private func plain(_ all: [BodyID], _ t: Trial) { let r = t.r; t.run(2.2)
        for id in all { let make = r.souls[id]![.make]; XCTAssertNotEqual(make, 0); r.groups[make]!.traits = ["reason", "memory", "feeling", "speech"]
            for s in r.souls[id]!.statuses.keys.sorted() { r.cure(id, s) }; r.souls[id]!.traits = []; r.souls[id]!.items = [:]; r.souls[id]!.memories = []; r.renew(id) } }
    private func people(_ t: Trial, _ at: SIMD2<Float>...) throws -> [BodyID] {
        t.r.setLaw("towns.found", false)
        let all = try at.map { try XCTUnwrap(t.r.create("human", at: $0)) }
        t.r.driven = all; t.run(1)
        for id in all { t.r.join(id, .make, 0); t.r.souls[id]!.traits = []; t.r.souls[id]!.isGrown = true; t.r.souls[id]!.born = t.r.years - 30; t.r.souls[id]!.memories = []; t.r.cure(id, "asleep"); t.r.renew(id) }
        return all
    }
    private func pursue(_ urge: UrgeID, _ id: BodyID, _ t: Trial, most: Int = 60) { for _ in 0..<most { let x = t.r.part(BodyDomain.self).pursue(urge, id, t.r); t.run(1.0 / 3); if x != .going { return } } }

    func testThoseYouPutDownCanThinkWhateverTheLandMarksThemWith() throws {
        for mark in ["aglow", "rooted", "giftwater", "bodysandwich", "comet"] {
            let t = Trial(), r = t.r, body = r.part(BodyDomain.self), id = try XCTUnwrap(r.create("human", at: [30, 30]))
            let g = r.found(.make, "Townsfolk of Nobody") { $0.traits = [mark]; $0.middle = [30, 30]; $0.make = Make(species: "human", diet: Lore.species["human"]!.diet) }
            r.join(id, .make, g); t.run(1.5)
            XCTAssertTrue(r.can(id, .reason) && r.can(id, .feeling) && r.can(id, .memory), mark); XCTAssertTrue(r.groups[g]!.traits.contains(mark)); XCTAssertTrue(r.groups[g]!.traits.contains("pairs"))
            // A world kept while they were hollow heals when it is opened.
            r.groups[g]!.traits = [mark]; XCTAssertFalse(r.can(id, .reason)); try body.load(Data(), r); XCTAssertTrue(r.can(id, .reason), mark)
        }
    }
    func testAPlacedHandfulOfPeopleCanAllThink() throws {
        let t = Trial(), r = t.r; r.land.tiles.indices.forEach { i in r.land.edit(i) { $0.biome = .meadow } }
        for x in 0..<8 { _ = t.wield("hand.spawn.human", 6 + Float(x) * 7, 30) }; t.run(1.5)
        let folk = r.souls.filter { $0.value.species == "human" }.keys; XCTAssertGreaterThanOrEqual(folk.count, 8); XCTAssertTrue(folk.allSatisfy { r.can($0, .reason) })
    }
    /// However long the steps are, somebody who sits down at a full store gets up fed.
    func testAMealEndsHoweverLongTheStepsAre() throws {
        for dt in [1.0 / 30, 0.1, 0.11] {
            let t = Trial(), r = t.r, id = try people(t, [24, 22])[0], towns = r.part(TownsDomain.self)
            let village = try XCTUnwrap(towns.settle(nil, at: [22, 22], r))
            r.join(id, .village, village); r.souls[id]![.food] = 0.3
            XCTAssertNotNil(towns.meal(for: id, r.souls[id]!, village, r))
            let began = r.time; var last = Pursuit.going, eaten = 0
            while last == .going, r.time - began < 30 {
                let stored = towns.food(village, r); last = towns.pursue("towns.eat", id, r); eaten += stored - towns.food(village, r)
                for _ in 0..<10 { t.hamlet.walk(Float(dt)); r.step(dt) }
            }
            XCTAssertEqual(last, .done, "steps of \(dt)")
            XCTAssertGreaterThan(r.souls[id]![.food], 0.4, "steps of \(dt)"); XCTAssertEqual(eaten, 1, "steps of \(dt)")
        }
    }
    /// The near bank is a wall: the way out is the far one.
    func testWhoeverIsInDeepWaterSwimsToABankThatCanBeClimbed() throws {
        let t = Trial(side: 32), r = t.r, id = try people(t, [10.5, 12.5])[0], body = r.part(BodyDomain.self)
        for i in r.land.tiles.indices { let x = i % 32, y = i / 32, isPit = (10...14).contains(x) && (8...16).contains(y)
            r.land.edit(i) { $0.growth = .none; $0.water = isPit ? 255 : 0; $0.rise = isPit ? -3 : x >= 15 ? 0 : 5 } }
        XCTAssertEqual(body.pursue("body.landfall", id, r), .going)
        XCTAssertGreaterThan(try XCTUnwrap(body.acts[id]).goal.x, 15)
    }
    func testGoingUnderWakesASleeperAndEndsAPanic() throws {
        let t = Trial(), r = t.r, id = try people(t, [20, 20])[0]
        r.afflict(id, "asleep", for: 60); r.afflict(id, "afraid", for: 30); r.afflict(id, "confused", for: 30)
        XCTAssertEqual(r.part(GiftsDomain.self).pursue("gifts.flee", id, r), .going)
        r.afflict(id, "drowning", for: 2)
        XCTAssertFalse(r.has(status: "asleep", id))
        for urge in ["gifts.flee", "gifts.stagger"] { XCTAssertEqual(r.part(GiftsDomain.self).pursue(urge, id, r), .done, urge) }
    }
    /// Lying asleep is the most pressing of urges, and nobody may starve of it beside a full store.
    func testHungerWakesASleeperWithAStoreToEatFrom() throws {
        let t = Trial(), r = t.r, id = try people(t, [24, 22])[0], village = try XCTUnwrap(r.part(TownsDomain.self).settle(nil, at: [22, 22], r))
        r.join(id, .village, village); r.groups[village]!.goods[.grain] = 20; r.driven = []
        r.souls[id]![.food] = 0.3; r.souls[id]![.sleep] = 0.6; r.afflict(id, "asleep", for: 200); t.run(2)
        XCTAssertEqual(r.souls[id]!.urge, "gifts.helpless"); XCTAssertTrue(r.has(status: "asleep", id))
        r.souls[id]![.food] = 0.12; t.run(3)
        XCTAssertFalse(r.has(status: "asleep", id)); var best: Float = 0
        for _ in 0..<30 { t.run(1); best = max(best, r.souls[id]![.food]) }
        XCTAssertGreaterThan(best, 0.3)
    }
    func testPeopleSitOutAThunderstormIndoors() throws {
        let t = Trial(side: 32), r = t.r, id = try people(t, [15.5, 16.5])[0], towns = r.part(TownsDomain.self), sky = r.part(SkyDomain.self)
        r.setLaw("sky.weather", false); let village = try XCTUnwrap(towns.settle(nil, at: [16.5, 16.5], r)); r.join(id, .village, village)
        XCTAssertNotNil(towns.raise("house", 13 * 32 + 18, village, done: 1, r)); for n in Need.allCases { r.souls[id]![n] = 1 }; r.driven = []
        sky.send("thundercloud", at: [15.5, 16.5], r, seconds: 25, chasing: id, size: 6); var isCovered = false
        for _ in 0..<200 { t.run(0.1); r.people.heal(id, 1); if r.people.being(id)?.isIndoors == true, r.souls[id]!.urge == "towns.shelter", !r.clouds.isEmpty { isCovered = true } }
        XCTAssertTrue(isCovered); t.run(12); XCTAssertNotEqual(r.souls[id]!.urge, "towns.shelter")
    }
    /// A village with a house, two grown-ups, and a child that is nobody's yet. Nobody thinks for himself.
    private func hamletWithAHouse() throws -> (t: Trial, folk: [BodyID], child: BodyID, village: Ref, door: SIMD2<Float>, out: SIMD2<Float>) {
        let t = Trial(), r = t.r, towns = r.part(TownsDomain.self), all = try people(t, [32, 34], [33, 34], [32, 35])
        let v = try XCTUnwrap(towns.settle(nil, at: [32, 32], r)), town = try XCTUnwrap(towns.towns[v]); towns.survey(town, r)
        let house = try XCTUnwrap(towns.raise("house", try XCTUnwrap(towns.spot("house", town, r)), v, done: 1, r))
        if !town.builds.contains(house) { town.builds.append(house) }
        for id in all { r.join(id, .village, v) }; t.run(1.5)
        for id in all { r.join(id, .make, 0); r.souls[id]!.traits = []; r.cure(id, "asleep"); for n in Need.allCases { r.souls[id]![n] = 1 } }
        r.souls[all[2]]!.isGrown = false; r.souls[all[2]]!.born = r.years - 4; for id in all { r.renew(id) }
        let door = towns.door(house, r), out = simd_normalize(door - r.structures[house]!.middle)
        return (t, Array(all.prefix(2)), all[2], v, door, out)
    }
    func testASmallOneRunsForTheDoorAndNotJustAway() throws {
        let (t, _, child, _, door, out) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self), at = door + out * 4
        r.people.place(child, at: SIMD3(at, 0)); let wolf = try XCTUnwrap(r.create("wolf", at: at + out * 4)); r.driven.append(wolf)
        body.more[child, default: .init()].foe = wolf; body.more[child]!.foeUntil = r.time + 60; r.souls[child]![.safety] = 0.1; r.souls[child]!.urge = "body.flee"
        var isIn = false; for _ in 0..<30 where !isIn { _ = body.pursue("body.flee", child, r); t.run(1.0 / 3); isIn = r.people.being(child)?.isIndoors == true }
        XCTAssertTrue(isIn, "at \(r.place(child) ?? .zero), the door is at \(door)")
        for _ in 0..<6 { XCTAssertEqual(body.pursue("body.flee", child, r), .going, "the wolf is still there"); t.run(1.0 / 3); XCTAssertEqual(r.people.being(child)?.isIndoors, true) }
        r.people.place(wolf, at: SIMD3(2, 2, 0)); XCTAssertEqual(body.pursue("body.flee", child, r), .done)
    }
    func testNobodyRunsPastTheBeastToGetHome() throws {
        let (t, _, child, _, door, out) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self), at = door + out * 5
        XCTAssertNotNil(body.shelter(child, r.souls[child]!, at, from: at + out * 3, r)); XCTAssertNil(body.shelter(child, r.souls[child]!, at, from: at - out * 2, r))
    }
    func testTheVillageComesForAChildBeforeItIsBitten() throws {
        let (t, folk, child, _, _, _) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self)
        r.people.place(child, at: SIMD3(32, 44, 0)); let wolf = try XCTUnwrap(r.create("wolf", at: [34, 44])); r.driven.append(wolf); t.run(0.5); t.hamlet.hurt(wolf, 0.9, push: .zero, cause: .crush)
        XCTAssertTrue(body.isMatch(body.force(folk[0], r) + body.force(folk[1], r), for: wolf, r)); XCTAssertEqual(body.force(child, r), 0)
        r.driven = [wolf, child]; for id in folk { r.souls[id]!.urge = "" }
        r.tell(Tiding(.hunted, child, by: wolf, at: [34, 44])); var came = Set<BodyID>()
        for _ in 0..<60 { t.run(1.0 / 30); for id in folk where r.souls[id]?.urge == "body.hitback" { came.insert(id) } }
        XCTAssertEqual(came.count, 2, "ten metres away, and nobody got up"); XCTAssertTrue(folk.contains { simd_distance(r.place($0)!, [32, 44]) < 9 })
    }
    func testAChildThatSeesABeastDoesNotWaitToBeBitten() throws {
        let (t, _, child, village, _, _) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self), wolf = try XCTUnwrap(r.create("wolf", at: [35, 35]))
        r.driven = [wolf]; body.more[child]?.foe = nil; body.callIn(near: [34, 35], from: wolf, of: village, r)
        XCTAssertEqual(body.more[child]?.foe, wolf); XCTAssertLessThan(r.souls[child]![.safety], 0.35)
    }
    func testNobodyTakesAChildAlongToTheWoods() throws {
        let (t, folk, child, _, _, _) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self); r.souls[child]!.mother = folk[0]
        r.people.place(folk[0], at: SIMD3(32, 32, 0)); XCTAssertEqual(body.pursue("body.trail", child, r), .going)
        r.people.place(folk[0], at: SIMD3(32, 58, 0)); XCTAssertNotEqual(body.pursue("body.trail", child, r), .going)
        // And it plays where the fire can be seen, or on the way back there.
        let s = r.souls[child]!; XCTAssertEqual(body.yard(s, [33, 34], r), [33, 34]); XCTAssertLessThan(simd_distance(body.yard(s, [32, 52], r), [32, 32]), 12)
    }
    func testWhoKilledAWolfInAngerHasNothingAgainstTheNeighbours() throws {
        let t = Trial(), r = t.r, all = try people(t, [20, 20], [21, 20]), a = all[0], hen = try XCTUnwrap(r.create("hen", at: [20.5, 20]))
        r.afflict(a, "angry", for: 30); for _ in 0..<40 where r.isAlive(hen) { r.harm(hen, 1000, .claw, by: a) }; t.run(0.3)
        XCTAssertFalse(r.isAlive(hen)); XCTAssertFalse(r.has(status: "raging", a))
    }
    func testTheRagingKnowTheirOwnAndNobodyTouchesAChild() throws {
        let t = Trial(), r = t.r, gifts = r.part(GiftsDomain.self), all = try people(t, [32, 32], [33, 32], [34, 32], [36, 32]), a = all[0], friend = all[1], child = all[2], stranger = all[3]
        let v = try XCTUnwrap(r.part(TownsDomain.self).settle(nil, at: [32, 30], r)); for id in [a, friend] { r.join(id, .village, v) }; r.souls[child]!.isGrown = false; r.renew(child)
        r.souls[a]!.feelings = [friend: 0.5, child: -0.9]; r.cure(a, "angry"); r.afflict(a, "raging", for: 30)
        XCTAssertEqual(gifts.enemy(a, r), stranger); r.people.place(stranger, at: SIMD3(60, 60, 0)); XCTAssertNil(gifts.enemy(a, r))
        r.souls[a]!.feelings[friend] = -0.9; XCTAssertEqual(gifts.enemy(a, r), friend, "whom he cannot stand he still goes for")
    }
    /// Hushed but for one wish, so that nothing else decides the test.
    private func only(_ wish: UrgeID, _ id: BodyID, _ r: Realm) { r.souls[id]!.hushed = Set(Lore.urges.map(\.id)).subtracting([wish]); r.souls[id]!.urge = ""; r.souls[id]!.rests = [:] }
    func testANapBeginsWithLyingDown() throws {
        let t = Trial(), r = t.r, id = try XCTUnwrap(people(t, [20, 20]).first); r.driven = []
        only("body.nap", id, r); r.souls[id]![.sleep] = 0.4; let was = r.tally["urge.body.nap"] ?? 0
        var isAsleep = false; for _ in 0..<30 where !isAsleep { t.run(0.2); isAsleep = r.has(status: "asleep", id) }
        XCTAssertTrue(isAsleep); XCTAssertGreaterThan(r.tally["urge.body.nap"] ?? 0, was)
    }
    private func cover(_ frost: UInt8, _ r: Realm) { for i in r.land.tiles.indices { r.land.edit(i) { $0.frost = frost } } }
    func testChildrenPlayInTheSnowAndComeInWhenTheyAreCold() throws {
        let (t, folk, child, _, _, _) = try hamletWithAHouse(), r = t.r, towns = r.part(TownsDomain.self), mother = folk[0], friend = folk[1]; plain(folk + [child], t); r.driven = []
        // Only the snow this test lays and takes away.
        r.setLaw("sky.seasons", false); let yard = try XCTUnwrap(r.place(child))
        let house = try XCTUnwrap(r.structures.values.first { $0.kind == "house" }?.id); r.souls[child]!.mother = mother; r.souls[child]!.home = house
        r.souls[friend]!.isGrown = false; r.souls[friend]!.born = r.years - 5; r.renew(friend)
        r.souls[mother]!.hushed = Set(Lore.urges.map(\.id)); for id in [child, friend] { only("body.snow", id, r) }
        func play(_ most: Int, until isOver: () -> Bool) { for _ in 0..<most where !isOver() { cover(120, r)
            for id in [child, friend, mother] { for n in Need.allCases { r.souls[id]![n] = 1 }; r.souls[id]!.rests = [:] }; r.souls[mother]!.mood = 0; t.run(0.2) } }
        // A hit is a laugh and nothing worse.
        var hasLaughed = false; play(300) { hasLaughed = hasLaughed || t.hamlet.shots.contains { $0.0 == .snowball } && (r.has(status: "laughing", child) || r.has(status: "laughing", friend)); return hasLaughed }
        XCTAssertTrue(hasLaughed)
        for id in [child, friend] { XCTAssertEqual(r.people.being(id)?.health, 1); XCTAssertFalse(r.has(status: "slowed", id)); XCTAssertFalse(r.souls[id]!.memories.contains { $0.event == .hurt }) }
        // Alone, a child builds a snowman. It lasts as long as the snow.
        r.souls[friend]!.isGrown = true; r.souls[friend]!.born = r.years - 30; r.souls[friend]!.mood = 0; r.souls[friend]!.hushed = Set(Lore.urges.map(\.id)); r.renew(friend)
        func snowmen() -> Int { r.structures.values.filter { $0.kind == "snowman" }.count }
        play(400) { snowmen() > 0 }; XCTAssertEqual(snowmen(), 1)
        // There is a snowman already, so it takes another child to play with. Too cold: called in, and through the door.
        r.souls[friend]!.isGrown = false; r.souls[friend]!.born = r.years - 5; r.renew(friend); r.people.place(child, at: SIMD3(yard, 0)); r.people.place(friend, at: SIMD3(yard + [1.5, 0], 0))
        r.souls[child]!.urge = ""; play(100) { r.souls[child]!.urge == "body.snow" }; XCTAssertEqual(r.souls[child]!.urge, "body.snow")
        r.souls[child]![.warmth] = 0.38; for _ in 0..<100 where towns.inside[child] == nil { t.run(0.2) }
        XCTAssertEqual(towns.inside[child]?.thing, house); XCTAssertTrue(r.souls[child]!.thoughts.contains { $0.text.hasSuffix("called me in. I was winning.") })
        for _ in 0..<150 where snowmen() > 0 { cover(0, r); t.run(0.2) }; XCTAssertEqual(snowmen(), 0)
    }
    func testTheWhiteOfWinterIsSnowToPlayIn() throws {
        let (t, folk, child, _, _, _) = try hamletWithAHouse(), r = t.r, friend = folk[1]; plain(folk + [child], t); r.driven = []
        r.souls[friend]!.isGrown = false; r.souls[friend]!.born = r.years - 5; r.renew(friend); r.souls[folk[0]]!.hushed = Set(Lore.urges.map(\.id)); for id in [child, friend] { only("body.snow", id, r) }
        for i in r.land.tiles.indices where !r.land[i].isBuilt { r.land.edit(i) { $0.soil = .soil; $0.biome = .meadow; $0.cover = .none; $0.frost = 0 } }
        func plays() -> Bool { for _ in 0..<15 { for id in [child, friend] { for n in Need.allCases { r.souls[id]![n] = 1 }; r.souls[id]!.rests = [:] }; t.run(0.2); if r.souls[child]!.urge == "body.snow" { return true } }; return false }
        let i = try XCTUnwrap(r.place(child).flatMap(r.land.index)); XCTAssertFalse(r.snowy(i)); XCTAssertFalse(plays())
        r.time = 0.68 * Realm.year; XCTAssertTrue(r.snowy(i)); XCTAssertTrue(plays()); XCTAssertLessThan(r.land[i].frost, 64)
        r.land.edit(i) { $0.biome = .fanDunes }; XCTAssertFalse(r.snowy(i)); r.land.edit(i) { $0.biome = .meadow }; XCTAssertTrue(r.snowy(i))
        r.setLaw("sky.seasons", false); XCTAssertFalse(r.snowy(i))
    }
    func testWhoeverIsColdGoesInOrToTheFire() throws {
        let (t, folk, _, _, _, _) = try hamletWithAHouse(), r = t.r, towns = r.part(TownsDomain.self); r.driven = []
        let house = try XCTUnwrap(r.structures.values.first { $0.kind == "house" }?.id), fire = try XCTUnwrap(r.structures.values.first { $0.kind == "fire" }?.middle)
        r.souls[folk[0]]!.home = house; r.souls[folk[1]]!.home = 0
        for id in folk { only("body.warm", id, r); r.souls[id]![.warmth] = 0.2 }
        var isIn = false, isWarm = false
        for _ in 0..<150 where !isIn || !isWarm { t.run(0.2); isIn = isIn || towns.inside[folk[0]]?.thing == house
            if r.souls[folk[1]]![.warmth] > 0.6, !isWarm { isWarm = true; XCTAssertTrue(towns.inside[folk[1]] != nil || r.place(folk[1]).map { simd_distance($0, fire) < 2.5 } == true) } }
        XCTAssertTrue(isIn); XCTAssertTrue(isWarm)
    }
    func testWhoeverGoesOffAtTheEndTakesALastWalk() throws {
        for isSpared in [false, true] {
            let (t, folk, child, village, _, _) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self), old = folk[0], other = folk[1]; r.driven = []
            r.souls[old]!.traits = ["shortcircuit"]; r.souls[old]!.lover = other; r.souls[other]!.lover = old; r.souls[child]!.father = old; r.souls[child]!.mother = other; r.renew(old)
            let was = r.souls[old]!.born; r.souls[old]!.born = r.years - 500
            only("body.lastwalk", old, r); for id in [other, child] { only("body.standback", id, r); r.people.heal(id, 1) }
            body.more[old]!.last = r.time + 25; t.run(18)
            let reach = body.fuse(r.souls[old]!, r), there = try XCTUnwrap(r.place(old)); XCTAssertEqual(reach, 3)
            XCTAssertEqual(r.souls[old]!.urge, "body.lastwalk")
            for id in [other, child] { XCTAssertGreaterThan(simd_distance(there, try XCTUnwrap(r.place(id))), reach) }
            for x in r.structures.values { XCTAssertGreaterThan(simd_distance(there, simd_clamp(there, x.low, x.high)), reach, x.kind) }
            XCTAssertEqual(r.souls[other]!.memories.filter { $0.what?.hasPrefix("Said goodbye to") == true }.count, 1)
            if isSpared {
                body.more[old]!.last = nil; r.souls[old]!.born = was; t.run(25)
                XCTAssertTrue(r.isAlive(old)); XCTAssertNotEqual(r.souls[old]!.urge, "body.lastwalk")
                let home = r.souls[old]!.home, back = home != 0 ? r.part(TownsDomain.self).door(home, r) : r.groups[village]!.middle
                XCTAssertLessThan(simd_distance(try XCTUnwrap(r.place(old)), back), 4, "home again")
            } else {
                let health = [other, child].map { r.people.being($0)?.health ?? 0 }; t.run(12); XCTAssertFalse(r.isAlive(old))
                for (id, h) in zip([other, child], health) { XCTAssertTrue(r.isAlive(id)); XCTAssertGreaterThan(r.people.being(id)?.health ?? 0, h - 0.05) }
            }
        }
    }
    func testBystandersStepBackWithTheirChildrenAndTheHealerStays() throws {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self), all = try people(t, [20, 20], [21, 20], [21.3, 20.6], [19, 20]), (old, parent, child, healer) = (all[0], all[1], all[2], all[3]); r.driven = []
        r.souls[child]!.isGrown = false; r.souls[child]!.born = r.years - 4; r.souls[child]!.father = old; r.souls[child]!.mother = parent
        r.souls[old]!.traits = ["shortcircuit"]; r.souls[old]!.lover = parent; r.souls[parent]!.lover = old; r.souls[old]!.friend = healer; for id in all { r.renew(id); only("body.standback", id, r) }
        r.souls[healer]!.urge = "body.nurse"; r.afflict(old, "brimming", for: 20); r.afflict(child, "asleep", for: 60)
        body.stepBack(from: old, r.souls[old]!, at: try XCTUnwrap(r.place(old)), body.fuse(r.souls[old]!, r), r)
        XCTAssertEqual(r.souls[healer]!.urge, "body.nurse"); XCTAssertFalse(r.has(status: "asleep", child), "nobody leaves a sleeping child there")
        XCTAssertEqual(r.souls[parent]!.urge, "body.standback"); XCTAssertEqual(r.souls[child]!.urge, "body.standback"); XCTAssertEqual(body.acts[parent]?.goal, body.acts[child]?.goal)
        t.run(6); for id in [parent, child] { XCTAssertGreaterThan(r.far(old, id), 3.5) }
    }
    func testOneDeathDoesNotSetOffTheWholeClan() throws {
        for custom in ["fizzblood", "starblood"] {
            let t = Trial(), r = t.r, all = try people(t, [20, 20], [21, 20], [22, 20], [20, 21], [20, 19]), kin = Array(all.prefix(4)), stranger = all[4]
            for id in all { r.join(id, .clan, 0) }
            let clan = r.found(.clan, "Fizz", by: kin[0]); for id in kin { r.join(id, .clan, clan) }; r.groups[clan]!.traits = [custom]; for id in all { r.renew(id); r.people.heal(id, 1) }
            r.harm(kin[0], 99_999, .hand); var blasts = 0
            for _ in 0..<90 { t.hamlet.walk(1 / 30); r.step(1.0 / 30); blasts += r.tidings.filter { $0.event == .blast }.count }
            XCTAssertEqual(blasts, 1, custom); XCTAssertFalse(r.isAlive(kin[0]))
            for id in kin.dropFirst() { XCTAssertTrue(r.isAlive(id), custom) }
            XCTAssertLessThan(r.isAlive(stranger) ? r.people.being(stranger)?.health ?? 0 : 0, 0.95, "others are hurt as before")
        }
    }
    func testAMakeSleepsThroughItsAgeAndNoOther() throws {
        for (age, sleeps) in [(Age.blackout, true), (Age.greatRain, false)] {
            let t = Trial(), r = t.r, id = try XCTUnwrap(people(t, [20, 20]).first), own = r.part(BodyDomain.self).newMake("human", by: id, at: [20, 20], r)
            r.join(id, .make, own); r.groups[own]!.traits = ["sleepsdark"]; r.setAge(age); t.run(1.2); r.driven = []; r.cure(id, "asleep"); only("body.hibernate", id, r)
            var isAsleep = false; for _ in 0..<30 where !isAsleep { t.run(0.2); isAsleep = r.has(status: "asleep", id) }
            XCTAssertEqual(isAsleep, sleeps, "\(age)"); XCTAssertEqual((r.tally["urge.body.hibernate"] ?? 0) > 0, sleeps, "\(age)")
        }
    }
    func testANewcomerGoesAlongWithWhoeverTalkedToIt() throws {
        let t = Trial(), r = t.r, all = try people(t, [20, 20], [23, 20]), new = all[0], host = all[1]; r.driven = []
        for id in all { r.souls[id]!.feelings = [:]; only("hand.tag", id, r) }
        r.afflict(new, "newcomer", for: 30); r.people.place(new, at: SIMD3(20, 20, 0)); r.people.place(host, at: SIMD3(23, 20, 0))
        r.tell(Tiding(.talked, new, by: host, at: [23, 20])); t.run(1.5); XCTAssertEqual(r.souls[new]!.urge, "hand.tag"); r.cure(new, "newcomer"); t.run(3)
        XCTAssertLessThan(simd_distance(r.place(new)!, r.place(host)!), 2.2)
        t.run(8); XCTAssertFalse(r.has(status: "follower", new)); XCTAssertNotEqual(r.souls[new]!.urge, "hand.tag")
    }
    func testAMakeIsHandedOnByFathersToo() throws {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self), all = try people(t, [20, 20], [21, 20])
        let hers = body.newMake("human", by: all[0], at: [20, 20], r), own = body.newMake("human", by: all[1], at: [21, 20], r); r.join(all[0], .make, hers); r.join(all[1], .make, own)
        let children = (0..<30).compactMap { _ in body.child(all[0], all[1], r) }, lines = Set(children.compactMap { r.souls[$0]?[.make] })
        XCTAssertTrue(lines.isSuperset(of: [hers, own]))
    }
    func testALostToothIsReplacedInGoldByWhoCanPay() throws {
        let (t, folk, _, village, _, _) = try hamletWithAHouse(), r = t.r, body = r.part(BodyDomain.self); r.driven = folk
        r.groups[village]!.goods[.gold] = 2
        for id in folk { body.more[id, default: .init()].isGapped = true }; r.souls[folk[0]]!.money = 30; r.souls[folk[1]]!.money = 0
        var isGolden = false; for _ in 0..<65 where !isGolden { t.run(1); for id in folk { r.souls[id]![.food] = 1 }; isGolden = r.has(folk[0], "goldtooth") }
        XCTAssertTrue(isGolden); XCTAssertFalse(r.has(folk[1], "goldtooth")); XCTAssertEqual(r.groups[village]!.goods[.gold], 1)
    }
    func testNeighboursDoNotSettleAQuarrelWithLightning() throws {
        let t = Trial(), r = t.r, gifts = r.part(GiftsDomain.self), all = try people(t, [20, 20], [23, 20]), a = all[0], b = all[1]
        // Their first second of life gives them a make and a temper by lot. These two are ordinary neighbours.
        t.run(1.5); for id in all { let make = r.souls[id]![.make]; if let traits = r.groups[make]?.traits { r.groups[make]!.traits = traits.filter { Lore.find(.make, $0)?.tags.contains(.cruel) != true } }; r.souls[id]!.traits = []; r.renew(id) }
        for id in all { XCTAssertFalse(r.has(id, tag: .cruel)) }
        r.souls[a]!.spells = ["lightning"]; r.renew(a)
        func brawl() { for _ in 0..<120 { r.cure(a, "spent"); r.souls[a]!.spark = 1; r.people.heal(a, 1); r.people.heal(b, 1); gifts.engage(a, b, r); t.run(0.5) } }
        brawl(); XCTAssertEqual(r.tally["spell.lightning"] ?? 0, 0)
        r.gain(a, "coldhearted"); XCTAssertTrue(r.has(a, tag: .cruel)); brawl(); XCTAssertGreaterThan(r.tally["spell.lightning"] ?? 0, 0, "the cruel do as they always did")
    }
    func testBlowsAloneMakeNoDeadlyHatred() throws {
        let t = Trial(), r = t.r, gifts = r.part(GiftsDomain.self), all = try people(t, [20, 20], [21, 20]), a = all[0], b = all[1]
        for _ in 0..<20 { r.feel(a, for: b, -0.12, isBlow: true) }
        XCTAssertEqual(r.souls[a]!.feelings[b] ?? 0, -1, accuracy: 0.001); XCTAssertTrue(gifts.isMild(a, b, r))
        gifts.settle(a, b, r); XCTAssertEqual(r.souls[a]!.feelings[b] ?? 0, 0, accuracy: 0.001)
        for _ in 0..<20 { r.feel(a, for: b, -0.12, isBlow: true) }; r.feel(a, for: b, -1)
        XCTAssertFalse(gifts.isMild(a, b, r), "a real wrong is another matter, however angry somebody was before")
    }
    func testWhoeverIsTooTiredToGetUpIsFed() throws {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self), all = try people(t, [22, 24], [24, 24]), a = all[0], b = all[1], village = try XCTUnwrap(r.part(TownsDomain.self).settle(nil, at: [22, 22], r))
        // Their first second deals them a temper and a make by lot. The greedy rightly feed only their own, and not every make eats grain: neither is asked here.
        for id in all { r.join(id, .village, village) }; t.run(1.5)
        for id in all { r.souls[id]!.traits = []; r.renew(id); for n in Need.allCases { r.souls[id]![n] = 1 } }; for g in [Good.grain, .meat, .fruit] { r.groups[village]!.goods[g] = 20 }; r.driven = []
        r.souls[a]![.food] = 0.1; r.souls[a]![.sleep] = 0.01; r.afflict(a, "asleep", for: 200)
        // The fire is two steps away, so the meal can be there within the second: every step is looked at, and until it comes nobody may have got up for it.
        var helper: BodyID?, wasCalled = false, steps = 0
        while helper == nil, steps < 40 * 30 {
            t.hamlet.walk(1 / 30); r.step(1.0 / 30); steps += 1
            if body.more[a]?.waitingFor == b { wasCalled = true }
            helper = r.tidings.first { $0.event == .gave && $0.who == a }?.other
            XCTAssertTrue(r.has(status: "asleep", a), "got up by itself after \(steps) steps"); if !r.has(status: "asleep", a) { break }
        }
        XCTAssertTrue(wasCalled, "nobody was called"); XCTAssertEqual(helper, b, "nobody came in \(steps) steps"); XCTAssertGreaterThan(r.souls[a]![.food], 0.3)
    }
    func testAnAccidentMakesNoEnemyButTheSecondShotDoes() throws {
        let t = Trial(), r = t.r, gifts = r.part(GiftsDomain.self), body = r.part(BodyDomain.self), all = try people(t, [20, 20], [24, 20]), a = all[0], b = all[1]
        func shot() { r.people.heal(b, 1); r.stray(b, by: a, camp: 0, at: SIMD3(24, 20, 0)); r.harm(b, 5, .bullet, by: a); t.run(0.1) }
        shot(); XCTAssertNil(gifts.fights[a]); XCTAssertNil(gifts.fights[b]); XCTAssertNil(body.more[b]?.foe)
        XCTAssertLessThan(r.souls[b]!.feelings[a] ?? 0, 0); XCTAssertGreaterThan(r.souls[a]!.feelings[b] ?? 0, 0)
        // Some shots miss.
        for _ in 0..<20 where gifts.fights[b] == nil { shot() }
        XCTAssertEqual(gifts.fights[b]?.foe, a, "twice within a year is no accident")
    }
    func testABowStaysOnTheShoulderInAQuarrel() throws {
        let t = Trial(), r = t.r, gifts = r.part(GiftsDomain.self), all = try people(t, [20, 20], [22, 20]), a = all[0], b = all[1]
        func carried() -> Shot? { _ = r.stats(a); return t.hamlet.bodies[Int(a.index)].tuning.shot }
        r.part(HandDomain.self).equip(a, "bow", "", r); r.renew(a); XCTAssertEqual(carried(), .arrow)
        gifts.engage(a, b, r); XCTAssertEqual(gifts.pursue("gifts.fight", a, r), .going); XCTAssertNil(carried())
        for _ in 0..<2 { r.feel(a, for: b, -1) }; XCTAssertFalse(gifts.isQuarrel(a, b, r))
        XCTAssertEqual(gifts.pursue("gifts.fight", a, r), .going); XCTAssertEqual(carried(), .arrow, "an enemy is another matter")
    }
    func testAnElfMayHaveMoreThanTwoChildrenButFewerThanAHuman() throws {
        let t = Trial(), r = t.r, human = try people(t, [20, 20])[0], elf = try XCTUnwrap(r.create("elf", at: [24, 20]) { $0.traits = [] })
        r.join(elf, .make, 0); r.souls[elf]!.traits = []; r.renew(elf)
        XCTAssertGreaterThan(BodyDomain.most(elf, r), 2); XCTAssertLessThan(BodyDomain.most(elf, r), BodyDomain.most(human, r))
    }
    func testAQuarrelEndsWhenOneHasHadEnough() throws {
        let t = Trial(), r = t.r, gifts = r.part(GiftsDomain.self), all = try people(t, [20, 20], [21, 20]), a = all[0], b = all[1]
        gifts.engage(a, b, r); XCTAssertEqual(gifts.pursue("gifts.fight", a, r), .going)
        r.people.hurt(b, 0.6, push: .zero, cause: .claw)
        XCTAssertEqual(gifts.pursue("gifts.fight", a, r), .done); XCTAssertFalse(r.has(status: "fighting", a)); XCTAssertNil(gifts.fights[a])
    }
    func testASecondQuakeDoesNotDigTheSameTrenchesDeeper() {
        let t = Trial(side: 48), r = t.r, ruin = r.part(RuinDomain.self); r.setLaw("ruin.natural", false)
        func quake() -> [Int] { let was = r.land.tiles.map { Int($0.rise) }; ruin.rite("quake", [24.5, 24.5], r); t.run(8); return zip(r.land.tiles, was).map { Int($0.rise) - $1 } }
        let first = quake(), second = quake()
        XCTAssertGreaterThan(zip(first, second).filter { $0 * $1 < 0 }.count, 5)
    }
    func testAWishThatCannotBeginLeavesTheOldOneAlone() throws {
        let t = Trial(), a = try people(t, [9, 9])[0], body = t.r.part(BodyDomain.self)
        for _ in 0..<3 { XCTAssertEqual(body.pursue("body.mourn", a, t.r), .going); t.run(1.0 / 3) }
        let since = try XCTUnwrap(body.acts[a]?.since); XCTAssertGreaterThan(since, 0)
        XCTAssertEqual(body.pursue("body.mate", a, t.r), .failed, "there is nobody to be with")
        XCTAssertEqual(body.acts[a]?.urge, "body.mourn"); XCTAssertEqual(body.acts[a]?.since, since)
    }
    func testSomethingHalfDoneIsPickedUpAgain() throws {
        let t = Trial(), a = try people(t, [9, 9])[0], body = t.r.part(BodyDomain.self)
        for _ in 0..<9 { XCTAssertEqual(body.pursue("body.mourn", a, t.r), .going); t.run(1.0 / 3) }
        XCTAssertEqual(body.pursue("body.stand", a, t.r), .going); t.run(5)
        XCTAssertEqual(body.pursue("body.mourn", a, t.r), .going)
        let act = try XCTUnwrap(body.acts[a]); XCTAssertEqual(act.stage, 1, "it does not start to cry all over again")
        XCTAssertGreaterThan(t.r.time - act.since, 2); XCTAssertLessThan(t.r.time - act.since, 4, "the time away does not count")
    }
    func testTheOldAreSlowerAndTeachTheYoung() throws {
        let t = Trial(), all = try people(t, [9, 9], [10, 9]), (a, c) = (all[0], all[1]), r = t.r
        let pace = r.stats(a)[.pace]; XCTAssertFalse(r.has(a, tag: .elder))
        r.souls[a]!.born = r.years - Double(r.stats(a)[.lifespan]) * 0.95; r.setLaw("body.age", false); r.souls[a]!.skills = [0, 0, 6, 0]; r.renew(a)
        r.souls[c]!.isGrown = false; r.souls[c]!.born = r.years - 1; r.souls[c]!.skills = [0, 0, 0, 0]; r.renew(c)
        XCTAssertTrue(r.has(a, tag: .elder)); XCTAssertLessThan(r.stats(a)[.pace], pace)
        // The hand lets go of the child: whoever is held fast has no ears for a story.
        r.driven = [a]; pursue("body.tell", a, t); XCTAssertGreaterThan(r.souls[c]!.skills[2], 0)
    }
    func testWhoeverIsVisitedPutsWorkDownForIt() throws {
        let t = Trial(), all = try people(t, [9, 9], [10, 9]), (a, b) = (all[0], all[1]), r = t.r, body = r.part(BodyDomain.self)
        r.souls[a]![.company] = 0.2; r.driven = [a]; r.souls[b]!.urge = "body.stroll"; r.people.order(b, .go(SIMD3(20, 20, 0), run: false))
        XCTAssertEqual(body.pursue("body.chat", a, r), .going); XCTAssertEqual(r.souls[b]!.urge, "body.chat"); let spot = try XCTUnwrap(r.place(b))
        t.run(1); XCTAssertEqual(body.pursue("body.chat", a, r), .going); XCTAssertEqual(r.souls[b]!.urge, "body.chat"); XCTAssertLessThan(simd_distance(try XCTUnwrap(r.place(b)), spot), 0.5)
        pursue("body.chat", a, t); XCTAssertNil(body.acts[a]); t.run(1); XCTAssertNotEqual(body.acts[b]?.isGuest, true, "the talk is over"); XCTAssertGreaterThan(r.souls[a]![.company], 0.5)
    }
    func testTheBraveKeepTheirHandsOffAFire() throws {
        let t = Trial(), a = try people(t, [9, 9])[0], r = t.r, body = r.part(BodyDomain.self)
        r.souls[a]!.traits = ["brave"]; r.renew(a)
        let fire = try XCTUnwrap(r.create("fireElemental", at: [13, 9])), wolf = try XCTUnwrap(r.create("wolf", at: [9, 13]))
        XCTAssertTrue(body.dares(a, wolf, r)); XCTAssertFalse(body.dares(a, fire, r))
    }
    func testAYearOfFoodCountsForAChildNotTheLastMeal() throws {
        let t = Trial(), a = try people(t, [9, 9])[0], r = t.r, body = r.part(BodyDomain.self)
        r.souls[a]![.food] = 0.4; r.souls[a]!.nutrition = 0.5; XCTAssertTrue(body.mayBear(a, r), "a camp that lives on berries")
        r.souls[a]![.food] = 1; r.souls[a]!.nutrition = 0.2; XCTAssertFalse(body.mayBear(a, r), "one good supper after a famine")
        r.souls[a]![.food] = 0.2; r.souls[a]!.nutrition = 0.8; XCTAssertFalse(body.mayBear(a, r), "hungry this minute")
    }
    func testAnEmptyCradleLeavesRoom() throws {
        let t = Trial(), a = try people(t, [9, 9])[0], r = t.r, body = r.part(BodyDomain.self)
        let c = try XCTUnwrap(r.create("human", at: [11, 9]) { $0.mother = a; $0.isGrown = false; $0.born = r.years }); t.run(1.2)
        r.souls[a]!.children = BodyDomain.most(a, r); XCTAssertFalse(body.mayBear(a, r)); XCTAssertTrue(r.isAlive(c))
        r.harm(c, 1e6, .age); t.run(0.1); XCTAssertEqual(body.more[a]?.buried, 1); r.souls[a]!.children = BodyDomain.most(a, r); XCTAssertTrue(body.mayBear(a, r))
    }
    func testTwoCampsWithoutBedsDoNotKeepACoupleApart() throws {
        let t = Trial(), all = try people(t, [9, 9], [10, 9]), (a, b) = (all[0], all[1]), r = t.r, body = r.part(BodyDomain.self)
        for (id, sex) in [(a, Sex.female), (b, .male)] { r.souls[id]!.sex = sex; body.more[id, default: .init()].preference = 1; r.join(id, .village, r.found(.village, "Camp") { $0.middle = [9, 9] }) }
        r.souls[a]!.feelings[b] = 0.9; r.souls[b]!.feelings[a] = 0.9; XCTAssertNotEqual(r.souls[a]![.village], r.souls[b]![.village])
        r.driven = [a]; pursue("body.court", a, t)
        XCTAssertEqual(r.souls[a]!.lover, b); XCTAssertEqual(r.souls[a]![.village], r.souls[b]![.village])
    }
    func testAChildhoodShowsInTheGrownUp() throws {
        let t = Trial(), all = try people(t, [9, 9], [20, 20]), r = t.r, body = r.part(BodyDomain.self)
        for id in all { r.souls[id]!.isGrown = false; body.more[id]!.past = nil }
        body.more[all[0]]!.past = BodyDomain.Past(hungry: 60)
        for id in all { body.growUp(id, r) }
        let trait = try XCTUnwrap(r.souls[all[0]]!.traits.first); XCTAssertTrue(["secondhelpings", "greedy", "generous"].contains(trait))
        XCTAssertEqual(r.traitReason(all[0], trait), "Went hungry as a child")
        XCTAssertEqual(r.souls[all[1]]!.traits, [], "nothing happened to this one")
    }
    func testYearsAtATradeMakeAMaster() throws {
        let t = Trial(), a = try people(t, [9, 9])[0], r = t.r, before = r.knack(a, "smith")
        XCTAssertNil(r.calling(a)); for _ in 0..<84 { r.practise(a, "smith", 1.0 / 12) }
        XCTAssertGreaterThan(r.knack(a, "smith"), before + 0.2); XCTAssertEqual(r.calling(a), "smith")
        XCTAssertTrue(r.souls[a]!.memories.contains { $0.what?.hasPrefix("Worked for years as a") == true })
        XCTAssertNotNil(r.traitReason(a, "strong"))
    }
    func testTheFedAndSafeMendAndTheBleedingDoNot() throws {
        let t = Trial(), all = try people(t, [9, 9], [25, 25]), r = t.r
        for id in all { r.harm(id, r.stats(id)[.health] * 0.3, .hand) }; t.run(1); r.cure(all[0], "bleeding"); r.afflict(all[1], "bleeding", for: 60)
        func health(_ id: BodyID) -> Float { r.people.being(id)?.health ?? 0 }
        let was = all.map(health); for _ in 0..<10 { for id in all { for n in [Need.food, .safety, .warmth, .sleep] { r.souls[id]![n] = 1 } }; t.run(1) }
        XCTAssertLessThan(was[0], 1); XCTAssertGreaterThan(health(all[0]), was[0]); XCTAssertLessThanOrEqual(health(all[1]), was[1])
    }
    func testACloseCallIsNotForgotten() throws {
        let t = Trial(), all = try people(t, [9, 9], [10, 9]), (a, b) = (all[0], all[1]), r = t.r
        plain(all, t)
        for _ in 0..<40 where (r.people.being(a)?.health ?? 0) >= 0.25 { r.harm(a, r.stats(a)[.health] * 0.08, .claw, by: b); t.run(0.1) }
        XCTAssertTrue(r.isAlive(a)); let m = try XCTUnwrap(r.souls[a]!.memories.first { $0.what == "Nearly died here" }); XCTAssertEqual(m.other, b); XCTAssertNotNil(m.at)
    }
    func testMournersGoToTheGrave() throws {
        let t = Trial(), all = try people(t, [9, 9], [10, 9]), (a, b) = (all[0], all[1]), r = t.r, body = r.part(BodyDomain.self)
        body.pair(a, b, r); r.harm(b, 1e6, .age); t.run(0.2)
        XCTAssertTrue(r.has(status: "mourning", a)); XCTAssertTrue(r.souls[a]!.memories.contains { $0.what?.hasPrefix("Lost the one it loved") == true })
        r.tell(Tiding(.buried, b, at: [20, 20])); t.run(0.2); XCTAssertEqual(body.more[a]?.grave, SIMD2(20, 20))
        r.cure(a, "asleep"); XCTAssertEqual(body.pursue("body.mourn", a, r), .going); XCTAssertEqual(body.acts[a]?.goal, SIMD2(20, 20))
    }
    func testWhoStartsOverIsNobodysHusband() throws {
        let t = Trial(), all = try people(t, [9, 9], [10, 9]), (a, b) = (all[0], all[1]), r = t.r, body = r.part(BodyDomain.self)
        let c = try XCTUnwrap(r.create("human", at: [14, 14])); t.run(2.2); let make = r.souls[c]![.make]; XCTAssertNotEqual(make, 0)
        r.groups[make]!.traits = ["rebornself"]; r.join(a, .make, make); body.pair(a, b, r); body.practise(a, "smith", 2, r)
        body.expire(a, r)
        XCTAssertTrue(r.isAlive(a)); XCTAssertFalse(r.souls[a]!.isGrown); XCTAssertNil(r.souls[a]!.lover); XCTAssertNil(r.souls[b]!.lover); XCTAssertEqual(r.practice(a, "smith"), 2, "the hands remember")
    }
    func testWhoBuiltIsGladOfIt() throws {
        let t = Trial(), a = try XCTUnwrap(t.r.create("human", at: [9, 9])), r = t.r; r.driven = [a]; t.run(2.2)
        let make = r.souls[a]![.make]; XCTAssertNotEqual(make, 0); r.groups[make]!.traits = ["quickbuilders"]; r.renew(a)
        r.tell(Tiding(.built, a, at: [9, 9])); t.run(0.2); XCTAssertTrue(r.souls[a]!.thoughts.contains { $0.text == "Done. What is next?" })
    }
    func testAnOldOpinionFades() throws {
        let t = Trial(), all = try people(t, [9, 9], [50, 50]), (a, b) = (all[0], all[1]), r = t.r
        r.setLaw("body.hunger", false); r.souls[a]!.feelings = [b: 0.5]; t.run(Realm.year + 2)
        let now = try XCTUnwrap(r.souls[a]?.feelings[b]); XCTAssertLessThan(now, 0.5); XCTAssertGreaterThan(now, 0.35)
    }
}

final class BodyTests: XCTestCase {
    /// A meadow with bushes in fruit. TEST DATA.
    private func garden(_ side: Int = 40, seed: UInt64 = 1) -> Trial { let t = Trial(side: side, seed: seed); fruit(t); return t }
    private func fruit(_ t: Trial) { for i in stride(from: 0, to: t.r.land.tiles.count, by: 7) { t.r.land.edit(i) { $0.growth = .bush; $0.stage = 200 } } }
    private func watch(_ t: Trial, _ seconds: Double) -> [Tiding] { var all: [Tiding] = []; for _ in 0..<Int(seconds * 30) { t.hamlet.walk(1 / 30); t.r.step(1.0 / 30); all += t.r.tidings }; return all }
    private func living(_ t: Trial) -> [BodyID] { t.r.souls.keys.filter(t.r.isAlive) }

    func testEveryTraitKnowsItsOpposite() { for k in [Entry.Kind.trait, .make] { for e in Lore.all(k) { for o in e.against { XCTAssertNotNil(Lore.find(k, o), "\(e.id) is against \(o)"); XCTAssertTrue(Lore.find(k, o)?.against.contains(e.id) ?? false, "\(o) does not know it is against \(e.id)") } } } }
    func testGenesAreRealNumbers() { let t = garden(), a = t.r.create("human", at: [9, 9])!; t.run(2.2); let g = t.r.souls[a]![.make], c = t.r.groups[g]!.make!.genes; XCTAssertFalse(c.isEmpty)
        // Some cell and gene must change what somebody is worth.
        let was = Stat.allCases.map { t.r.stats(a)[$0] }; var changed = 0; for i in c.indices where !c[i].isEmpty && c[i] != BodyGenes.bead { for x in BodyGenes.choices.prefix(4) where x != c[i] { XCTAssertNil(t.r.setGene(g, i, x)); if Stat.allCases.map({ t.r.stats(a)[$0] }) != was { changed += 1 } }; t.r.setGene(g, i, c[i]) }
        XCTAssertGreaterThan(changed, 5); for (x, k) in zip(was, Stat.allCases) { XCTAssertEqual(x, t.r.stats(a)[k], accuracy: 0.01) }
        // Matching edges make a gene stronger: the same genes in another order are worth something else.
        let sum = { (c: [String]) in BodyGenes.sum(c, 1).all }, some = Array(BodyGenes.choices.prefix(12)); var d = Dice(seed: 5); let worths = Set((0..<200).map { _ in "\(sum(BodyGenes.reshuffled(some, 12, &d)))" }); XCTAssertGreaterThan(worths.count, 20); XCTAssertNotNil(t.r.geneBoard(g)) }
    func testRemarriageWaitsForMourningAndExcludesCloseKin() throws {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self)
        let mother = try XCTUnwrap(r.create("human", at: [14, 14]))
        let father = try XCTUnwrap(r.create("human", at: [14, 15]))
        let child = try XCTUnwrap(r.create("human", at: [15, 14]) { $0.mother = mother; $0.father = father })
        let grandchild = try XCTUnwrap(r.create("human", at: [15, 15]) { $0.father = child })
        let sibling = try XCTUnwrap(r.create("human", at: [15, 16]) { $0.father = mother })
        XCTAssertNotNil(r.fallInLove(mother, grandchild)); XCTAssertNotNil(r.fallInLove(child, sibling))
        XCTAssertNotNil(r.fallInLove(sibling, grandchild)); XCTAssertNil(r.fallInLove(mother, father))
        t.run(1); r.harm(father, 99999, .age); t.run(1)
        XCTAssertNil(r.souls[mother]?.lover); XCTAssertTrue(r.has(status: "mourning", mother))
        XCTAssertEqual(body.pursue("body.court", mother, r), .failed)
    }
    func testInheritedResistanceTracksBothParents() throws {
        let t = garden(), r = t.r, body = r.part(BodyDomain.self)
        let a = try XCTUnwrap(r.create("human", at: [8, 8]) { $0.immunityGene = 0.2 })
        let b = try XCTUnwrap(r.create("human", at: [9, 8]) { $0.immunityGene = 0.9 })
        t.run(0.1)
        var siblings = Set<Float>()
        for _ in 0..<8 {
            let child = try XCTUnwrap(body.child(a, b, r)), gene = r.immunityGene(child)
            XCTAssertEqual(gene, 0.55, accuracy: 0.051); siblings.insert(gene)
            XCTAssertTrue(r.immunity(child).reasons.contains { $0.0 == "Still growing" && $0.1 < 0 })
        }
        XCTAssertGreaterThan(siblings.count, 1)
    }
    func testFanFeverInFedAndStarvingVillages() throws {
        func outbreak(_ food: Float) throws -> (health: Float, duration: Double) {
            let t = Trial(seed: 73), r = t.r, illness = try XCTUnwrap(Illnesses.byStatus["sick"])
            for law in Realm.lawBook { r.setLaw(law.id, ["gifts.illness", "hand.run.gifts"].contains(law.id)) }
            let village = r.found(.village, "Mill") { $0.middle = [20, 20] }
            var folk: [BodyID] = [], duration = 0.0
            for i in 0..<12 {
                let p: SIMD2<Float> = [20 + Float(i % 4), 20 + Float(i / 4)]
                let id = try XCTUnwrap(r.create("human", at: p) { $0.born = -25; $0.isGrown = true; $0.nutrition = food; $0[.food] = food })
                r.join(id, .village, village); folk.append(id)
                XCTAssertTrue(r.part(GiftsDomain.self).infect(id, illness, r))
                duration += try XCTUnwrap(r.souls[id]?.statuses[illness.status]) - r.time
            }
            t.run(15)
            let health = folk.reduce(Float(0)) { $0 + (r.people.being($1)?.health ?? 0) }
            t.run(110)
            for id in folk where r.isAlive(id) {
                XCTAssertTrue(r.has(id, illness.immunity)); XCTAssertFalse(r.part(GiftsDomain.self).infect(id, illness, r))
            }
            return (health, duration)
        }
        let full = try outbreak(0.95), hungry = try outbreak(0.03)
        XCTAssertLessThan(full.duration, hungry.duration); XCTAssertGreaterThan(full.health, hungry.health)
    }
    func testABurningPersonRollsOnDryGround() throws {
        let t = Trial(), r = t.r, id = try XCTUnwrap(r.create("human", at: [15, 15]))
        r.afflict(id, "burning", for: 30); t.run(3)
        XCTAssertTrue(r.isAlive(id)); XCTAssertFalse(r.has(status: "burning", id)); XCTAssertFalse(r.has(status: "wet", id))
    }

    func testChildrenResembleTheirParents() { let t = garden(), a = t.r.create("human", at: [9, 9]) { $0.sex = .female; $0.traits = ["strong"] }!, b = t.r.create("human", at: [10, 9]) { $0.sex = .male; $0.traits = ["strong"] }!; let body = t.r.part(BodyDomain.self); t.run(0.1); let e = Lore.find(.trait, "strong")!; XCTAssertGreaterThan(e.inherited, 0)
        var n = 0, strays = 0; for _ in 0..<60 { let c = body.child(a, b, t.r)!; let s = t.r.souls[c]!; if s.traits.contains("strong") { n += 1 }; XCTAssertEqual(s.mother, a); XCTAssertEqual(s.father, b); XCTAssertEqual(s.generation, 1); XCTAssertFalse(s.isGrown); let look = t.r.people.being(c)!.look; if look != t.r.people.being(a)!.look, look != t.r.people.being(b)!.look { strays += 1 } }
        XCTAssertGreaterThan(Float(n) / 60, min(0.9, e.inherited)); XCTAssertEqual(strays, 0) }
    func testHungryChildGetsARealRationFromTheVillage() throws {
        let t = Trial(), r = t.r
        let parent = try XCTUnwrap(r.create("human", at: [16, 16]))
        let child = try XCTUnwrap(r.create("human", at: [17, 16]) { $0.mother = parent; $0.isGrown = false })
        let v = r.found(.village, "Home") { $0.middle = [20, 16]; $0.goods = [.bread: 1] }
        for id in [child, parent] { r.join(id, .village, v) }
        r.souls[child]?[.food] = 0.1; r.afflict(child, "asleep", for: 20)
        let events = watch(t, 15)
        XCTAssertTrue(events.contains { $0.event == .gave && $0.who == child && $0.other == parent })
        XCTAssertEqual(r.groups[v]?.goods[.bread] ?? 0, 0); XCTAssertGreaterThan(r.souls[child]?[.food] ?? 0, 0.3)
    }
    func testAFullStomachDoesNotTurnAColdIntoPoison() throws {
        let t = Trial(), r = t.r, id = try XCTUnwrap(r.create("human", at: [10, 10]))
        r.afflict(id, "justfed", for: 15)
        for _ in 0..<60 { r.harm(id, 0.1, .sickness) }
        t.run(1); XCTAssertFalse(r.has(status: "poisoned", id))
    }
    func testHungerDrivesEating() { let t = garden(), a = t.r.create("human", at: [9, 9]) { $0.needs[Need.food.rawValue] = 0.3 }!; let all = watch(t, 20); XCTAssertGreaterThan(t.r.souls[a]![.food], 0.4); XCTAssertTrue(all.contains { $0.event == .ate && $0.who == a })
        // Without anything to eat, it ends.
        func barren() -> Trial { let t = Trial(); for law in ["gore.risen", "towns.found", "land.seeds", "sky.weather", "life.arrivals", "ruin.natural", "ruin.other"] { t.r.setLaw(law, false) }; return t }
        let u = barren(), b = u.r.create("human", at: [9, 9]) { $0.needs[Need.food.rawValue] = 0.05 }!; let events = watch(u, 110); XCTAssertFalse(u.r.isAlive(b)); XCTAssertEqual(events.first { $0.event == .died && $0.who == b }?.cause, .hunger)
        let v = barren(); v.r.laws["body.hunger"] = false; let c = v.r.create("human", at: [9, 9]) { $0.needs[Need.food.rawValue] = 0.05 }!; v.run(110); XCTAssertTrue(v.r.isAlive(c)) }
    func testAGrudgeLeadsToAFight() throws {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self)
        let a = try XCTUnwrap(r.create("human", at: [9, 9])), b = try XCTUnwrap(r.create("human", at: [9.5, 9]))
        // Hold both at the confrontation. Other urges (a nap, a spell, a
        // second combat controller) must not decide a test of the quarrel.
        r.driven = [a, b]; r.setLaw("towns.found", false); t.run(1)
        for id in [a, b] { r.souls[id]?.traits = []; r.souls[id]?.isGrown = true; r.cure(id, "asleep"); r.renew(id) }
        r.souls[a]?.mood = -0.4; r.souls[a]?.feelings[b] = -0.8; r.afflict(a, "angry", for: 30)
        var all: [Tiding] = []
        for _ in 0..<90 {
            let step = body.pursue("body.fight", a, r)
            all += watch(t, 1.0 / 3)
            if step != .going { break }
        }
        XCTAssertTrue(all.contains { [.hurt, .died].contains($0.event) && $0.who == b && $0.other == a }); XCTAssertTrue(t.r.isAlive(b), "a quarrel is not a murder") }
    func testACoupleHasAChild() { let t = garden(), a = t.r.create("human", at: [9, 9]) { $0.sex = .female }!, b = t.r.create("human", at: [10, 9]) { $0.sex = .male }!; t.r.setLaw("towns.found", false); t.run(1); for x in [a, b] { t.r.souls[x]!.traits = []; t.r.renew(x) }; t.r.fallInLove(a, b); XCTAssertEqual(t.r.souls[a]!.lover, b)
        var time = 0.0; while t.r.souls[a]?.children == 0, time < 300 { t.run(10); time += 10 }; XCTAssertGreaterThanOrEqual(living(t).count, 3, "\(t.r.souls[a]!) \(t.r.souls[b]!)"); let c = t.r.souls.first { $0.value.mother == a }; XCTAssertEqual(c?.value.father, b); XCTAssertEqual(t.r.souls[a]!.children, 1)
        t.run(120); XCTAssertTrue(t.r.souls.values.contains { $0.mother == a && ($0.isGrown || t.r.years - $0.born > 1) }) }
    func testLayersLayAndEggsHatch() { let t = garden(), a = t.r.create("hen", at: [9, 9]) { $0.sex = .female }!, b = t.r.create("hen", at: [10, 9]) { $0.sex = .male }!; let body = t.r.part(BodyDomain.self); t.r.setLaw("life.births", false); t.run(1.5); for x in [a, b] { t.r.souls[x]!.traits = []; t.r.renew(x) }; t.r.souls[a]![.food] = 1; XCTAssertTrue(t.r.isMade(a, "lays")); let eggs = body.bear(a, b, t.r); XCTAssertFalse(eggs.isEmpty); XCTAssertTrue(eggs.allSatisfy { t.r.souls[$0]!.isEgg }); XCTAssertFalse(body.mayBear(a, t.r))
        t.run(75); XCTAssertTrue(eggs.contains { t.r.souls[$0]?.isEgg == false }) }
    func testTheAloneHaveTheirWays() { for way in ["spores", "budding", "division", "alone", "rooting"] { let t = garden(), a = t.r.create("human", at: [9, 9])!; let body = t.r.part(BodyDomain.self); t.run(1.5); t.r.souls[a]!.traits = []; let g = t.r.souls[a]![.make]; for x in ["pairs", "carries"] { t.r.setTrait(g, x, false) }; t.r.setTrait(g, way, true); t.run(1.2); t.r.souls[a]![.food] = 1; XCTAssertTrue(body.mayBear(a, t.r), way); body.bear(a, nil, t.r); t.run(45); XCTAssertGreaterThan(living(t).count, 1, way) } }
    func testLifeEndsOfAge() { let t = garden(), a = t.r.create("human", at: [9, 9])!; t.run(1.5); t.r.souls[a]!.traits = []; t.r.renew(a); t.r.setLaw("body.hunger", false); t.r.setLaw("gore.risen", false); t.r.setLaw("body.age", false)
        // Even extreme age is safe with the law off. Switching it on must kill
        // by age, not rely on winning a random draw in a two-year window.
        t.r.souls[a]!.born = t.r.years - Double(t.r.stats(a)[.lifespan]) * 40; t.run(2); XCTAssertTrue(t.r.isAlive(a))
        t.r.setLaw("body.age", true); let events = watch(t, 2); XCTAssertFalse(t.r.isAlive(a)); XCTAssertEqual(events.first { $0.event == .died && $0.who == a }?.cause, .age) }
    func testTheMindPagesAnswer() { let t = garden(), a = t.r.create("human", at: [9, 9])!; t.run(3); XCTAssertEqual(t.r.mindBoard(a).count, 3); t.r.hush(a, "body.stroll", true); XCTAssertTrue(t.r.souls[a]!.hushed.contains("body.stroll")); XCTAssertNotNil(t.r.clone(a)); XCTAssertFalse(t.r.traitChoices.isEmpty); XCTAssertFalse(t.r.makeTraits(t.r.souls[a]![.make]).isEmpty) }

    /// The long run: neither the end of everybody nor everybody everywhere, and never two opposites in one head.
    func testAHundredYears() throws {
        var continued = 0
        for seed in UInt64(1)...8 { if try meadow(seed) { continued += 1 } }
        XCTAssertGreaterThan(continued, 4, "Most peaceful meadows should have living descendants after a century")
    }
    private func meadow(_ seed: UInt64) throws -> Bool {
        let t = Trial(side: 48, seed: seed)
        // A bush feeds a passer-by but is not harvestable by gatherers. The
        // village needs an orchard, timber for houses and stone for a mill.
        func harvest() {
            for i in stride(from: 0, to: t.r.land.tiles.count, by: 7) {
                let tile = t.r.land[i]
                guard !tile.isBuilt, tile.cover == .none, tile.growth == .bush || tile.growth == .none || tile.growth == .fruit else { continue }
                t.r.land.edit(i) { $0.growth = .fruit; $0.stage = 200 }
            }
        }
        harvest()
        for i in t.r.land.tiles.indices where t.r.land[i].growth == .none {
            let h = Dice.hash(UInt64(i), 3) % 100
            if h < 12 { t.r.land.edit(i) { $0.growth = h < 10 ? .tree : .stone; $0.stage = 200 } }
        }
        // Control for the haunted valleys: a peaceful meadow, no imported people,
        // monsters or disasters. Survival has to come from the founders’ children.
        t.r.ages.isHeld = true
        for law in ["ruin.natural", "ruin.other", "life.giants", "sky.weather", "horror.visitors", "gore.risen", "towns.migrants", "states.diplomacy", "states.armies", "states.rebellions", "life.arrivals", "life.uplift"] { t.r.setLaw(law, false) }
        let village = try XCTUnwrap(t.r.part(TownsDomain.self).settle(nil, at: [22, 22], t.r))
        for k in 0..<24 {
            let id = try XCTUnwrap(t.r.create("human", at: [Float(16 + k % 6 * 2), Float(16 + k / 6 * 2)]))
            t.r.join(id, .village, village)
        }; var line: [Int] = [], why: [String: Int] = [:]
        var hazards = HumanHazards()
        for y in 0..<100 {
            for step in 1...600 {
                t.hamlet.walk(0.1); t.r.step(0.1); hazards.events(t.r)
                if step % 50 == 0 { hazards.sample(t.r) }
                for e in t.r.tidings {
                    switch e.event {
                    case .burnt:
                        if let by = e.other { why["lit by " + (t.r.souls[by]?.species ?? "unknown"), default: 0] += 1 }
                        else if case .structure? = e.subject { why["roof fires", default: 0] += 1 }
                        else { why["ground fires", default: 0] += 1 }
                    case .died:
                        if let id = e.who, let victim = t.r.souls[id], victim.species == "human" {
                            let cause = e.cause.map { "\($0)" } ?? "unknown"
                            let by = e.other.flatMap { t.r.souls[$0]?.species }
                            why[cause + (by.map { "/" + $0 } ?? ""), default: 0] += 1
                        }
                    case .born: if let id = e.who, let s = t.r.souls[id], s.species == "human", s.mother != nil { why["births", default: 0] += 1 }
                    case .built, .ruined, .harvested: why["\(e.event) " + e.word, default: 0] += 1
                    case .battle: why["battle", default: 0] += 1
                    default: break
                    }
                }
            }
            harvest(); line.append(living(t).filter { t.r.souls[$0]?.species == "human" }.count)
            if line.last! == 0 || line.last! > 1500 { break }
            if y % 10 == 9 { for id in living(t) { let s = t.r.souls[id]!; for x in s.traits { let e = Lore.find(.trait, x); XCTAssertTrue(e.map { $0.against.allSatisfy { o in !s.traits.contains(o) } } ?? true, "\(x) in \(s.traits)") } }; for g in t.r.groups.values where g.kind == .make { for x in g.traits { XCTAssertTrue(Lore.find(.make, x).map { $0.against.allSatisfy { o in !g.traits.contains(o) } } ?? true, "\(x) in \(g.traits)") } } } }
        let result = why.keys.sorted().map { "\($0)=\(why[$0]!)" }.joined(separator: " ")
        print("CENTURY seed=\(seed) years=\(line.count) people=\(line.last ?? 0) peak=\(line.max() ?? 0) \(result)")
        hazards.report("garden-\(seed)"); hazards.checkDeaths()
        XCTAssertEqual(why["battle", default: 0], 0, "An army reached the peaceful control")
        let limit = try XCTUnwrap(Lore.species["human"]?.limit)
        XCTAssertLessThanOrEqual(line.max() ?? 0, limit, "seed \(seed)")
        return line.count == 100 && living(t).contains { t.r.souls[$0]?.species == "human" && (t.r.souls[$0]?.generation ?? 0) > 2 }
    }
    func testMyEntriesAreNotAlone() { let mine = Set(BodyDomain.entries.map(\.key)), l = Lore.loners(); for x in l where mine.contains(String(x.split(separator: ":")[0])) || mine.contains(x.components(separatedBy: ": ")[0]) { print("LONER-BODY", x) } }
}

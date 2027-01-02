import VoxelEngine
import WorldSim
import XCTest
import simd
@testable import GodWorld

final class LifeTests: XCTestCase {
    func testFiftyYearsInTheWild() {
        for seed: UInt64 in [1, 3] {
            var plan = WorldPlan(); plan.side = 128; plan.seed = seed; plan.switches["peoples"] = false
            let hamlet = Hamlet(side: Float(plan.side))
            let r = Realm(land: Land(origin: .zero, width: plan.side, depth: plan.side), people: hamlet, plan: plan)
            r.setLaw("sky.thoughts", false)
            r.begin()
            var peak: [String: Int] = [:], alive: [String: Int] = [:]
            func census() {
                alive.removeAll(keepingCapacity: true)
                for (id, soul) in r.souls where r.isAlive(id) { alive[soul.species, default: 0] += 1 }
                for (kind, count) in alive { peak[kind] = max(count, peak[kind] ?? 0) }
            }
            census()
            XCTAssertFalse(alive.keys.contains { Lore.species[$0]?.isSapient == true })
            let founders = Creature.animals.filter { alive[$0.s.id] != nil }
            XCTAssertTrue(founders.contains { $0.s.diet.contains(.meat) })
            XCTAssertTrue(founders.contains { $0.s.diet.meets(Creature.browse) && !$0.s.diet.contains(.meat) })
            var deaths = 0
            for _ in 0..<(50 * 12) {
                for _ in 0..<Int(Realm.month * 30) {
                    hamlet.walk(1 / 30); r.step(1.0 / 30)
                    for death in r.told where death.event == .died {
                        deaths += 1
                        // Hamlet has no external death feed. A death here must have a matching fatal wound.
                        guard death.who != nil, let cause = death.cause, r.told.contains(where: {
                            $0.event == .hurt && $0.who == death.who && $0.cause == cause && $0.amount > 0
                        }) else { return XCTFail("Seed \(seed) at \(r.time): unexplained death \(death)") }
                    }
                }
                census()
                XCTAssertEqual(r.part(LifeDomain.self).census.filter { $0.value != 0 }, alive, "seed \(seed), month \(r.time / Realm.month)")
            }
            XCTAssertEqual(deaths, r.counts["died", default: 0])
            let hatched = Set(r.souls.compactMap { id, soul in r.isAlive(id) && !soul.isEgg ? soul.species : nil })
            let animals = Creature.animals.filter { hatched.contains($0.s.id) }
            let prey = animals.filter { !$0.s.diet.contains(.meat) && !$0.s.diet.contains(.fish) && $0.s.rank < 5 }
            let predators = animals.filter { $0.s.diet.contains(.meat) && $0.s.rank > 1 }
            print("WILD seed \(seed): prey \(prey.map(\.s.id)), predators \(predators.map(\.s.id)), alive \(alive), deaths \(r.counts.filter { $0.key.hasPrefix("died") })")
            for (kind, count) in peak { XCTAssertLessThanOrEqual(count, Lore.species[kind]!.limit, "seed \(seed): \(kind)") }
        }
    }

    // MARK: Cause and effect

    private func field(_ shape: (Int, inout Tile) -> Void = { _, _ in }) -> Trial { let t = Trial()
        for law in ["sky.weather", "land.grass", "land.seeds", "land.plants", "land.trees", "ruin.natural", "ruin.other", "horror.visitors", "life.arrivals", "life.giants"] { t.r.setLaw(law, false) }
        for i in t.r.land.tiles.indices { t.r.land.edit(i) { shape(i % 64, &$0) } }; return t }
    /// Steps until `done` holds, at most `seconds`.
    private func wait(_ t: Trial, _ seconds: Int, _ done: () -> Bool) -> Bool { for _ in 0..<(seconds * 10) { if done() { return true }; t.run(0.1) }; return done() }

    func testFlightDoesNotEndInEtchant() { let t = field { x, tile in if x >= 38 { tile.cover = .etchant; tile.depth = 4 } }, r = t.r, life = r.part(LifeDomain.self), hen = r.create("hen", at: [32, 32])!
        life.frights[hen] = [30, 32]; r.souls[hen]![.safety] = 0.3; var far: Float = 0, ran = false
        for _ in 0..<80 { t.run(0.1); if r.souls[hen]?.urge == "life.flee" { ran = true }; far = max(far, r.place(hen)?.x ?? 99) }; XCTAssertTrue(ran); XCTAssertLessThan(far, 38) }
    func testAHenFearsAGhoulButNotAHag() { for (kind, isFeared) in [("ghoul", true), ("hag", false)] { let t = field(), life = t.r.part(LifeDomain.self), hen = t.r.create("hen", at: [32, 32])!; XCTAssertNotNil(t.r.create(kind, at: [35, 32])); life.frights[hen] = nil
        life.feel(hen, t.r); XCTAssertEqual(life.frights[hen] != nil, isFeared, kind) } }
    func testAStrangerLeavesTheEmbersAndANativeStays() { let t = field { x, tile in if x < 30 { tile.biome = .emberfield } }, r = t.r, life = r.part(LifeDomain.self), cow = r.create("cow", at: [25, 32])!, native = r.create("scorpion", at: [10, 32])!
        XCTAssertTrue(wait(t, 30) { r.place(cow).map { $0.x >= 30 } ?? false })
        let tile = r.land[r.land.index([10, 32])!]; XCTAssertLessThan(LifeDomain.ill(tile, life.feet(r.souls[native]!, Creature.of["scorpion"]!, r)), LifeDomain.unbearable) }
    func testNoMoreFairiesThanThereIsRoomFor() { let t = field { _, tile in tile[.magic] = 0.9 }, r = t.r, most = Lore.species["fairy"]!.limit
        for k in 0..<most { r.create("fairy", at: [Float(8 + k % 8 * 6), Float(8 + k / 8 * 6)]); r.create("butterfly", at: [Float(10 + k % 8 * 6), Float(10 + k / 8 * 6)]) }
        for _ in 0..<20 { t.run(1); XCTAssertLessThanOrEqual(r.souls.filter { $0.value.species == "fairy" && r.isAlive($0.key) }.count, most) } }
    /// Somebody who stands there and lets things happen.
    private func bystander(_ t: Trial, at p: SIMD2<Float>) -> BodyID { t.r.create("human", at: p) { $0.hushed = Set(Lore.urges.map(\.id)) }! }
    func testAPettyQuarrelIsNoMurder() { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [34, 32]), beast = r.create("inkbeast", at: [32, 32])!
        XCTAssertTrue(wait(t, 120) { r.lastBlow[man]?.by == beast }); t.run(30); XCTAssertTrue(r.isAlive(man)); XCTAssertGreaterThan(life.liking(beast, man, r), -0.4) }
    /// Fed or starving: a man its full weight would kill is only charged at.
    func testARhinoOnlyBluffs() { for food: Float in [0.9, 0] { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [35, 32]), rhino = r.create("rhino", at: [32, 32]) { $0.hushed = Set(Lore.urges.map(\.id)).subtracting(["life.feud"]) }!
        // Both have drawn their make and traits by then. A hundred is less than a rhino's two rounds, and more than a starved one's.
        t.run(2); for x in [man, rhino] { r.souls[x]!.traits = []; r.renew(x) }; let full = r.stats(man)[.health]; if full > 100 { t.hamlet.hurt(man, 1 - 100 / full, push: .zero, cause: .claw) }
        r.souls[rhino]![.food] = food; r.souls[rhino]!.feelings[man] = -0.5
        XCTAssertTrue(wait(t, 25) { r.has(status: "afraid", man) }, "\(food)"); t.run(10); XCTAssertNotEqual(r.lastBlow[man]?.by, rhino, "\(food)"); XCTAssertGreaterThan(life.liking(rhino, man, r), -0.4, "\(food)") } }
    func testAnAngryAnimalDoesNotGoThroughTheHerd() { let t = field(), r = t.r, rhino = r.create("rhino", at: [32, 32])!, hens = (0..<4).map { r.create("hen", at: [33, 30 + Float($0)])! }; r.afflict(rhino, "raging", for: 30); r.afflict(rhino, "angry", for: 30)
        t.run(30); XCTAssertFalse(hens.contains { r.lastBlow[$0]?.by == rhino }) }
    func testAUnicornLeavesInsteadOfHittingBack() { let t = field(), r = t.r, man = bystander(t, at: [33, 32]), unicorn = r.create("unicorn", at: [32, 32])!; r.part(LifeDomain.self).grudge(unicorn, man, r)
        XCTAssertTrue(wait(t, 15) { simd_distance(r.place(unicorn)!, [33, 32]) > 5 }); XCTAssertNotEqual(r.lastBlow[man]?.by, unicorn) }
    func testWhatTheBodyKilledIsEatenToo() { let t = field(), r = t.r, life = r.part(LifeDomain.self), wolf = r.create("wolf", at: [32, 32])!, hen = r.create("hen", at: [32.5, 32])!; r.souls[wolf]![.food] = 0.3; while r.isAlive(hen) { r.harm(hen, 1000, .bite, by: wolf) }
        r.souls[wolf]!.urge = "life.hunt"; life.aims[wolf] = LifeDomain.Aim(urge: "life.hunt", until: r.time + 14, who: hen); _ = life.pursue("life.hunt", wolf, r); XCTAssertGreaterThan(r.souls[wolf]![.food], 0.5) }
    func testMushroomWalkersRiseOnlyWhereItIsDamp() { for isDamp in [false, true] { let t = field { _, tile in if isDamp { tile.biome = .toadstool } }, r = t.r, man = bystander(t, at: [32, 32]); r.afflict(man, "spored", for: 900); r.harm(man, 9999, .claw); t.run(8)
        XCTAssertEqual(r.souls[man]?.species == "mycel", isDamp) } }
    func testAPlaceIsKeptForWhoeverComesBack() { let t = field(), r = t.r, most = Lore.species["butterfly"]!.limit, all = (0..<most).map { r.create("butterfly", at: [Float(8 + $0 % 8 * 6), Float(8 + $0 / 8 * 6)])! }
        // Old fairies become butterflies, while one butterfly is a frog for a moment.
        let fairies = (0..<3).map { r.create("fairy", at: [Float(20 + $0 * 4), 50])! }; t.run(0.5); for x in fairies { r.souls[x]!.born = -1000 }; r.turn(all[0], into: "frog", forSeconds: 20)
        XCTAssertTrue(wait(t, 18) { !fairies.contains { r.isAlive($0) } }); for _ in 0..<5 { t.run(1); XCTAssertLessThanOrEqual(r.souls.filter { $0.value.species == "butterfly" && r.isAlive($0.key) }.count, most) } }
    func testABeatenWolfLetsGo() { let t = field(), r = t.r, man = bystander(t, at: [35, 32]), wolf = r.create("wolf", at: [32, 32])!; r.souls[wolf]![.food] = 0.9; t.hamlet.hurt(wolf, 0.7, push: .zero, cause: .crush)
        r.part(LifeDomain.self).grudge(wolf, man, r); XCTAssertTrue(wait(t, 15) { simd_distance(r.place(wolf)!, [35, 32]) > 7 }); XCTAssertNil(r.lastBlow[man]?.by) }
    func testWhoeverRaidsComesForSomethingAndGoesAgain() { let t = field(), r = t.r; r.setLaw("towns.found", false); let man = bystander(t, at: [58, 32]), v = r.found(.village, "Tinfield", by: man) { $0.middle = [44, 32]; $0.goods = [.copper: 9] }; r.join(man, .village, v)
        // It lives on cold, and there is none to be had there.
        let snowman = r.create("snowman", at: [20, 12])!; t.run(60); XCTAssertNil(r.tally["urge.life.raid"]); r.erase(snowman)
        let parts = r.create("assembler", at: [24, 32])!; XCTAssertTrue(wait(t, 300) { (r.groups[v]?.goods[.copper] ?? 9) < 9 }); XCTAssertGreaterThan(r.souls[parts]!.loot, 0)
        XCTAssertTrue(wait(t, 20) { simd_distance(r.place(parts)!, [44, 32]) > 10 }); XCTAssertTrue(r.isAlive(man)) }
    func testABansheeAnnouncesAndSomebodyBringsABandage() { let t = field(), r = t.r, hurt = bystander(t, at: [32, 32]), friend = bystander(t, at: [36, 32]), banshee = r.create("banshee", at: [32, 38])!; t.hamlet.hurt(hurt, 0.7, push: .zero, cause: .crush)
        XCTAssertTrue(wait(t, 120) { (r.souls[hurt]?.feelings[friend] ?? 0) > 0.2 }); XCTAssertTrue(r.isAlive(hurt)); XCTAssertNotEqual(r.lastBlow[hurt]?.by, banshee) }
    func testWhatItsOwnKindSufferedIsNotForgotten() { let t = field(), r = t.r, man = bystander(t, at: [44, 32]), v = r.found(.village, "Tinfield", by: man); r.join(man, .village, v); let one = r.create("pumpkinling", at: [20, 32])!, other = r.create("pumpkinling", at: [22, 32])!
        r.harm(one, 1000, .claw, by: man); XCTAssertTrue(wait(t, 300) { r.lastBlow[man]?.by == other }) }
    func testAFireElementalGoesForTheWoods() { let t = field { x, tile in if x > 40 { tile.growth = .tree; tile.stage = 200 } }, r = t.r, man = bystander(t, at: [30, 36]), fire = r.create("fireElemental", at: [32, 32])!; r.souls[fire]![.food] = 0.4
        XCTAssertTrue(wait(t, 120) { (r.place(fire)?.x ?? 0) > 38 }); XCTAssertNotEqual(r.lastBlow[man]?.by, fire) }
    func testAUnicornLiftsACurseInsteadOfKillingForIt() { let t = field(), r = t.r, man = bystander(t, at: [36, 32]), unicorn = r.create("unicorn", at: [32, 32])!; r.afflict(man, "cursed", for: 600)
        XCTAssertTrue(wait(t, 90) { !r.has(status: "cursed", man) }); XCTAssertTrue(r.isAlive(man)); XCTAssertNotEqual(r.lastBlow[man]?.by, unicorn) }
    func testAWoundedWolfLiesDown() { let t = field(), wolf = t.r.create("wolf", at: [32, 32])!; t.r.souls[wolf]![.food] = 0.9; t.hamlet.hurt(wolf, 0.6, push: .zero, cause: .crush)
        XCTAssertTrue(wait(t, 60) { t.r.souls[wolf]?.urge == "life.rest" || t.r.has(status: "asleep", wolf) && t.r.part(LifeDomain.self).aims[wolf]?.urge == "life.rest" }) }
    func testACowLeavesBareGroundForGrass() { let t = field { x, tile in if x >= 44 { tile.growth = .grass; tile.stage = 200 } }, cow = t.r.create("cow", at: [18, 32])!; t.r.souls[cow]![.food] = 0.5
        // What it did, every five units, for whoever has to find out why it starved.
        var diary: [String] = [], isFed = false; let life = t.r.part(LifeDomain.self)
        for _ in 0..<30 where !isFed { isFed = wait(t, 5) { t.r.souls[cow].map { $0[.food] > 0.6 } ?? false }
            guard let s = t.r.souls[cow] else { diary.append("\(t.r.time): gone"); continue }
            if diary.isEmpty { diary.append("traits \(s.traits.sorted()), make \(t.r.groups[s[.make]]?.traits.sorted() ?? []), pace \(t.r.stats(cow)[.pace]), hunger \(t.r.stats(cow)[.hunger])") }
            diary.append("\(t.r.time): \(s.urge) at \(t.r.place(cow) ?? .zero), food \(s[.food]), sleep \(s[.sleep]), safety \(s[.safety]), alive \(t.r.isAlive(cow)), \(s.statuses.keys.sorted()), errand \(String(describing: t.hamlet.bodies[Int(cow.index)].errand)), aim \(String(describing: life.aims[cow]))") }
        XCTAssertTrue(isFed, diary.joined(separator: "\n")); XCTAssertGreaterThan(t.r.place(cow)?.x ?? 0, 40) }
    func testASwordKeepsItsDislikesOutOfTheVillage() { let t = field(), r = t.r; r.setLaw("towns.found", false); let man = bystander(t, at: [35, 32]), v = r.found(.village, "Tinfield", by: man) { $0.middle = [35, 32] }; r.join(man, .village, v)
        for i in r.land.tiles.indices where i % 64 >= 34 { r.land.owner[i] = v }; let blade = r.create("prismblade", at: [32, 32])!, life = r.part(LifeDomain.self); for x in [man, blade] { r.souls[x]!.traits = []; r.renew(x) }
        func picks() -> Pursuit { life.aims[blade] = nil; r.souls[blade]!.urge = "life.feud"; return life.pursue("life.feud", blade, r) }
        XCTAssertEqual(picks(), .failed); r.feel(blade, for: man, -0.5); XCTAssertEqual(picks(), .going) }
    func testASnakeBitesOnceAndLeaves() { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [32.5, 32]), snake = r.create("cableSnake", at: [32, 32])!; for x in [man, snake] { r.souls[x]!.traits = []; r.renew(x) }; r.feel(snake, for: man, -0.6)
        r.souls[snake]!.urge = "life.ambush"; XCTAssertEqual(life.pursue("life.ambush", snake, r), .going); XCTAssertEqual(life.pursue("life.ambush", snake, r), .going)
        XCTAssertEqual(r.lastBlow[man]?.by, snake); let health = r.people.being(man)!.health; XCTAssertEqual(life.aims[snake]?.phase, 2)
        for _ in 0..<5 { XCTAssertEqual(life.pursue("life.ambush", snake, r), .going) }; XCTAssertEqual(r.people.being(man)!.health, health) }
    func testTogetherTheyAreAMatch() { let t = field(), r = t.r, body = r.part(BodyDomain.self), blade = r.create("prismblade", at: [32, 32])!, folk = (0..<6).map { bystander(t, at: [33, 30 + Float($0)]) }
        let v = r.found(.village, "Tinfield", by: folk[0]) { $0.middle = [33, 32] }; for x in folk { r.join(x, .village, v) }; for x in folk + [blade] { r.souls[x]!.traits = []; r.renew(x) }
        XCTAssertFalse(body.takesOn(folk[0], blade, r)); for x in folk { body.more[x, default: .init()].foe = blade; body.more[x]!.foeUntil = r.time + 12 }; XCTAssertTrue(body.takesOn(folk[0], blade, r)) }
    /// A bear that is rather more than any one of them can take on, and villagers who do nothing but hit back or run.
    private func bearAtTheFence(_ count: Int) throws -> (t: Trial, folk: [BodyID], bear: BodyID) { let t = field(), r = t.r, body = r.part(BodyDomain.self); r.setLaw("towns.found", false)
        let others = Set(Lore.urges.map(\.id)).subtracting(["body.hitback", "body.flee"]), folk = try (0..<count).map { n in try XCTUnwrap(r.create("human", at: [33.2, 32 + Float(n)]) { $0.hushed = others }) }, bear = try XCTUnwrap(r.create("bear", at: [32, 32]))
        r.driven = folk + [bear]; t.run(0.5)
        for x in folk + [bear] { r.join(x, .make, 0); r.souls[x]!.traits = []; r.souls[x]!.isGrown = true; r.souls[x]![.food] = 0.9; r.souls[x]![.safety] = 1; r.cure(x, "asleep"); r.renew(x) }
        let v = r.found(.village, "Tinfield", by: folk[0]) { $0.middle = [33, 32] }; for x in folk { r.join(x, .village, v) }; r.driven = []
        let most = try XCTUnwrap(folk.map { body.force($0, r) }.max()), b = r.stats(bear), left = most * 1.4 / (0.6 * b[.health] * b[.damage]); XCTAssertGreaterThan(left, 0.35); XCTAssertLessThan(left, 1); t.hamlet.hurt(bear, 1 - left, push: .zero, cause: .crush)
        for x in folk { XCTAssertFalse(body.takesOn(x, bear, r), "nobody is a match for it alone") }; return (t, folk, bear) }
    /// Some bites miss.
    private func bite(_ id: BodyID, by beast: BodyID, _ r: Realm) { for _ in 0..<20 where r.lastBlow[id]?.by != beast { r.harm(id, 10, .bite, by: beast) }; XCTAssertEqual(r.lastBlow[id]?.by, beast) }
    func testThreeDriveOffWhatNoneCouldBeat() throws { let (t, folk, bear) = try bearAtTheFence(3), r = t.r; bite(folk[0], by: bear, r)
        XCTAssertTrue(wait(t, 20) { !r.isAlive(bear) || r.place(bear).map { simd_distance($0, [32, 32]) > 7 } ?? true }, "\(folk.map { r.souls[$0]?.urge ?? "gone" }), bear \(r.souls[bear]?.urge ?? "gone") at \(r.place(bear) ?? .zero)")
        XCTAssertTrue(folk.contains { r.lastBlow[bear]?.by == $0 }); XCTAssertGreaterThan(folk.filter { r.isAlive($0) }.count, 1) }
    func testOneAloneWalksAwayFromIt() throws { let (t, folk, bear) = try bearAtTheFence(1), r = t.r, man = folk[0]; r.souls[man]!.mood = -0.4; r.souls[man]!.feelings[bear] = -0.9; r.afflict(man, "angry", for: 30)
        XCTAssertEqual(r.part(BodyDomain.self).pursue("body.fight", man, r), .failed, "however much he hates it"); r.cure(man, "angry")
        // The bear has made its point. What the man does about it is the question.
        r.souls[bear]!.hushed = Set(Lore.urges.map(\.id)); bite(man, by: bear, r)
        XCTAssertTrue(wait(t, 15) { simd_distance(r.place(man) ?? .zero, r.place(bear) ?? .zero) > 5 }, "\(r.souls[man]?.urge ?? "gone")"); XCTAssertTrue(r.isAlive(man)); XCTAssertNotEqual(r.lastBlow[bear]?.by, man) }
    func testASproutIsNoMealAndRootsStay() { var tile = Tile(); tile.growth = .grass; tile.stage = 200; let full = LifeDomain.worth(tile, .grass); tile.stage = 30; XCTAssertEqual(LifeDomain.worth(tile, .grass), full / 2, accuracy: 0.001); tile.stage = 10; XCTAssertEqual(LifeDomain.worth(tile, .grass), 0)
        let t = field { _, tile in tile.growth = .grass; tile.stage = 60 }, cow = t.r.create("cow", at: [32, 32])!; t.r.souls[cow]![.food] = 0.3; XCTAssertTrue(wait(t, 60) { t.r.souls[cow].map { $0[.food] > 0.4 } ?? false })
        // One cow takes more than one tile's worth, and nothing by the root.
        XCTAssertGreaterThan(t.r.land.tiles.filter { $0.growth == .grass && $0.stage < 20 }.count, 1); XCTAssertFalse(t.r.land.tiles.contains { $0.growth == .none }) }
    func testBrothersAndSistersAreNoPair() { let t = field(), r = t.r, life = r.part(LifeDomain.self), mother = r.create("hen", at: [20, 20], shape: { $0.sex = .female })!
        for k in 0..<2 { r.create("hen", at: [21, 20]) { $0.sex = k == 0 ? .female : .male; $0.mother = mother } }; life.count(r); life.pairs(r); XCTAssertFalse(life.paired.contains("hen")); XCTAssertTrue(life.isScarce("hen"))
        r.create("hen", at: [50, 50]) { $0.sex = .male }; life.count(r); life.pairs(r); XCTAssertTrue(life.paired.contains("hen")) }
    func testNewcomersWalkInFromTheEdge() throws { let c = try XCTUnwrap(Creature.of["wolf"]), home = try XCTUnwrap(c.s.biomes.first), t = Trial(), r = t.r, life = r.part(LifeDomain.self); r.setLaw("sky.weather", false)
        for i in r.land.tiles.indices where abs(i % 64 - 32) < 6 && abs(i / 64 - 32) < 6 { r.land.edit(i) { $0.biome = home } }; life.survey(r); XCTAssertEqual(life.arrive(c, r, 2, isNew: true), 2)
        let all = r.souls.keys.filter { r.souls[$0]?.species == "wolf" }; for x in all { let p = try XCTUnwrap(r.place(x)); XCTAssertLessThan(min(p.x, p.y, 64 - p.x, 64 - p.y), 5) }
        XCTAssertTrue(wait(t, 150) { all.contains { r.place($0).map { simd_distance($0, [32, 32]) < 10 } ?? false } }) }
    func testFishingTakesFromTheShoal() { let t = field { x, tile in if x < 30 { tile.soil = .ocean } }, r = t.r; t.hamlet.water = { $0.x < 30 }; let seal = r.create("seal", at: [32, 32])!; r.souls[seal]![.food] = 0.4
        XCTAssertTrue(wait(t, 120) { r.part(TownsDomain.self).shoals.values.contains { $0 < 1 } }) }
    func testSettlersKnowEachOther() { let t = field { x, tile in if x < 10 { tile.soil = .ocean } else if x < 30 { tile.growth = .bush; tile.stage = 200 } }, r = t.r; t.hamlet.water = { $0.x < 10 }; let band = r.part(LifeDomain.self).settlers("human", r); XCTAssertGreaterThanOrEqual(band.count, 4)
        for x in band { let s = r.souls[x]!; XCTAssertTrue(s.isGrown ? s.lover.map(band.contains) ?? false : s.mother.map(band.contains) ?? false); for y in band { XCTAssertLessThan(simd_distance(r.place(x)!, r.place(y)!), 12) } } }
    func testADragonGetsHungry() { let t = field(), dragon = t.r.create("wyrm", at: [32, 32])!; XCTAssertGreaterThan(t.r.stats(dragon)[.hunger], 0) }
    func testTheLastOfAKindIsMissed() { let t = field(), r = t.r, life = r.part(LifeDomain.self), wolf = r.create("wolf", at: [32, 32])!, man = r.create("human", at: [33, 32])!; r.souls[man]!.name = "Ada"; life.count(r); life.thrived = ["wolf"]
        r.harm(wolf, 1e6, .claw, by: man); t.run(0.5); XCTAssertNotNil(life.lost["wolf"]); XCTAssertTrue(r.souls[man]!.memories.contains { $0.what?.contains("last wolf") ?? false }) }
    func testAKindIsMissedOnlyWhenItStaysAway() { let t = field(), r = t.r, life = r.part(LifeDomain.self); func said() -> [String] { r.history.map(\.text).filter { $0.contains("wolf") } }
        func lose() { let wolf = r.create("wolf", at: [32, 32])!, bear = r.create("bear", at: [33, 32])!; life.count(r); life.thrived = ["wolf"]; r.harm(wolf, 1e6, .claw, by: bear); t.run(0.5) }
        lose(); XCTAssertNotNil(life.lost["wolf"]); XCTAssertTrue(said().isEmpty)
        _ = r.create("wolf", at: [20, 20]); life.count(r); life.missed(r); XCTAssertNil(life.lost["wolf"]); XCTAssertTrue(said().isEmpty)
        for id in Array(r.souls.keys) { r.erase(id) }; life.count(r); lose(); life.lost["wolf"] = r.years - 1.1; life.missed(r); life.missed(r); XCTAssertEqual(said().count, 1) }
    /// What made somebody rich is what goes first. Whoever took it still took it from the rich.
    func testAFoxKnowsARichPocketAfterEmptyingIt() throws { let t = field(), r = t.r, gifts = r.part(GiftsDomain.self), fox = r.create("foxfolk", at: [32, 32], shape: { $0.hushed = Set(Lore.urges.map(\.id)) })!, rich = bystander(t, at: [33, 32]), poor = bystander(t, at: [31, 32])
        for x in [rich, poor] { r.souls[x]!.traits = []; r.souls[x]!.money = 0; r.renew(x) }; r.souls[poor]!.money = 20
        for _ in 0..<40 where r.souls[poor]!.money == 20 { gifts.pinch(fox, poor, r) }; XCTAssertLessThan(r.souls[poor]!.money, 20); t.run(0.3); XCTAssertNil(r.tally["species.foxfolk"])
        let ring = try XCTUnwrap(gifts.forge("ring", of: "gold", for: .being(rich), r)); XCTAssertTrue(r.has(rich, tag: .wealthy))
        for _ in 0..<40 where r.souls[fox]!.items[.ring] != ring { gifts.pinch(fox, rich, r) }; XCTAssertEqual(r.souls[fox]!.items[.ring], ring); XCTAssertFalse(r.has(rich, tag: .wealthy)); t.run(0.3); XCTAssertEqual(r.tally["species.foxfolk"], 1) }
    func testACrocodileEnjoysItsOwnPlot() throws { let t = field(), r = t.r, croc = r.create("crocodilefolk", at: [32, 32], shape: { $0.hushed = Set(Lore.urges.map(\.id)) })!, other = r.create("crocodilefolk", at: [34, 32], shape: { $0.hushed = Set(Lore.urges.map(\.id)) })!
        t.run(0.3); XCTAssertNil(r.tally["species.crocodilefolk"]); r.part(StatesDomain.self).plot(croc, try XCTUnwrap(Schemes.plan["book"]), nil, isGodmade: true, r); t.run(0.3)
        XCTAssertEqual(r.tally["species.crocodilefolk"], 1, "the plotter, and not whoever stood by"); XCTAssertTrue(r.isAlive(other)) }
    func testWhoeverWakesCanReason() { let t = field(), deer = t.r.create("deer", at: [32, 32])!; t.run(1); XCTAssertFalse(t.r.can(deer, .reason)); t.r.part(LifeDomain.self).ascend(deer, t.r); XCTAssertTrue(t.r.can(deer, .reason)) }
    func testColdAnimalsDigIn() { let t = field { _, tile in tile.frost = 220 }, r = t.r, life = r.part(LifeDomain.self), sheep = r.create("sheep", at: [32, 32])!; r.souls[sheep]![.warmth] = 0.24
        XCTAssertTrue(wait(t, 40) { life.buried.contains(sheep) }); XCTAssertTrue(r.people.being(sheep)?.isIndoors ?? false) }
    /// Lays a pond that is level with the ground around it.
    private func pond(_ t: Trial, _ xs: Range<Int>, _ ys: Range<Int>) { for y in ys { for x in xs { t.r.land.edit(y * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85 } } } }
    func testPaperAndFireDoNotGoForADrink() { for kind in ["paperling", "fireElemental"] { let t = field(), r = t.r; pond(t, 0..<29, 0..<64); let id = r.create(kind, at: [30.5, 32]) { $0.hushed = Set(Lore.urges.map(\.id)).subtracting(["body.drink"]) }!
        t.run(60); XCTAssertTrue(r.isAlive(id), kind); XCTAssertGreaterThan(r.place(id)?.x ?? 0, 29, kind) } }
    func testPaperGoesRoundThePond() { let t = field(), r = t.r, life = r.part(LifeDomain.self); pond(t, 30..<36, 28..<37); let id = r.create("paperling", at: [26, 32]) { $0.hushed = Set(Lore.urges.map(\.id)) }!; var isDry = true
        let isThere = wait(t, 120) { life.go(id, [40, 32], r); guard let p = r.place(id), let i = r.land.index(p) else { return false }; if r.land[i].water > 51 { isDry = false }; return simd_distance(p, [40, 32]) < 1.5 }
        XCTAssertTrue(isThere); XCTAssertTrue(isDry); XCTAssertTrue(r.isAlive(id)) }
    func testFireSitsOutTheGreatRain() { let t = field(), r = t.r, life = r.part(LifeDomain.self); r.ages.isHeld = true; r.setAge(.greatRain); let fire = r.create("fireElemental", at: [32, 32])!; r.souls[fire]![.food] = 0.9
        XCTAssertTrue(wait(t, 40) { life.buried.contains(fire) }); XCTAssertTrue(r.people.being(fire)?.isIndoors ?? false)
        r.setAge(.morning); XCTAssertTrue(wait(t, 90) { !life.buried.contains(fire) }); XCTAssertTrue(r.isAlive(fire)) }
    /// Whoever comes back burning does so on the bank, not in the pond it died in, and sits out the next shower.
    func testAFireRisesOnDryGroundAndSitsOutAShower() throws { let t = field(), r = t.r, life = r.part(LifeDomain.self); pond(t, 30..<36, 28..<37); let man = bystander(t, at: [31.5, 32.5])
        let make = r.found(.make, "Firefolk") { $0.traits = ["fireform"]; $0.middle = [31, 32]; $0.make = Make(species: "human", diet: Lore.species["human"]!.diet) }; r.join(man, .make, make); r.harm(man, 10_000, .hand); t.run(0.2)
        let fire = try XCTUnwrap(r.souls.first { $0.value.species == "fireElemental" }?.key), p = try XCTUnwrap(r.place(fire)); XCTAssertLessThanOrEqual(r.land[try XCTUnwrap(r.land.index(p))].water, 30)
        r.part(SkyDomain.self).send("raincloud", at: p - [20, 0], r, seconds: 30, chasing: fire)
        XCTAssertTrue(wait(t, 20) { life.buried.contains(fire) }); XCTAssertTrue(wait(t, 60) { r.clouds.isEmpty && !life.buried.contains(fire) }); XCTAssertTrue(r.isAlive(fire)) }
    func testSparksAreFedByCurrentAndPutOutByWater() { let t = field(), r = t.r, still = Set(Lore.urges.map(\.id)), man = bystander(t, at: [33, 32]), sparks = [r.create("spark", at: [31, 32])!, r.create("spark", at: [32, 32])!], one = r.create("spark", at: [10, 10])!
        for x in sparks + [one] { r.souls[x]!.hushed = still; r.souls[x]!.traits = ["currentfed"]; r.renew(x) }; for x in sparks + [one, man] { r.afflict(x, "wet", for: 600) }
        r.part(SkyDomain.self).strike([10, 10], 1, r); XCTAssertTrue(r.isAlive(one)); r.harm(one, 1000, .shock); XCTAssertFalse(r.isAlive(one))
        XCTAssertTrue(wait(t, 240) { r.lastBlow[man].map { $0.by == sparks[0] || $0.by == sparks[1] } ?? false }); for x in sparks { XCTAssertNil(r.lastBlow[x]?.by) } }

    // MARK: Animals that belong to people

    private var all: Set<UrgeID> { Set(Lore.urges.map(\.id)) }
    /// A grown animal that only does what it does for its people.
    private func tame(_ t: Trial, _ kind: String, at p: SIMD2<Float>, only: Set<UrgeID> = []) -> BodyID { t.r.create(kind, at: p) { $0.hushed = self.all.subtracting(only); $0.isGrown = true; $0[.food] = 0.9 }! }
    /// Four people who stand still, and a fold with room.
    private func farm(_ t: Trial, at p: SIMD2<Float>, fold: SIMD2<Float>) throws -> (Ref, [BodyID], SIMD2<Float>) { let r = t.r, towns = r.part(TownsDomain.self), people = (0..<4).map { bystander(t, at: p + SIMD2(Float($0), 2)) }
        let v = try XCTUnwrap(towns.settle(people[0], at: p, r)); for id in people.dropFirst() { r.join(id, .village, v) }; r.groups[v]!.goods[.grain] = 90
        XCTAssertNotNil(towns.raise("fold", try XCTUnwrap(r.land.index(fold)), v, done: 1, r)); towns.towns[v]?.pens = 8; return (v, people, try XCTUnwrap(towns.fold(of: v, r))) }
    private func night(_ r: Realm) { while !r.isNight { r.time += 1 } }

    func testWhoseAnAnimalIsSurvivesASave() throws { let a = field(), r = a.r, life = r.part(LifeDomain.self), (v, people, home) = try farm(a, at: [20, 32], fold: [26, 30]), dog = tame(a, "dog", at: [22, 38]), other = tame(a, "dog", at: [24, 38]), sheep = tame(a, "sheep", at: home)
        r.souls[people[1]]!.name = "Ada"; life.bestow(dog, on: people[1], r); let name = r.souls[dog]!.name; XCTAssertFalse(name.isEmpty); life.keep(sheep, by: v, nil, r)
        life.waits[other] = .init(at: [24, 38], until: r.time + 9, dead: people[2], name: "Bob", heirs: [people[1]])
        XCTAssertEqual(r.animals(of: people[1]), [dog]); XCTAssertEqual(r.herd(of: v), [sheep])
        let (s, l) = try Realm.read(r.saved()), b = Trial(seed: 9); try b.r.open(s, l); let ada = try XCTUnwrap(b.r.souls.first { $0.value.name == "Ada" }?.key), pets = b.r.animals(of: ada)
        XCTAssertEqual(pets.map { b.r.souls[$0]!.name }, [name]); XCTAssertEqual(b.r.herd(of: v).count, 1); let wait = try XCTUnwrap(b.r.part(LifeDomain.self).waits.first); XCTAssertEqual(wait.value.heirs, [ada]); XCTAssertEqual(b.r.souls[wait.key]?.species, "dog"); XCTAssertTrue(b.r.isKept(wait.key)) }
    func testPeopleBelongToNobody() { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [30, 32]), folk = bystander(t, at: [34, 32]), corgi = r.create("corgifolk", at: [32, 34])!, dog = tame(t, "dog", at: [32, 30])
        for x in [folk, corgi] { XCTAssertFalse(life.mayOwn(man, x, r)) }; XCTAssertTrue(life.mayOwn(man, dog, r)); XCTAssertFalse(life.mayOwn(corgi, dog, r), "nobody owns a cousin")
        life.bestow(dog, on: man, r); XCTAssertTrue(r.isKept(dog)); life.ascend(dog, r); t.run(0.3); XCTAssertFalse(r.isKept(dog), "it can sign for itself now"); XCTAssertTrue(r.animals(of: man).isEmpty) }
    func testTheHandGivesAnAnimal() { let t = field(), r = t.r, man = bystander(t, at: [30, 32]), woman = bystander(t, at: [36, 32]), dog = tame(t, "dog", at: [33, 32])
        XCTAssertNotNil(t.wield("hand.own", 30, 32, from: .being(dog), hit: .being(man))); XCTAssertEqual(r.souls[dog]!.owner, man); XCTAssertGreaterThan(r.souls[man]!.awe ?? 0, 0)
        t.wield("hand.own", 36, 32, from: .being(dog), hit: .being(woman)); XCTAssertEqual(r.souls[dog]!.owner, woman); XCTAssertTrue(r.animals(of: man).isEmpty); XCTAssertEqual(r.animals(of: woman), [dog])
        XCTAssertTrue(r.page(.being(dog)).summary.links.contains { $0.label == "Owner" && $0.link == .being(woman) })
        XCTAssertTrue(r.page(.being(woman)).summary.links.contains { $0.label == "Pet" && $0.link == .being(dog) })
        XCTAssertFalse(r.page(.being(man)).summary.links.contains { $0.link == .being(dog) })
        t.wield("hand.own", 36, 32, from: .being(man), hit: .being(woman)); XCTAssertNil(r.souls[man]!.owner) }
    func testADogGoesWhereItsPersonGoes() { let t = field(), r = t.r, man = bystander(t, at: [46, 32]), dog = tame(t, "dog", at: [24, 32], only: ["life.heel"]), stray = tame(t, "dog", at: [24, 36], only: ["life.heel"]); while r.isNight { r.time += 1 }
        r.part(LifeDomain.self).bestow(dog, on: man, r); XCTAssertTrue(wait(t, 25) { r.souls[dog]![.food] = 0.9; return simd_distance(r.place(dog)!, r.place(man)!) < 4.5 }); XCTAssertLessThan(r.place(stray)!.x, 30) }
    func testTheHerdIsAtTheFoldByNight() throws { let t = field(), r = t.r, life = r.part(LifeDomain.self), (v, _, home) = try farm(t, at: [20, 32], fold: [26, 30]), sheep = tame(t, "sheep", at: home + SIMD2(18, 0), only: ["life.flock"]); life.keep(sheep, by: v, nil, r); night(r)
        XCTAssertTrue(wait(t, 20) { simd_distance(r.place(sheep)!, home) < 4.5 }) }
    func testAKeptSheepJoinsNoWildHerd() throws { let t = field(), r = t.r, life = r.part(LifeDomain.self), (v, _, home) = try farm(t, at: [20, 32], fold: [26, 30]), mine = tame(t, "sheep", at: home), wild = [tame(t, "sheep", at: home + SIMD2(2, 0)), tame(t, "sheep", at: home + SIMD2(3, 0))]; life.keep(mine, by: v, nil, r); t.run(15)
        XCTAssertEqual(r.souls[mine]![.family], 0); XCTAssertNotEqual(r.souls[wild[0]]![.family], 0); XCTAssertEqual(r.souls[wild[0]]![.family], r.souls[wild[1]]![.family]) }
    func testADogDoesNotEatTheHensOfTheHouse() { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [30, 32]), dog = tame(t, "dog", at: [32, 32]), hen = tame(t, "hen", at: [34, 32]); r.souls[dog]![.food] = 0.1; life.census["hen"] = 9
        func hunts() -> Bool { let s = r.souls[dog]!, c = Creature.of["dog"]!; return life.isPrey(hen, r.souls[hen]!, .init(id: dog, p: r.place(dog)!, s: s, c: c, urge: "life.hunt"), c.s.diet, r) }
        XCTAssertTrue(hunts()); life.bestow(dog, on: man, r); XCTAssertTrue(hunts(), "somebody else's"); life.bestow(hen, on: man, r); XCTAssertFalse(hunts()) }
    func testABarkWakesTheHouse() { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [30, 32]), dog = tame(t, "dog", at: [31, 33], only: ["life.bark"]); life.bestow(dog, on: man, r); r.afflict(man, "asleep", for: 300); life.listen(dog, r.souls[dog]!, r); XCTAssertNotEqual(r.souls[dog]!.urge, "life.bark", "nobody there")
        _ = r.create("zombie", at: [37, 33]) { $0.hushed = self.all }!; life.listen(dog, r.souls[dog]!, r); XCTAssertEqual(r.souls[dog]!.urge, "life.bark"); t.run(1)
        XCTAssertFalse(r.has(status: "asleep", man)); XCTAssertTrue(r.has(status: "onguard", man)) }
    func testADogWaitsAtTheGraveAndThenGoesWithAFriend() { let t = field(), r = t.r, life = r.part(LifeDomain.self), man = bystander(t, at: [30, 32]), friend = bystander(t, at: [34, 32]), dog = tame(t, "dog", at: [31, 33]); life.bestow(dog, on: man, r); r.souls[man]!.friend = friend
        r.harm(man, 10_000, .hand); t.run(0.3); XCTAssertEqual(life.waits[dog]?.dead, man); XCTAssertEqual(life.waits[dog]?.heirs, [friend]); XCTAssertNil(r.souls[dog]!.owner); XCTAssertTrue(r.isKept(dog))
        life.waits[dog]!.until = r.time; life.belongingsByMonth(r); XCTAssertEqual(r.souls[dog]!.owner, friend); XCTAssertNil(life.waits[dog]) }
    func testAThiefLeadsASheepAway() throws { let t = field(), r = t.r, life = r.part(LifeDomain.self), (v, people, _) = try farm(t, at: [14, 32], fold: [20, 30]), sheep = tame(t, "sheep", at: [40, 32]), fox = r.create("foxfolk", at: [46, 32]) { $0.hushed = self.all; $0.isGrown = true }!; life.keep(sheep, by: v, nil, r)
        for _ in 0..<60 where r.souls[sheep]!.keeper == v { _ = life.pursue("life.rustle", fox, r); t.run(0.5) }
        XCTAssertNil(r.souls[sheep]!.keeper); XCTAssertEqual(r.souls[sheep]!.owner, fox); XCTAssertTrue(r.herd(of: v).isEmpty); XCTAssertLessThan(r.regard(try XCTUnwrap(r.groups[v]!.leader), fox), 0); XCTAssertTrue(people.contains(r.groups[v]!.leader!)) }
    func testNobodyStealsASheepUnderTheShepherdsNose() throws { let t = field(), r = t.r, life = r.part(LifeDomain.self), (v, people, _) = try farm(t, at: [14, 32], fold: [20, 30]), sheep = tame(t, "sheep", at: r.place(people[3])! + SIMD2(2, 0)), fox = r.create("foxfolk", at: [26, 34]) { $0.hushed = self.all; $0.isGrown = true }!; life.keep(sheep, by: v, nil, r)
        for id in people { r.souls[id]!.isGrown = true }; for _ in 0..<30 { _ = life.pursue("life.rustle", fox, r); t.run(0.5) }; XCTAssertEqual(r.souls[sheep]!.keeper, v) }
    func testAPuppyGoesToAChild() throws { let t = field(), r = t.r, life = r.part(LifeDomain.self), (_, people, _) = try farm(t, at: [20, 32], fold: [26, 30]), mum = tame(t, "dog", at: [21, 36]), pup = tame(t, "dog", at: [22, 36]), child = people[2]; life.bestow(mum, on: people[1], r)
        r.souls[pup]!.mother = mum; r.souls[pup]!.born = r.years - 1; life.belongings(Tiding(.born, pup, at: [22, 36]), r); XCTAssertEqual(r.souls[pup]!.owner, people[1])
        r.souls[child]!.isGrown = false; for x in [0, 2, 3] { r.feel(people[1], for: people[x], 0.5) }; life.belongingsByMonth(r); XCTAssertEqual(r.souls[pup]!.owner, child); XCTAssertEqual(r.animals(of: people[1]), [mum]) }
    func testKillingADogIsDoneToItsPerson() { let t = field(), r = t.r, man = bystander(t, at: [30, 32]), dog = tame(t, "dog", at: [40, 32]); r.part(LifeDomain.self).bestow(dog, on: man, r); let before = r.souls[man]!.awe ?? 0
        t.wield("hand.kill", 40, 32, hit: .being(dog)); t.run(0.3); XCTAssertFalse(r.isAlive(dog)); XCTAssertLessThan(r.souls[man]!.awe ?? 0, before) }
}

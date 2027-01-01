import simd
import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

/// The night, tried on a flat pretend village. TEST DATA throughout.
final class HorrorTests: XCTestCase {
    func person(_ t: Trial, _ x: Float, _ y: Float, _ name: String = "Ada", shape: (inout Soul) -> Void = { _ in }) -> BodyID { let id = t.r.create("human", at: [x, y]) { $0.name = name; $0.isGrown = true }!; shape(&t.r.souls[id]!); t.r.renew(id); return id }
    func horror(_ t: Trial) -> HorrorDomain { t.r.part(HorrorDomain.self) }
    /// Moves the clock to an hour of today or tomorrow.
    func dial(_ t: Trial, to hour: Double) { let now = Double(t.r.hour); t.r.skip((hour - now + (hour <= now ? 24 : 0)) / 24 * 120) }
    /// Runs until something is so, or the time is up.
    @discardableResult func until(_ t: Trial, _ seconds: Double, _ ok: () -> Bool) -> Bool { for _ in 0..<Int(seconds * 5) { if ok() { return true }; t.run(0.2) }; return ok() }

    func testVampireFeedsLeavesItsVictimPaleAndTurnsItAtTheThirdBite() { let t = Trial(), r = t.r; for k in 0..<24 { _ = person(t, 3 + Float(k % 6) * 0.8, 60 - Float(k / 6)) }
        let v = person(t, 30.5, 30, "Vlasta"), a = person(t, 30, 30, "Ada"); r.driven = [a, v]; r.setLaw("towns.found", false); t.wield("horror.bite", 34, 30, hit: .being(v)); XCTAssertNotNil(horror(t).veins[v]); dial(t, to: 20.1); t.run(0.5)
        // The two have met, far from witnesses, in a valley with enough
        // people for a court. Avoid a competing order between encounters.
        r.part(GoreDomain.self).count(r)
        for n in 1...3 { r.souls[v]![.blood] = 0.2; r.souls[v]!.rests = [:]; r.souls[a]!.statuses = [:]; r.renew(a); r.mend(a, 100); r.isBloodMoon = false
            _ = horror(t).pursue("horror.stalk", v, r)
            XCTAssertTrue((horror(t).bites[a]?.n ?? 0) >= n || horror(t).veins[a] != nil, "bite \(n)")
            XCTAssertTrue(r.isAlive(a), "a sip is not a murder"); XCTAssertGreaterThan(r.souls[v]![.blood], 0.8)
            if n < 3 { XCTAssertTrue(r.has(status: "pale", a)) }
        }
        r.driven = []
        XCTAssertTrue(r.has(a, "vampirism")); XCTAssertEqual(horror(t).veins[a]?.sire, v); XCTAssertNotEqual(r.souls[a]![.circle], 0); XCTAssertEqual(r.souls[a]![.circle], r.souls[v]![.circle], "one court")
        // The eldest falls: its youngest is well again.
        r.harm(v, 9999, .burn); t.run(2.5); XCTAssertFalse(r.has(a, "vampirism")); XCTAssertNil(horror(t).veins[a]) }

    func testDawnBurnsWhoeverStaysOutAndSparesWhoeverDigs() { let t = Trial(), r = t.r; let out = person(t, 20, 20, "Late"), down = person(t, 40, 40, "Early"); for id in [out, down] { r.gain(id, "vampirism") }; dial(t, to: 5.8); t.run(0.5); r.afflict(out, "snared", for: 200); t.run(3)
        XCTAssertTrue(r.isNight || r.people.being(out)!.health < 1 || r.has(status: "smouldering", out)); XCTAssertTrue(until(t, 60) { !r.isAlive(out) }, "the sun kills"); XCTAssertTrue(r.isAlive(down), "digger died"); XCTAssertTrue(horror(t).buried.contains(down), "not buried: \(r.souls[down]?.urge ?? "gone")"); XCTAssertTrue(r.people.being(down)!.isIndoors, "still exposed")
        dial(t, to: 20.1); r.souls[down]![.blood] = 0.9; XCTAssertTrue(until(t, 6) { r.people.being(down)?.isIndoors == false }, "and it gets up at night") }
    func testAnOldVampireLivesOffTheVillageForFiftyYears() throws {
        let t = Trial(seed: 91), r = t.r, h = horror(t)
        for law in Realm.lawBook { r.setLaw(law.id, ["hand.run.horror", "hand.run.body", "body.hunger"].contains(law.id)) }
        r.setAge(.blackout); r.ages.isHeld = true
        let town = r.found(.village, "Quiet Vale") { $0.middle = [30, 30] }
        let v = person(t, 30, 30, "Old Rose"); h.makeVampire(v, by: nil, r); h.veins[v]?.made = -80
        // Test one old, non-cruel vampire, not a succession of hungry neonates.
        r.souls[v]?.traits = ["vampirism", "peaceful"]; r.renew(v)
        var folk: [BodyID] = []
        for k in 0..<18 {
            let a = person(t, 26 + Float(k % 6) * 1.5, 28 + Float(k / 6) * 2)
            r.join(a, .village, town); r.gain(a, "peaceful"); folk.append(a)
        }
        // Isolate the hunt: a meal for the village at the start of each year.
        for _ in 0..<50 {
            for id in folk + [v] where r.isAlive(id) { r.part(BodyDomain.self).eat(id, .bread, r) }
            t.run(Realm.year)
        }
        let old = try XCTUnwrap(h.veins[v], "\(r.counts.filter { $0.key.hasPrefix("died") }); \(r.history.suffix(6).map { $0.text })"); XCTAssertTrue(r.isAlive(v)); XCTAssertGreaterThan(old.meals, 1)
        XCTAssertTrue(folk.contains { r.isAlive($0) && h.veins[$0] == nil })
        XCTAssertEqual(r.counts["died.drained", default: 0], 0, "Old Rose should not drain a villager to death")
    }
    func testAStarvingYoungVampireRisksWitnesses() {
        let t = Trial(), r = t.r, h = horror(t), v = person(t, 24, 20, "Young Rose")
        h.makeVampire(v, by: nil, r); dial(t, to: 21); r.souls[v]![.blood] = 0.01
        let a = person(t, 24.5, 20), b = person(t, 25, 21), c = person(t, 26, 21)
        r.harm(a, r.stats(a)[.health] * 0.9, .claw)
        for _ in 0..<10 where r.isAlive(a) { _ = h.pursue("horror.frenzy", v, r) }
        XCTAssertFalse(r.isAlive(a)); XCTAssertGreaterThan(h.suspects[v] ?? 0, 0)
        XCTAssertTrue(r.isAlive(b) && r.isAlive(c))
    }

    func testBlackoutLetsVampiresWalkByDay() { let t = Trial(), r = t.r, v = person(t, 20, 20); r.gain(v, "vampirism"); r.setAge(.blackout); dial(t, to: 12); for _ in 0..<12 { t.run(1); XCTAssertFalse(r.has(status: "smouldering", v), "the dark noon burnt it") }; XCTAssertGreaterThan(r.people.being(v)!.health, 0.9) }
    func testCureGivesThePersonBack() { let t = Trial(), r = t.r, v = person(t, 20, 20, "Vera"); t.wield("horror.bite", 20, 20, hit: .being(v)); t.run(2); r.turn(v, into: "vampire"); t.wield("horror.cure", 20, 20, hit: .being(v)); let cured = r.people.being(v)!.health; XCTAssertFalse(r.has(status: "smouldering", v)); t.run(3); XCTAssertEqual(r.souls[v]!.species, "human"); XCTAssertEqual(r.souls[v]!.name, "Vera"); XCTAssertFalse(r.has(v, "vampirism"))
        t.run(5); XCTAssertGreaterThanOrEqual(r.people.being(v)!.health, cured, "daylight is harmless again") }

    func testWerewolfTurnsAtFullMoonAndWakesAsItself() { let t = Trial(), r = t.r, w = person(t, 30, 30, "Wanda"), love = person(t, 31, 30, "Lou"), other = person(t, 38, 30, "Otto"); r.gain(w, "lycanthropy"); r.souls[w]!.lover = love; r.souls[w]!.job = "baker"; r.remember(w, Memory(event: .learned, other: nil, name: "bread", year: 0, weight: 1))
        r.nights = 1; dial(t, to: 20.1); t.run(4); XCTAssertEqual(r.souls[w]!.species, "human", "not at every night"); r.nights = 2; dial(t, to: 12); t.run(1); dial(t, to: 20.1); XCTAssertTrue(until(t, 4) { r.souls[w]?.species == "werewolf" })
        XCTAssertTrue(until(t, 40) { !r.isAlive(other) || r.people.being(other)!.health < 0.9 }, "somebody is bitten"); XCTAssertTrue(r.isAlive(love)); XCTAssertEqual(r.people.being(love)!.health, 1, accuracy: 0.01, "not its own love")
        dial(t, to: 5.9); XCTAssertTrue(until(t, 70) { r.souls[w]?.species == "human" }); t.run(1); let s = r.souls[w]!; XCTAssertEqual(s.name, "Wanda"); XCTAssertEqual(s.job, "baker"); XCTAssertTrue(s.memories.contains { $0.name == "bread" }); XCTAssertTrue(r.has(w, "lycanthropy")); XCTAssertTrue(r.has(status: "shoeless", w)) }

    func testHungerInTheColdMakesAWendigoAndFireEndsIt() { let t = Trial(), r = t.r; for i in 0..<r.land.tiles.count { r.land.edit(i) { $0.frost = 120; $0.heat = -60 } }; let cold = person(t, 12, 12, "Cole"), warm = person(t, 50, 50, "Warm"), dead = person(t, 12, 13), dead2 = person(t, 50, 51); for x in [dead, dead2] { r.harm(x, 9999, .hunger) }; for i in r.land.under([50, 50], Brush(radius: 3)) { r.land.edit(i) { $0.heat = 60; $0.frost = 0 } }
        r.tell(Tiding(.ate, cold, by: dead, at: [12, 12])); t.run(0.2); horror(t).hollow(warm, r); XCTAssertTrue(r.has(status: "hollow", cold)); r.people.order(warm, .stay); t.run(3); XCTAssertFalse(r.has(status: "hollow", warm), "a fire shuts the door"); XCTAssertTrue(until(t, 45) { r.souls[cold]?.species == "wendigo" }); XCTAssertEqual(r.souls[warm]!.species, "human")
        r.erase(warm); r.harm(cold, 9999, .claw); t.run(1); XCTAssertFalse(r.isAlive(cold)); XCTAssertTrue(until(t, 40) { r.isAlive(cold) && r.souls[cold]?.species == "wendigo" }, "a blade only annoys it"); r.harm(cold, 9999, .burn); t.run(40); XCTAssertFalse(r.isAlive(cold), "fire is an end") }

    func testFrightenedVillageSendsAHunterWhoFindsTheVampire() { let t = Trial(), r = t.r, v = r.found(.village, "Hollow") { $0.middle = [30, 30]; $0.goods = [.silicon: 6, .garlic: 2] }; var all: [BodyID] = []; for k in 0..<12 { let id = person(t, 28 + Float(k % 4), 28 + Float(k / 4), "P\(k)"); r.join(id, .village, v); all.append(id) }
        let m = person(t, 40, 30, "Mort"); r.gain(m, "vampirism"); t.run(1.5); horror(t).suspects[m] = 5; horror(t).frighten(v, 8, at: [38, 30], r); XCTAssertTrue(until(t, 8) { all.contains { r.has(status: "onthehunt", $0) } }); let h = all.first { r.has(status: "onthehunt", $0) }!; XCTAssertTrue(r.has(h, "hunter")); XCTAssertNotNil(r.souls[h]!.items[.weapon]); XCTAssertTrue(until(t, 90) { !r.isAlive(m) }, "found by day, under the floor"); XCTAssertLessThan(horror(t).dread(of: v), 8) }

    func testShapeshifterTakesALifeAndAMirrorEndsIt() { let t = Trial(), r = t.r, v = r.found(.village, "Hollow") { $0.middle = [30, 30] }, a = person(t, 30, 30, "Ada"); r.join(a, .village, v); let x = r.create("shapeshifter", at: [34, 30])!; XCTAssertTrue(until(t, 30) { horror(t).masks[x] != nil }); XCTAssertNil(r.souls[a]); XCTAssertEqual(r.souls[x]!.name, "Ada"); XCTAssertEqual(r.souls[x]![.village], v); XCTAssertFalse(r.has(x, tag: .monster), "nobody can tell")
        t.wield("horror.reveal", r.place(x)!.x, r.place(x)!.y, radius: 3); t.run(0.5); XCTAssertEqual(r.souls[x]!.species, "shapeshifter"); XCTAssertEqual(r.souls[x]![.village], 0) }
    func testEveryNightCreatureDoesSomethingAndHasALeash() { // Each alone with people and beasts: within a while something has happened to somebody, and it pauses after it.
        for k in ["ghoul", "hoppingVampire", "headlessRider", "scarecrow", "hag", "gorgon", "mothman", "plagueDoctor", "lich", "foxSpirit", "yeti", "fleshGolem", "krampus"] { let t = Trial(seed: 7), r = t.r; for law in Realm.lawBook where law.id.hasPrefix("hand.run.") && !["hand.run.horror", "hand.run.gore"].contains(law.id) { r.setLaw(law.id, false) }; if k == "krampus" { r.skip(11.2 / 12 * 60) }; for n in 0..<6 { let id = person(t, 26 + Float(n) * 2, 30, "P\(n)"); if k == "krampus" { r.gain(id, "greedy") } }; dial(t, to: 20.1); if k == "ghoul" { let d = person(t, 34, 34); r.harm(d, 9999, .hunger); t.run(6) }
            guard let m = r.create(k, at: [32, 33]) else { XCTFail("\(k) cannot be made"); continue }; XCTAssertTrue(until(t, 75) { horror(t).calm[m] != nil || r.souls[m] == nil }, "\(k) never did anything") } }

    func testUndoTakesTheBiteBack() { let t = Trial(), r = t.r, a = person(t, 20, 20); t.wield("horror.bite", 20, 20, hit: .being(a)); XCTAssertTrue(r.has(a, "vampirism")); _ = r.undo(); t.run(2); XCTAssertFalse(r.has(a, "vampirism")); XCTAssertNil(horror(t).veins[a]) }
    func testSavedNightGoesOn() throws { let t = Trial(), r = t.r, v = person(t, 20, 20, "Vlasta"), a = person(t, 22, 20, "Ada"); t.wield("horror.bite", 20, 20, hit: .being(v)); t.wield("horror.bite", 22, 20, from: .being(v), hit: .being(a)); t.run(8); let d = try r.saved(), (s, l) = try Realm.read(d); try r.open(s, l); t.run(2)
        let h = horror(t); XCTAssertEqual(h.veins.count, 2); let now = r.souls.first { $0.value.name == "Ada" }!.key; XCTAssertEqual(h.veins[now]?.sire.flatMap { r.souls[$0]?.name }, "Vlasta"); XCTAssertNotEqual(r.souls[now]![.circle], 0) }

    /// A provisioned village, isolated from unrelated disasters and spontaneous epidemics.
    /// Hunger, contagion, injuries, ageing and all the night visitors still run.
    func century(_ seed: UInt64) { let t = Trial(side: 72, seed: seed), r = t.r, v = r.part(TownsDomain.self).settle(nil, at: [36, 36], r)!; r.groups[v]!.name = "Hollow"; r.groups[v]!.goods = [.grain: 100, .wood: 100, .stone: 50]; for i in 0..<r.land.tiles.count { let x = i % 72, y = i / 72; r.land.edit(i) { $0.biome = x < 14 ? .reedmarsh : x > 58 ? .frostrack : y < 14 ? .nightGarden : y > 58 ? .fanDunes : .mosswood } }
        for law in ["sky.weather", "ruin.natural", "ruin.other", "gifts.outbreaks", "towns.migrants"] { r.setLaw(law, false) }
        func add() { let id = person(t, 26 + r.dice.roll() * 20, 26 + r.dice.roll() * 20, "N\(r.steps)"); r.join(id, .village, v); if r.dice.roll() < 0.2 { r.gain(id, "greedy") } }; for _ in 0..<50 { add() }; let made = person(t, 40, 40, "Vlasta"); r.gain(made, "vampirism"); r.gain(person(t, 30, 40, "Wanda"), "lycanthropy")
        var fewest = 99, seen = Set<String>(), nights = 0, hazards = HumanHazards()
        for month in 0..<1200 { if month % 12 == 0 { for i in stride(from: 0, to: r.land.tiles.count, by: 7) where !r.land[i].isBuilt && r.land[i].cover == .none && !r.land[i].soil.isSea && [.none, .grass, .bush, .fruit].contains(r.land[i].growth) { r.land.edit(i) { $0.growth = .bush; $0.stage = 200 } } }; for _ in 0..<Int(Realm.month * 30) { t.hamlet.walk(1 / 30); r.step(1.0 / 30); hazards.events(r) }; hazards.sample(r); let folk = r.souls.keys.filter { r.isAlive($0) && r.has($0, tag: .person) && r.has($0, tag: .living) && horror(t).veins[$0] == nil }.sorted(); fewest = min(fewest, folk.count); for id in r.souls.keys.sorted() where r.isAlive(id) { if r.has(id, tag: .monster) { seen.insert(r.souls[id]!.species) } }; if !horror(t).veins.isEmpty { nights += 1 }
            // Two children a year for ten people, as long as there is room.
            if folk.count < 90 { for _ in folk where r.dice.roll() < 0.2 / 12 { add() } } }
        hazards.report("hollow \(seed)")
        print("century \(seed): fewest \(fewest), kinds \(seen.sorted()), vampire months \(nights), tally \(r.counts.filter { $0.key.hasPrefix("died") })"); XCTAssertGreaterThan(nights, 0, "the initial vampire never appeared"); XCTAssertGreaterThan(seen.count, 4); hazards.checkDeaths() }
    func testCenturyOne() { century(1) }
    func testCenturyTwo() { century(2) }
    func testCenturyThree() { century(3) }
}

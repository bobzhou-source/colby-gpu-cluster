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
    func dial(_ t: Trial, to hour: Double) { let now = Double(t.r.hour); t.r.skip((hour - now + (hour <= now ? 24 : 0)) / 24 * Realm.day) }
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

    func testDawnBurnsWhoeverStaysOutAndSparesWhoeverDigs() { let t = Trial(), r = t.r; let out = person(t, 20, 20, "Late"), down = person(t, 40, 40, "Early"); for id in [out, down] { r.gain(id, "vampirism") }; dial(t, to: 4.5); t.run(0.5); r.afflict(out, "snared", for: 200); t.run(3)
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

/// What people do about the night: each test starts with a cause and waits for somebody to act on it. TEST DATA throughout.
final class NightFolkTests: XCTestCase {
    /// Only the night, the dead and whoever walks about; no weather, hunger, disasters or visitors.
    func quiet(_ seed: UInt64 = 1, visitors: Bool = false, hunters: Bool = false) -> Trial {
        let t = Trial(seed: seed)
        for law in Realm.lawBook where law.id.hasPrefix("hand.run.") && !["hand.run.horror", "hand.run.gore"].contains(law.id) { t.r.setLaw(law.id, false) }
        t.r.setLaw("horror.visitors", visitors); t.r.setLaw("horror.hunters", hunters); t.r.setLaw("gore.risen", visitors); return t
    }
    func person(_ t: Trial, _ x: Float, _ y: Float, _ name: String = "Ada", traits: Set<String> = []) -> BodyID { let id = t.r.create("human", at: [x, y]) { $0.name = name; $0.isGrown = true; $0.traits = traits }!; t.r.renew(id); return id }
    func village(_ t: Trial, _ n: Int, at m: SIMD2<Float> = [30, 30], goods: [Good: Int] = [:]) -> (Ref, [BodyID]) {
        let v = t.r.found(.village, "Hollow") { $0.middle = m; $0.goods = goods }
        return (v, (0..<n).map { k in let id = person(t, m.x - 2 + Float(k % 4), m.y - 2 + Float(k / 4), "P\(k)"); t.r.join(id, .village, v); return id })
    }
    func horror(_ t: Trial) -> HorrorDomain { t.r.part(HorrorDomain.self) }
    func gore(_ t: Trial) -> GoreDomain { t.r.part(GoreDomain.self) }
    func dial(_ t: Trial, to hour: Double) { let now = t.r.hour; t.r.skip((hour - now + (hour <= now ? 24 : 0)) / 24 * Realm.day) }
    @discardableResult func until(_ t: Trial, _ seconds: Double, _ ok: () -> Bool) -> Bool { for _ in 0..<Int(seconds * 5) { if ok() { return true }; t.run(0.2) }; return ok() }
    func said(_ t: Trial, _ words: String) -> Bool { t.r.history.contains { $0.text.contains(words) } }

    func testACruelManNobodyBuriedGetsUpAsAVampire() {
        let t = quiet(visitors: true), r = t.r, cruel = person(t, 20, 20, "Grim", traits: ["bloodthirsty"]), kind = person(t, 50, 50, "Mild")
        r.harm(cruel, 9999, .hunger); r.harm(kind, 9999, .hunger)
        XCTAssertTrue(until(t, 60) { horror(t).veins[cruel] != nil }); XCTAssertNil(horror(t).veins[kind]); XCTAssertTrue(said(t, "Nobody got round to burying"))
    }
    func testNobodyBecomesAVampireForNoReason() {
        let t = quiet(visitors: true), r = t.r; for k in 0..<20 { _ = person(t, 20 + Float(k % 5) * 4, 20 + Float(k / 5) * 4, "P\(k)") }
        t.run(Realm.year * 5); XCTAssertTrue(horror(t).veins.isEmpty); XCTAssertFalse(said(t, "became a vampire")); XCTAssertFalse(r.souls.values.contains { $0.traits.contains("lycanthropy") })
    }
    func testAVampireLeavesDustAndNoBody() {
        let t = quiet(), r = t.r, v = person(t, 30, 30, "Vlasta"); r.gain(v, "vampirism"); t.run(1.5); r.harm(v, 9999, .burn)
        XCTAssertTrue(until(t, 5) { r.souls[v] == nil }); XCTAssertTrue(gore(t).remains.isEmpty)
    }

    func testTheSecondTimeTheVillageBurnsTheWendigo() {
        let t = quiet(), r = t.r, (v, all) = village(t, 6), w = r.create("wendigo", at: [35, 30])!
        r.harm(w, 9999, .claw, by: all[0]); XCTAssertTrue(until(t, 40) { r.isAlive(w) }, "a blade only annoys it"); XCTAssertTrue(horror(t).knows(v, "night.fire", r), "nobody drew a conclusion")
        r.harm(w, 9999, .claw, by: all[0]); XCTAssertTrue(until(t, 60) { r.souls[w] == nil }, "nobody lit a fire"); t.run(40)
        XCTAssertFalse(r.souls.values.contains { $0.species == "wendigo" })
    }
    func testTheSoulcaseIsLookedForFoundAndBroken() {
        let t = quiet(), r = t.r, h = horror(t), (v, all) = village(t, 6), first = r.create("lich", at: [36, 30])!
        XCTAssertTrue(until(t, 5) { h.boxes[first] != nil }); guard let box = h.boxes[first] else { return }
        func back() -> BodyID? { r.souls.keys.first { r.souls[$0]!.species == "lich" && r.isAlive($0) } }
        r.harm(first, 9999, .claw, by: all[0]); XCTAssertTrue(until(t, 80) { back() != nil }, "the box brings it back"); XCTAssertTrue(h.knows(v, "night.box", r))
        if let second = back() { r.harm(second, 9999, .claw, by: all[0]) }; h.send(all[0], v, r)
        XCTAssertTrue(until(t, 75) { r.items[box] == nil }, "nobody found it"); t.run(70); XCTAssertNil(back())
    }

    func testAFrightenedVillageIsHomeBeforeDarkAndKeepsAWatch() {
        let t = quiet(), r = t.r, v = r.found(.village, "Hollow") { $0.middle = [30, 30] }; var all: [BodyID] = []
        for k in 0..<8 { let a = Float(k) * .pi / 4, id = person(t, 30 + cos(a) * 8, 30 + sin(a) * 8, "P\(k)"); r.join(id, .village, v); all.append(id) }
        horror(t).frighten(v, 2, at: [40, 30], r); dial(t, to: 16.9)
        XCTAssertTrue(until(t, 5) { all.contains { r.has(status: "sentry", $0) } }, "nobody keeps watch"); let others = all.filter { r.has(status: "shuttered", $0) }; XCTAssertEqual(others.count, 7)
        XCTAssertTrue(until(t, 20) { others.allSatisfy { simd_distance(r.place($0)!, [30, 30]) < 5 } }, "somebody is still out")
        XCTAssertTrue(all.contains { r.souls[$0]!.urge == "horror.guard" })
        dial(t, to: 5.9); t.run(3); XCTAssertFalse(all.contains { r.has(status: "shuttered", $0) || r.has(status: "sentry", $0) }, "the morning ends it")
    }
    func testACalmVillageStaysOutInTheEvening() {
        let t = quiet(), r = t.r, (_, all) = village(t, 8); dial(t, to: 16.9); t.run(5); XCTAssertFalse(all.contains { r.has(status: "shuttered", $0) || r.has(status: "sentry", $0) })
    }

    func testAnExposedVampireLosesOfficeAndHomeAndIsFetchedBackByLove() {
        let t = quiet(), r = t.r, (v, all) = village(t, 6, goods: [.garlic: 4]), m = all[0], love = all[1]; r.souls[all[2]]!.job = "healer"
        r.souls[m]!.lover = love; r.souls[love]!.lover = m; r.souls[love]!.feelings[m] = 0.9; r.souls[m]!.feelings[love] = 0.9
        r.groups[v]!.leader = m; r.souls[m]!.office = "leader"; r.gain(m, "vampirism"); r.souls[m]![.blood] = 1; r.afflict(m, "unmasked", for: 240)
        XCTAssertTrue(until(t, 4) { r.souls[m]![.village] == 0 }, "nobody minds"); XCTAssertEqual(r.souls[m]!.office, ""); XCTAssertTrue(r.has(status: "driven", m)); XCTAssertTrue(r.has(status: "seeking", love))
        XCTAssertTrue(until(t, 90) { r.souls[m]?.traits.contains("vampirism") == false }, "no cure came"); XCTAssertTrue(r.isAlive(m)); XCTAssertEqual(r.souls[m]![.village], v, "and home again")
    }
    func testABittenNeighbourAsksTheHealer() {
        let t = quiet(), r = t.r, h = horror(t), (_, all) = village(t, 6, goods: [.herbs: 3]), a = all[0]; r.souls[all[3]]!.job = "healer"
        h.bites[a] = HorrorDomain.Bites(n: 2, by: nil); r.afflict(a, "bitten", for: 300); h.marks(r); XCTAssertTrue(r.has(status: "seeking", a))
        XCTAssertTrue(until(t, 60) { !r.has(status: "bitten", a) }); XCTAssertNil(h.bites[a]); XCTAssertTrue(said(t, "reached for the strong jar"))
    }
    func testAHunterOnABloodTrailLeavesTheCattleAlone() {
        let t = quiet(), r = t.r, h = person(t, 30, 30, "Hunt", traits: ["hunter"]), cow = r.create("cow", at: [30.6, 30])!; r.afflict(cow, "bleeding", for: 200)
        t.wield("gore.blood", 30, 30, radius: 1); XCTAssertTrue(r.has(status: "scenting", h)); let before = r.people.being(cow)!.health
        for _ in 0..<12 { _ = gore(t).pursue("gore.follow", h, r) }; XCTAssertEqual(r.people.being(cow)!.health, before)
    }

    func testTheShapeshiftersVictimIsSearchedForFoundAndBuried() {
        let t = quiet(), r = t.r, ada = person(t, 20, 30, "Ada"), ben = person(t, 45, 30, "Ben"); r.souls[ben]!.lover = ada; r.souls[ada]!.lover = ben
        let x = r.create("shapeshifter", at: [18, 30])!; XCTAssertTrue(until(t, 30) { horror(t).masks[x] != nil }); XCTAssertEqual(horror(t).folk.lost.count, 1)
        let p = r.place(x)!; t.wield("horror.reveal", p.x, p.y, radius: 3); XCTAssertTrue(r.has(status: "searching", ben)); r.erase(x)
        XCTAssertTrue(until(t, 120) { horror(t).folk.lost.isEmpty }, "nobody found her"); XCTAssertTrue(r.has(status: "mourning", ben)); XCTAssertTrue(until(t, 60) { gore(t).graves.values.contains { $0.name == "Ada" } })
    }
    func testAWerewolfThatKnowsTiesItselfUp() {
        let t = quiet(), r = t.r, w = person(t, 30, 30, "Wanda"), other = person(t, 36, 30, "Otto"); r.gain(w, "lycanthropy"); horror(t).folk.aware[w] = 2; r.nights = 2; dial(t, to: 16.9)
        XCTAssertTrue(until(t, 7) { r.has(status: "tethered", w) }); XCTAssertTrue(until(t, 10) { r.souls[w]!.species == "werewolf" }); t.run(12); XCTAssertEqual(r.people.being(other)!.health, 1, accuracy: 0.01)
        XCTAssertTrue(until(t, 30) { r.souls[w]!.species == "human" }); t.run(0.5); XCTAssertFalse(r.has(status: "tethered", w)); XCTAssertFalse(r.has(status: "shoeless", w), "the boots stayed on")
    }

    func testAMournersGhostRestsOnceTheBodyIsBuried() {
        // A ghost is one of the dead that may rise, and `quiet` forbids those.
        let t = quiet(), r = t.r, a = person(t, 30, 30, "Ada"); r.setLaw("gore.risen", true); r.afflict(a, "mourning", for: 200); r.harm(a, 9999, .hunger)
        func crying() -> Bool { r.souls.values.contains { $0.species == "banshee" } }
        XCTAssertTrue(until(t, 2) { crying() }); t.run(12); XCTAssertTrue(crying(), "not before the burial"); t.wield("gore.bury", 30, 30, radius: 1); XCTAssertTrue(until(t, 12) { !crying() })
    }
    /// Casts until it works once; the caster is rested each time.
    func encore(_ t: Trial, by a: BodyID) { let was = t.r.tally["spell.skeleton"] ?? 0; for _ in 0..<60 where (t.r.tally["spell.skeleton"] ?? 0) == was { t.r.cure(a, "spent"); t.r.souls[a]!.spark = 1; _ = t.r.part(GiftsDomain.self).cast("skeleton", by: a, on: nil, t.r) }; XCTAssertGreaterThan(t.r.tally["spell.skeleton"] ?? 0, was) }
    func testTheDeadAreAskedBackOnceAndDoNotAskOthers() {
        let t = quiet(), r = t.r, a = person(t, 20, 20, "Ada"), b = person(t, 22, 20, "Ben"), v = r.found(.village, "Hollow") { $0.middle = [20, 20] }, faith = r.found(.religion, "The Second Shift")
        for x in [a, b] { r.join(x, .village, v) }; r.join(a, .religion, faith); r.harm(b, 9999, .claw); t.run(0.2); encore(t, by: a)
        XCTAssertTrue(r.isAlive(b)); XCTAssertEqual(r.souls[b]!.species, "skeleton"); XCTAssertEqual(horror(t).risen[b]?.master, a); XCTAssertEqual(r.souls[b]![.village], 0, "not a neighbour"); XCTAssertEqual(r.souls[b]![.religion], 0, "nor a believer")
        let c = person(t, 21, 21, "Cleo"); r.harm(c, 9999, .claw); t.run(0.2); encore(t, by: b); XCTAssertFalse(r.isAlive(c), "a skeleton raised somebody"); r.erase(c)
        r.harm(b, 9999, .claw); t.run(0.2); encore(t, by: a); XCTAssertFalse(r.isAlive(b), "twice")
    }
    func testVampiresWithoutASireShareTheVillageAndItsWatch() {
        let t = quiet(), r = t.r, h = horror(t); r.setAge(.blackout)
        let v = r.found(.village, "Hollow") { $0.middle = [30, 30] }, a = person(t, 30, 30, "Ada"), b = person(t, 31, 30, "Ben"), far = person(t, 55, 55, "Cleo")
        for x in [a, b] { r.join(x, .village, v) }; for x in [a, b, far] { h.makeVampire(x, by: nil, r) }; h.veins[b]?.made = -5
        XCTAssertEqual(r.souls[a]?[.circle], 0); r.tell(Tiding(.year)); t.run(0.2)
        let court = r.souls[a]![.circle]; XCTAssertEqual(r.groups[court]?.text, "court"); XCTAssertEqual(r.souls[b]?[.circle], court); XCTAssertEqual(r.groups[court]?.leader, b); XCTAssertEqual(r.souls[far]?[.circle], 0, "nobody invited her")
        let z = r.create("zombie", at: r.place(a)! + [2, 0])!
        XCTAssertTrue(until(t, 5) { [a, b].contains { r.souls[$0]?.urge == "horror.watch" } }, "nobody guards the larder")
        r.erase(z); r.harm(b, 9999, .burn); t.run(0.5)
        XCTAssertNotNil(h.veins[a], "not of his blood, so not cured by his end"); XCTAssertEqual(r.groups[court]?.leader, a)
    }
    func testTheRedMoonGetsItsPage() {
        XCTAssertTrue(Lore.all(.event).allSatisfy { Event(rawValue: $0.id) != nil }, "a page for something that never happens")
        let t = Trial(), r = t.r, tales = r.part(TalesDomain.self); XCTAssertFalse(tales.found.contains("event.bloodMoon"))
        r.tell(Tiding(.bloodMoon)); t.run(0.2); XCTAssertTrue(tales.found.contains("event.bloodMoon"))
    }
    func testWhoeverFindsTheSoulcaseWearsIt() {
        let t = quiet(), r = t.r, gifts = r.part(GiftsDomain.self), a = person(t, 30, 30), box = horror(t).box(at: [30, 30], r)
        r.items[box]!.holder = .ground(r.land.index([30, 30])!); gifts.tidy(r)
        for _ in 0..<20 where r.souls[a]?.items[.amulet] != box { _ = gifts.pursue("gifts.equip", a, r) }
        XCTAssertEqual(r.souls[a]?.items[.amulet], box, "gold, and nobody wants it"); XCTAssertTrue(r.sources(a).contains { $0.0.key == "item.soulcase" }, "it does not whisper")
    }
    func testSkeletonsOfOneBandKeepThePeace() {
        let t = quiet(), r = t.r, a = person(t, 30, 30, "Ada"), x = r.create("skeleton", at: [31, 30])!, y = r.create("skeleton", at: [30, 31])!; for s in [x, y] { horror(t).bind(s, to: a, at: [30, 30], r) }
        for _ in 0..<8 { r.harm(x, 2, .claw, by: y) }; XCTAssertLessThan(r.people.being(x)!.health, 1); t.run(0.2); XCTAssertNil(horror(t).risen[x]?.foe)
        let guardID = r.create("skeleton", at: [50, 50])!, other = r.create("skeleton", at: [51, 50]) { $0.traits.insert("greedy") }!; r.renew(other); XCTAssertTrue(r.has(other, tag: .thief)); t.run(5)
        XCTAssertEqual(r.people.being(guardID)!.health, 1, accuracy: 0.01); XCTAssertEqual(r.people.being(other)!.health, 1, accuracy: 0.01)
    }
    func testTheChronicleKnowsOnlyTheDeadWithANameOrAFriend() {
        let t = quiet(), r = t.r, nobody = r.create("skeleton", at: [10, 10])!, bram = r.create("skeleton", at: [30, 30]) { $0.name = "Bram" }!, pet = r.create("skeleton", at: [50, 50]) { $0.isFavourite = true }!
        for x in [nobody, bram, pet] { r.souls[x]!.kills = 50; r.souls[x]!.traits.remove("dim") }; t.run(1.5)
        for x in [nobody, bram, pet] { XCTAssertEqual(horror(t).risen[x]?.stage, 1) }
        XCTAssertEqual(r.history.filter { $0.text.contains("Has learnt about fire") }.map(\.subject), [.being(bram), .being(pet)])
    }
    func testTheRidersVictimDoesNotBecomeTheNextRider() {
        let t = quiet(visitors: true), r = t.r, a = person(t, 15, 15, "Ada"); for k in 0..<9 { _ = person(t, 50 + Float(k % 3), 50 + Float(k / 3), "P\(k)") }
        let x = r.create("headlessRider", at: [16, 15])!; r.harm(a, 9999, .claw, by: x); gore(t).cut(a, .head, by: x, r); r.erase(x)
        t.run(Realm.day * 1.5); XCTAssertFalse(r.souls.values.contains { $0.species == "headlessRider" })
    }
    func testALoneWatchmanDoesNotFightTheRider() {
        let t = quiet(hunters: true), r = t.r, (v, all) = village(t, 8); horror(t).frighten(v, 1.5, at: [40, 30], r); dial(t, to: 16.9)
        XCTAssertTrue(until(t, 5) { all.contains { r.has(status: "sentry", $0) && r.souls[$0]!.urge == "horror.guard" } }, "nobody keeps watch")
        guard let w = all.first(where: { r.has(status: "sentry", $0) }), let p = r.place(w) else { return XCTFail("no watchman") }
        dial(t, to: 20.5); _ = r.create("headlessRider", at: p + [8, 0])
        XCTAssertTrue(until(t, 3) { r.has(status: "shuttered", w) }, "stayed out there alone"); XCTAssertFalse(r.has(status: "onthehunt", w)); XCTAssertTrue(said(t, "under the bed"))
    }
    func testABodyIsNotLostWhereNobodyCanDig() {
        let t = quiet(), r = t.r, far = person(t, 20, 20, "Far"), near = person(t, 45, 45, "Near")
        for i in r.land.under([20, 20], Brush(radius: 6)) + r.land.under([45, 45], Brush(radius: 1)) { r.land.edit(i) { $0.soil = .ocean } }
        r.harm(far, 9999, .hunger); r.harm(near, 9999, .hunger); t.run(0.2); t.wield("gore.bury", 20, 20, radius: 1); t.wield("gore.bury", 45, 45, radius: 1)
        XCTAssertEqual(gore(t).remains.map(\.name), ["Far"]); XCTAssertEqual(gore(t).graves.values.map(\.name), ["Near"])
    }
}

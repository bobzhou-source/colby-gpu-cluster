import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class GiftsTests: XCTestCase {
    private func gifts(_ t: Trial) -> GiftsDomain { t.r.part(GiftsDomain.self) }
    private func human(_ t: Trial, _ x: Float, _ y: Float, _ shape: ((inout Soul) -> Void)? = nil) -> BodyID { t.r.create("human", at: [x, y], shape: shape)! }
    private func health(_ t: Trial, _ id: BodyID) -> Float { t.hamlet.being(id)?.health ?? 0 }
    private func village(_ t: Trial, _ all: [BodyID], _ goods: [Good: Int] = [:]) -> Ref { let v = t.r.found(.village, "Rackham", by: all[0]) { $0.middle = [20, 20]; $0.goods = goods }; for a in all { t.r.join(a, .village, v) }; return v }

    // Exercise the Gifts decisions without unrelated coronations, taxation, gene rolls or town jobs.
    private func workshop(_ seed: UInt64 = 1) -> Trial {
        let t = Trial(seed: seed)
        for law in Realm.lawBook where law.id.hasPrefix("hand.run.") && law.id != "hand.run.gifts" { t.r.setLaw(law.id, false) }
        return t
    }

    // MARK: Statuses
    func testEveryStatusBeginsShowsAndEnds() { for e in Lore.all(.status) { let t = workshop(), a = human(t, 20, 20); t.r.afflict(a, e.id, for: 1.5); XCTAssertTrue(t.r.has(status: e.id, a), e.id); XCTAssertTrue(e.tags.all.allSatisfy { t.r.has(a, tag: $0) }, "\(e.id) shows its tags")
        // Whatever is still there after its time was caught again, by nobody: there is nobody.
        t.r.people.heal(a, 1); t.run(4); XCTAssertFalse(t.r.has(status: e.id, a), "\(e.id) must end") } }
    func testWhatStatusesDo() { func after(_ s: String, _ seconds: Double = 3) -> (Trial, BodyID) { let t = workshop(), a = human(t, 20, 20); if s == "starving" { t.r.souls[a]![.food] = 0 }; if s == "burning" { t.r.afflict(a, "stunned", for: 5) }; t.r.afflict(a, s, for: 60); t.run(seconds); return (t, a) }
        for s in ["poisoned", "burning", "sick", "starving", "coughing", "feverish", "infected"] { let (t, a) = after(s); XCTAssertLessThan(health(t, a), 0.999, "\(s) costs health") }
        for (s, isFaster) in [("hasty", true), ("frozen", false), ("slowed", false), ("cursed", false), ("sick", false)] { let (t, a) = after(s, 0.1); XCTAssertEqual(t.r.stats(a)[.pace] > 1, isFaster, "\(s) changes the pace") }
        for s in ["stunned", "frozen"] { let (t, a) = after(s, 1); XCTAssertEqual(t.hamlet.bodies[Int(a.index)].errand, .stay, "\(s) holds him") }
        do { let (t, a) = after("asleep", 1); XCTAssertEqual(t.hamlet.bodies[Int(a.index)].errand, .sleep) }
        do { let (t, a) = after("confused", 3); XCTAssertGreaterThan(simd_distance(t.r.place(a)!, [20, 20]), 0.2, "staggers") }
        do { let (t, a) = after("shielded", 1); t.r.harm(a, 50, .blast); XCTAssertEqual(health(t, a), 1, "nothing gets through a bubble") } }
    func testTheFrightenedRunAndTheRavingAttack() { let t = workshop(), a = human(t, 20, 20), b = human(t, 21, 20); t.r.harm(a, 5, .claw, by: b); t.r.afflict(a, "afraid", for: 5)
        // The attacker gives chase. Check the lead gained while afraid, not the
        // old sprint speed: the runner must outpace a moving pursuer.
        t.run(4)
        XCTAssertLessThan(t.r.place(a)!.x, 17)
        XCTAssertGreaterThan(simd_distance(t.r.place(a)!, t.r.place(b)!), 3)
        let u = Trial(), c = human(u, 20, 20), d = human(u, 22, 20); u.r.afflict(c, "mad", for: 20); u.run(8); XCTAssertLessThan(health(u, d), 1, "the raving strike the nearest") }
    func testSomeoneOnFireRunsToWater() { let t = Trial(), a = human(t, 20, 20); for i in t.r.land.under([25, 20], Brush(radius: 1)) { t.r.land.edit(i) { $0.soil = .shallows; $0.rise = -1; $0.water = 85 } }; t.r.afflict(a, "burning", for: 30); t.run(6); XCTAssertFalse(t.r.has(status: "burning", a)); XCTAssertTrue(t.r.has(status: "wet", a)); XCTAssertTrue(t.r.isAlive(a)) }

    // MARK: Things
    func testASwordChangesFightsAndWearsOut() throws { let t = workshop(), g = gifts(t), a = human(t, 20, 20), b = human(t, 20.5, 20); t.r.driven = [a, b]; let bare = t.r.stats(a)[.damage], punch = t.hamlet.bodies[Int(a.index)].tuning.strength
        let k = try XCTUnwrap(g.forge("sword", of: "cobalt", for: .being(a), t.r)); t.run(1.2); XCTAssertGreaterThan(t.r.stats(a)[.damage], bare + 10); XCTAssertGreaterThan(t.hamlet.bodies[Int(a.index)].tuning.strength, punch * 1.8, "the crowd strikes harder too")
        for _ in 0..<200 { t.r.people.heal(b, 1); t.r.harm(b, 1, .claw, by: a); t.run(0.04) }; XCTAssertEqual(t.r.items[k]?.wear, 0); XCTAssertEqual(t.r.stats(a)[.damage], bare, "a broken sword is a stick with a history")
        let v = village(t, [a], [.cobalt: 1]); XCTAssertTrue(g.repair(by: a, village: v, t.r)); XCTAssertEqual(t.r.items[k]?.wear, 1); XCTAssertGreaterThan(t.r.stats(a)[.damage], bare); XCTAssertEqual(t.r.groups[v]?.goods[.cobalt], 0) }
    func testArmourTakesTheEdgeOff() { let t = Trial(), a = human(t, 20, 20), b = human(t, 40, 40); gifts(t).forge("armour", of: "starmetal", for: .being(a), t.r); t.r.harm(a, 30, .blast); t.r.harm(b, 30, .blast); XCTAssertGreaterThan(health(t, a), health(t, b) + 0.05); XCTAssertEqual(t.r.stats(a)[.damage], t.r.stats(b)[.damage], "armour hits nobody") }
    func testBurningAndVenomousBladesDoWhatTheySay() { for (q, s) in [("burning", "burning"), ("venomous", "poisoned"), ("sticky", "slowed"), ("freezing", "frozen")] { let t = Trial(), a = human(t, 20, 20), b = human(t, 20.5, 20); gifts(t).forge("sword", of: "copper", for: .being(a), qualities: [q: 1], t.r); var seen = false
        for _ in 0..<60 { t.r.people.heal(b, 1); t.r.harm(b, 1, .claw, by: a); t.run(0.1); seen = seen || t.r.has(status: s, b) }; XCTAssertTrue(seen, q) } }
    func testALegendSurvivesItsOwner() throws { let t = Trial(), g = gifts(t), a = human(t, 20, 20), k = try XCTUnwrap(g.forge("hammer", of: "moonstone", for: .being(a), qualities: ["heavy": 5], t.r)), plain = try XCTUnwrap(g.forge("boots", of: "leather", for: .being(a), t.r)); let name = t.r.items[k]!.name; XCTAssertTrue(name.hasPrefix("The "), name)
        t.r.harm(a, 9999, .crush); t.run(1); t.r.erase(a); t.run(300); XCTAssertEqual(t.r.items[k]?.name, name); guard case .ground? = t.r.items[k]?.holder else { return XCTFail("it lies where he fell") }; XCTAssertLessThan(t.r.items[plain]?.wear ?? 0, 0.5, "the rain is at the boots")
        // Somebody finds it, and it keeps its story.
        let b = human(t, 21, 20); t.run(40); XCTAssertEqual(t.r.souls[b]?.items[.weapon], k); XCTAssertEqual(t.r.items[k]?.past.count, 2)
        // Gone in an instant, without dying: still there.
        t.r.erase(b); t.run(2); XCTAssertNotNil(t.r.items[k]) }
    func testTheKillerTakesWhatIsBetter() { let t = Trial(), g = gifts(t), a = human(t, 20, 20), b = human(t, 20.5, 20); let good = g.forge("axe", of: "gold", for: .being(b), t.r)!; g.forge("axe", of: "twig", for: .being(a), t.r); t.r.harm(b, 9999, .claw, by: a); t.run(1); XCTAssertEqual(t.r.souls[a]?.items[.weapon], good); XCTAssertEqual(t.r.items[good]?.kills, 0) }
    func testAVillageArmsItself() { let t = workshop(), all = (0..<4).map { human(t, 19 + Float($0), 20) }, v = village(t, all, [.brass: 60, .glass: 6]); t.run(400); let made = t.r.items.values.filter { $0.material == "brass" }; XCTAssertGreaterThan(made.count, 6); XCTAssertLessThan(t.r.groups[v]!.goods[.brass]!, 60, "it is paid for"); XCTAssertTrue(all.allSatisfy { t.r.souls[$0]?.items[.weapon] != nil }, "everybody is armed"); XCTAssertTrue(made.contains { !$0.maker.isEmpty || t.r.souls[all[0]]!.name.isEmpty }) }
    func testAThiefTakesAndTheOwnerMinds() { var stolen = 0; for seed in 1...6 { let t = workshop(UInt64(seed)), a = human(t, 20, 20) { $0.traits = ["greedy"] }, b = human(t, 23, 20) { $0.money = 100 }; for _ in 0..<1800 { t.r.step(1.0 / 30); if t.r.counts["thefts"] != nil { break }; t.hamlet.walk(1 / 30) }; if t.r.counts["thefts"] != nil { stolen += 1; XCTAssertGreaterThan(t.r.souls[a]!.money, 0); XCTAssertEqual(t.r.souls[b]!.money, 100 - t.r.souls[a]!.money - t.r.souls[a]!.loot, "coins only change hands"); XCTAssertLessThan(t.r.souls[b]!.feelings[a] ?? 0, 0) } }; XCTAssertGreaterThan(stolen, 0) }
    func testPresentsMakeFriends() throws {
        let t = workshop(), b = human(t, 22, 20), a = human(t, 20, 20) { $0.money = 50; $0.lover = b }
        t.r.afflict(a, "inlove", for: 400); t.run(300)
        let recipient = try XCTUnwrap(t.r.souls[b])
        XCTAssertGreaterThan(t.r.counts["presents"] ?? 0, 0)
        XCTAssertGreaterThan(recipient.money, 0); XCTAssertGreaterThan(t.r.regard(b, a), 0.2)
    }

    // MARK: Moves
    func testMovesTurnBlowsAside() { func lost(_ moves: Set<String>, _ c: Wound) -> Float { let t = workshop(), a = human(t, 20, 20) { $0.spells = moves; $0.level = 20 }, b = human(t, 21, 20); t.r.driven = [a, b]; var sum: Float = 0; for _ in 0..<60 { t.r.people.heal(a, 1); t.r.people.heal(b, 1); t.r.cure(a, "winded"); t.r.souls[a]!.puff = 1; t.r.harm(a, 10, c, by: b); sum += 1 - health(t, a); t.run(0.5); t.r.people.place(a, at: [20, 20, 0]) }; return sum }
        let plain = lost([], .claw); XCTAssertLessThan(lost(["dodge"], .claw), plain * 0.9); XCTAssertLessThan(lost(["block"], .claw), plain * 0.9); XCTAssertLessThan(lost(["deflect"], .bullet), lost([], .bullet) * 0.9) }
    func testFightersUseWhatTheyKnow() {
        // Leave both fighters in range even after half a second of closing on each other.
        for move in ["dash", "throwstone", "throwtorch"] {
            let t = workshop(), a = human(t, 20, 20) { $0.spells = [move]; $0.level = 30 }, b = human(t, 25.75, 20)
            for _ in 0..<40 {
                // Fire is for enemies to the death, never for a quarrel.
                if move == "throwtorch" { t.r.souls[a]!.feelings[b] = -1 }
                t.r.people.heal(a, 1); t.r.people.heal(b, 1); t.r.harm(b, 1, .claw, by: a)
                t.r.people.place(a, at: [20, 20, 0]); t.r.people.place(b, at: [25.75, 20, 0]); t.run(0.5)
            }
            XCTAssertGreaterThan(t.r.tally["move." + move] ?? 0, 0, move)
            if move == "throwstone" { XCTAssertTrue(t.hamlet.shots.contains { $0.0 == .stone }) }
            if move == "throwtorch" { XCTAssertTrue(t.hamlet.shots.contains { $0.0 == .fireball }) }
        }
    }
    func testTrainingTeaches() throws {
        let t = workshop(), a = human(t, 20, 20); _ = village(t, [a])
        t.run(1500)
        XCTAssertGreaterThan(t.r.tally["urge.gifts.train"] ?? 0, 0)
        let fighter = try XCTUnwrap(t.r.build(a))
        XCTAssertTrue(Moves.trained.contains { fighter.arts.contains($0) }, "somebody who trains for 25 years learns a move")
    }

    // MARK: Spells
    /// Casts until it works; the caster is rested each time.
    private func cast(_ s: String, _ t: Trial, _ a: BodyID, on b: BodyID?, wait: Double = 1) { let was = t.r.tally["spell." + s] ?? 0; for _ in 0..<40 where (t.r.tally["spell." + s] ?? 0) == was { t.r.cure(a, "spent"); t.r.souls[a]!.spark = 1; XCTAssertTrue(gifts(t).cast(s, by: a, on: b, t.r), s) }; t.run(wait) }
    func testEachSpellDoesWhatItSays() { func scene(_ d: Float = 3) -> (Trial, BodyID, BodyID) { let t = Trial(), a = human(t, 20, 20) { $0.spells = Set(Spells.all.keys) }, b = human(t, 20 + d, 20); return (t, a, b) }
        for (s, status) in [("fire", "burning"), ("curse", "cursed"), ("silence", "silenced"), ("frost", "frozen"), ("snare", "slowed")] { let (t, a, b) = scene(); cast(s, t, a, on: b); XCTAssertTrue(t.r.has(status: status, b), s); XCTAssertFalse(t.r.has(status: status, a), "\(s) must not hit the caster"); XCTAssertLessThan(t.r.regard(b, a), 0, "and is not forgiven") }
        do { let (t, a, b) = scene(); cast("lightning", t, a, on: b); XCTAssertLessThan(health(t, b), 0.85) }
        do { let (t, a, b) = scene(); cast("shield", t, a, on: nil, wait: 0.2); t.r.harm(a, 50, .claw, by: b); XCTAssertEqual(health(t, a), 1) }
        do { let (t, a, b) = scene(1.5); t.r.people.hurt(a, 0.5, push: .zero, cause: .claw); t.r.people.hurt(b, 0.5, push: .zero, cause: .claw); cast("bloodrain", t, a, on: nil, wait: 0.1); XCTAssertGreaterThan(health(t, a), 0.7); XCTAssertGreaterThan(health(t, b), 0.55) }
        do { let (t, a, b) = scene(); t.r.afflict(b, "sick", for: 80); cast("cure", t, a, on: b, wait: 0.1); XCTAssertFalse(t.r.has(status: "sick", b)); XCTAssertTrue(t.r.has(b, "immune-sick")); XCTAssertGreaterThan(t.r.regard(b, a), 0) }
        do { let (t, a, _) = scene(); cast("teleport", t, a, on: nil, wait: 0); XCTAssertGreaterThan(simd_distance(t.r.place(a)!, [20, 20]), 3) }
        do { let (t, a, b) = scene(2); cast("tornado", t, a, on: b, wait: 0); XCTAssertGreaterThan(t.hamlet.being(b)!.velocity.z, 1); XCTAssertEqual(t.hamlet.being(a)!.velocity.z, 0) }
        do { let (t, a, _) = scene(); for i in t.r.land.under([20, 20], Brush(radius: 3)) { t.r.land.edit(i) { $0.biome = .none; $0.growth = .none } }; cast("grass", t, a, on: nil, wait: 0); let i = t.r.land.index([20, 20])!; XCTAssertNotEqual(t.r.land[i].biome, .none); XCTAssertEqual(t.r.land[i].growth, .grass)
            for _ in 0..<4 { cast("seedlings", t, a, on: nil, wait: 0) }; XCTAssertTrue(t.r.land.under([20, 20], Brush(radius: 1)).contains { [.tree, .flower].contains(t.r.land[$0].growth) }) }
        do { let (t, a, b) = scene(2); t.r.harm(b, 9999, .claw); t.run(0.2); XCTAssertFalse(t.r.isAlive(b)); cast("skeleton", t, a, on: nil); XCTAssertTrue(t.r.isAlive(b)); XCTAssertTrue(t.r.has(b, tag: .undead)); XCTAssertGreaterThan(t.r.regard(b, a), 0.5, "it serves the caster") }
        do { let (t, a, b) = scene(2); t.r.afflict(b, "encore", for: 60); cast("lamp", t, a, on: nil); XCTAssertLessThan(health(t, b), 0.9, "the undead burn in true light"); XCTAssertGreaterThan(health(t, a), 0.95) } }
    func testSpellsCostAndSilenceHolds() { let t = Trial(), a = human(t, 20, 20) { $0.spells = ["grass"] }; let full = t.r.souls[a]!.spark; gifts(t).cast("grass", by: a, on: nil, t.r); XCTAssertLessThan(t.r.souls[a]!.spark, full); XCTAssertFalse(gifts(t).cast("grass", by: a, on: nil, t.r), "one needs a moment"); t.r.cure(a, "spent"); t.r.afflict(a, "silenced", for: 60); XCTAssertFalse(gifts(t).cast("grass", by: a, on: nil, t.r)); t.r.souls[a]!.spark = 0.1; t.run(30); XCTAssertGreaterThan(t.r.souls[a]!.spark, 0.4, "sparks come back") }
    func testAStaffLendsItsSpells() { let t = Trial(), a = human(t, 20, 20); XCTAssertFalse(t.r.has(a, tag: .mage)); let k = gifts(t).forge("bonerattle", of: "bone", for: .being(a), t.r); XCTAssertNotNil(k); XCTAssertTrue(gifts(t).spells(of: a, t.r).contains("skeleton")); XCTAssertTrue(t.r.has(a, tag: .mage)); t.wield("gifts.disarm", 20, 20); XCTAssertFalse(gifts(t).spells(of: a, t.r).contains("skeleton")) }

    // MARK: Illness
    /// Nobody here has work, meals or a bed to come back to: once the healthy have stepped back they stay back, and some are never reached.
    /// So the illness itself is judged in a crowd that cannot step back, and keeping a distance by how many it spares.
    /// Whether the first two pass it on at all before everybody has stepped back is decided within a second or two, by luck. One such world says nothing, a dozen do.
    func testAPlagueSpreadsPeaksAndEnds() {
        func plague(keepsAway: Bool, seed: UInt64) -> (peak: Int, had: Int, left: Int) {
            let t = Trial(seed: seed), r = t.r; for law in Realm.lawBook { r.setLaw(law.id, law.id == "gifts.illness" || law.id == "hand.run.gifts") }
            let all = (0..<60).map { human(t, 20 + Float($0 % 8), 20 + Float($0 / 8)) { $0.nutrition = 0.45; $0.traits.insert("contagious"); if !keepsAway { $0.hushed.insert("gifts.avoid") } } }
            for a in all.prefix(2) { XCTAssertTrue(gifts(t).infect(a, Illnesses.byStatus["sick"]!, r)) }
            var curve: [Int] = [], had: Set<BodyID> = [], over: Set<BodyID> = []
            for _ in 0..<60 {
                for _ in 0..<10 { t.run(1); for a in all { if r.has(status: "sick", a) { had.insert(a) }; if r.has(a, "immune-sick") { over.insert(a) } } }
                curve.append(all.filter { r.has(status: "sick", $0) }.count)
            }
            let peak = curve.max()!, left = curve.last!, tookHold = peak > 12
            if !keepsAway { XCTAssertGreaterThan(peak, 12, "\(curve)"); XCTAssertEqual(left, 0, "\(curve)") }
            XCTAssertLessThan(left, 5, "seed \(seed): \(curve)"); if tookHold { XCTAssertLessThan(curve.firstIndex(of: peak)!, 40, "seed \(seed): \(curve)") }
            let alive = all.filter(r.isAlive); XCTAssertGreaterThan(alive.count, 5, "it is no end of the world"); if tookHold, left == 0 { XCTAssertTrue(r.history.contains { $0.text.contains("is over") }, "seed \(seed)") }
            // Immunity wears off over many years, so it is looked for when somebody gets well and not only at the end.
            let well = alive.filter { had.contains($0) && !r.has(status: "sick", $0) }; XCTAssertGreaterThanOrEqual(well.filter(over.contains).count * 10, well.count * 9, "seed \(seed)")
            if !keepsAway { XCTAssertGreaterThan(alive.filter { r.has($0, "immune-sick") }.count, alive.count / 2) }
            return (peak, had.count, left)
        }
        let packed = plague(keepsAway: false, seed: 1), wary = (1...12).map { plague(keepsAway: true, seed: $0) }
        print("PLAGUE packed \(packed) wary \(wary)")
        XCTAssertGreaterThan(wary.map { $0.peak }.max()!, 12, "stepping back does not stop it for good: \(wary)")
        XCTAssertGreaterThan(wary.filter { $0.left == 0 }.count, wary.count / 2, "and it ends: \(wary)")
        let peaks = wary.map { $0.peak }.reduce(0, +), had = wary.map { $0.had }.reduce(0, +)
        XCTAssertLessThan(peaks, packed.peak * wary.count, "fewer ill at once"); XCTAssertLessThan(had, packed.had * wary.count, "and some are spared")
    }
    func testIllnessesAreCaughtTheirOwnWay() { for i in Illnesses.all where !i.isForMachines { let t = Trial(), a = human(t, 20, 20); XCTAssertTrue(gifts(t).infect(a, i, t.r), i.entry.id); XCTAssertFalse(gifts(t).infect(a, i, t.r), "not twice"); gifts(t).cleanse(a, [Ailment.illness], t.r); XCTAssertFalse(gifts(t).infect(a, i, t.r), "immune to \(i.entry.id) now") }
        let t = Trial(), a = human(t, 20, 20), b = human(t, 20.5, 20); t.r.afflict(a, "infected", for: 200); for _ in 0..<12 { t.r.tell(Tiding(.bitten, b, by: a, at: [20, 20], amount: 0.01, cause: .bite)); t.run(0.1) }; XCTAssertTrue(t.r.has(status: "infected", b), "teeth pass it on")
        let u = Trial(), c = human(u, 20, 20), d = (0..<3).map { human(u, 21, 20 + Float($0) * 0.5) }; u.r.afflict(c, "spored", for: 900); u.run(5); XCTAssertFalse(d.contains { u.r.has(status: "spored", $0) }, "harmless alive"); for id in d { u.r.souls[id]!.nutrition = 0; u.r.souls[id]!.immunityGene = 0; u.r.souls[id]![.sleep] = 0 }
        u.r.gain(d[0], "immune-spored"); u.r.harm(c, 9999, .claw); u.run(0.5)
        XCTAssertFalse(u.r.has(status: "spored", d[0])); XCTAssertTrue(d.dropFirst().allSatisfy { u.r.has(status: "spored", $0) }) }
    func testANurseSavesTheSick() { var saved = 0; for seed in 1...6 { let t = Trial(seed: UInt64(seed)), a = human(t, 20, 20), b = human(t, 23, 20); _ = village(t, [a, b], [.herbs: 20]); t.r.gain(a, "immune-sick"); t.r.afflict(b, "sick", for: 80); t.run(60); if t.r.isAlive(b), !t.r.has(status: "sick", b) { saved += 1 } }; XCTAssertGreaterThan(saved, 3) }

    /// Everybody stands still but for these urges.
    private func hushed(but urges: String...) -> Set<UrgeID> { Set(Lore.urges.map(\.id)).subtracting(urges) }
    func testNobodyWaitsForAThingOfFireOrWrestlesIt() throws {
        let t = Trial(), r = t.r, fire = try XCTUnwrap(r.create("fireElemental", at: [20, 20]) { $0.hushed = self.hushed() })
        let a = human(t, 24, 20) { $0.isGrown = true; $0.traits = []; $0.hushed = self.hushed(but: "gifts.douse", "gifts.fight") }
        r.afflict(a, "asleep", for: 200); gifts(t).engage(a, fire, r); XCTAssertFalse(r.has(status: "fighting", a))
        t.run(10)
        XCTAssertFalse(r.has(status: "asleep", a), "woken before the first hit"); XCTAssertEqual(health(t, fire), 1)
        XCTAssertGreaterThan(simd_distance(try XCTUnwrap(r.place(a)), try XCTUnwrap(r.place(fire))), 8, "out of its reach")
    }
    func testWaterPutsAThingOfFireOut() throws {
        let t = Trial(), r = t.r, fire = try XCTUnwrap(r.create("fireElemental", at: [26, 20]) { $0.hushed = self.hushed() })
        for i in r.land.under([16, 20], Brush(radius: 1)) { r.land.edit(i) { $0.soil = .shallows; $0.rise = -1; $0.water = 85 } }
        let a = human(t, 20, 20) { $0.isGrown = true; $0.traits = []; $0.hushed = self.hushed(but: "gifts.douse") }
        for _ in 0..<40 where health(t, fire) == 1 && r.isAlive(fire) { t.run(0.5) }
        XCTAssertTrue(r.history.contains { $0.text.contains("bucket of water over the Fire Elemental") })
        XCTAssertTrue(r.isAlive(a)); XCTAssertLessThan(r.isAlive(fire) ? health(t, fire) : 0, 1)
        let b = human(t, 50, 50) { $0.hushed = self.hushed() }; r.afflict(b, "wet", for: 5); t.run(3); XCTAssertEqual(health(t, b), 1, "others only get wet")
    }
    func testPeopleKeepAwayFromTheSickButNotFromTheirOwn() { let t = workshop(), g = gifts(t), a = human(t, 20, 20) { $0.hushed = self.hushed() }, b = human(t, 21.2, 20) { $0.isGrown = true; $0.hushed = self.hushed(but: "gifts.avoid") }, c = human(t, 30, 30) { $0.friend = a }
        XCTAssertFalse(g.shuns(b, a, t.r)); t.r.afflict(a, "sick", for: 60); XCTAssertTrue(g.shuns(b, a, t.r)); XCTAssertFalse(g.shuns(c, a, t.r), "a friend stays"); t.run(5); XCTAssertGreaterThan(simd_distance(t.r.place(a)!, t.r.place(b)!), 2.5) }
    func testTheSickLieInBedAndTheHouseholdCatchesIt() throws { let t = Trial(), r = t.r, g = gifts(t), towns = r.part(TownsDomain.self); for i in r.land.tiles.indices { r.land.edit(i) { $0.biome = .meadow } }
        let a = human(t, 20, 20) { $0.isGrown = true; $0.traits.insert("contagious"); $0.needs = SIMD8(repeating: 1); $0.hushed = self.hushed(but: "gifts.rest") }, b = human(t, 16, 30) { $0.isGrown = true; $0.nutrition = 0; $0.needs = SIMD8(repeating: 1); $0.hushed = self.hushed() } // Too far off to catch it before there is a sickbed.
        let v = try XCTUnwrap(towns.settle(a, at: [20.5, 20.5], r)); r.join(b, .village, v); var house: Ref?; for x in 24...30 where house == nil { house = towns.raise("house", r.land.index([Float(x) + 0.5, 20.5])!, v, done: 1, r) }; let h = try XCTUnwrap(house); for x in [a, b] { r.souls[x]!.home = h }
        r.afflict(a, "sick", for: 200); for _ in 0..<30 where towns.inside[a] == nil { t.run(1) }; XCTAssertEqual(towns.inside[a]?.thing, h, "in bed"); XCTAssertFalse(r.has(status: "sick", b), "not caught yet"); XCTAssertEqual(g.patients(v, r), [a])
        towns.enter(b, h, r.souls[b]!.urge, r); for _ in 0..<80 where !r.has(status: "sick", b) { t.run(1) }; XCTAssertTrue(r.has(status: "sick", b)) }
    func testAVillageShutsItsGateAndOpensItAgain() { let t = workshop(), r = t.r, g = gifts(t), all = (0..<6).map { human(t, 16 + Float($0) * 2, 20) { $0.hushed = self.hushed() } }, v = village(t, all); XCTAssertFalse(g.isShut(v, r)); let usual = g.herbsWanted(v, r)
        for a in all.prefix(3) { r.afflict(a, "sick", for: 60) }; t.run(2.5); XCTAssertTrue(g.isShut(v, r)); XCTAssertGreaterThan(g.herbsWanted(v, r), usual); XCTAssertTrue(r.history.contains { $0.text.contains("The gate is shut") })
        for a in all { g.cleanse(a, [Ailment.illness], r) }; t.run(5); XCTAssertTrue(g.isShut(v, r), "not at once"); t.run(9); XCTAssertFalse(g.isShut(v, r)); XCTAssertTrue(r.history.contains { $0.text.contains("is over in Rackham") }) }
    func testHerbsGoToThoseWhoNeedThem() { let t = workshop(), r = t.r, g = gifts(t), a = human(t, 20, 20), b = human(t, 21, 20), v = village(t, [a, b], [.herbs: 1]); r.afflict(b, "spored", for: 90); XCTAssertFalse(g.needsCare(b, r)); XCTAssertTrue(g.treat(b, by: a, from: v, r)); XCTAssertEqual(r.groups[v]?.goods[.herbs], 1)
        r.afflict(b, "coughing", for: 90); XCTAssertTrue(g.treat(b, by: a, from: v, r)); XCTAssertEqual(r.groups[v]?.goods[.herbs], 0); r.afflict(b, "feverish", for: 90); XCTAssertFalse(g.treat(b, by: a, from: v, r), "no herbs left"); XCTAssertGreaterThan(r.souls[b]!.feelings[a] ?? 0, 0) }
    func testAVillageLearnsWhichWellIsBad() { let t = workshop(), r = t.r, g = gifts(t), a = human(t, 20, 20), b = human(t, 21, 20), v = village(t, [a, b]), well = r.land.index([30.5, 30.5])!; r.land.edit(well) { $0.taint = 200 }; g.blame(a, well, r); XCTAssertFalse(g.isBad(well, for: v, r), "once is bad luck"); g.blame(b, well, r); XCTAssertTrue(g.isBad(well, for: v, r)); XCTAssertTrue(r.history.contains { $0.text.contains("same well") })
        for i in r.land.tiles.indices { r.land.edit(i) { $0.taint = 0 } }; t.run(2); XCTAssertFalse(g.isBad(well, for: v, r)) }
    func testHalfMadeWorkWaitsForItsMaker() throws { let t = workshop(), r = t.r, g = gifts(t), a = human(t, 20, 20) { $0.isGrown = true; $0.hushed = self.hushed(but: "gifts.craft", "gifts.helpless") }; _ = village(t, [a], [.brass: 60, .glass: 6])
        for _ in 0..<800 where g.works[a]?.left ?? 9 > 4 { t.run(0.5) }; let left = try XCTUnwrap(g.works[a]?.left); r.afflict(a, "stunned", for: 3); t.run(2); XCTAssertEqual(try XCTUnwrap(g.works[a]?.left), left, accuracy: 1.1); for _ in 0..<300 where g.works[a] != nil { t.run(1) }; XCTAssertNil(g.works[a], "finished"); XCTAssertFalse(r.items.isEmpty) }
    func testWhatTheFallenCarriedComesHome() throws { let t = workshop(), r = t.r, g = gifts(t), all = [SIMD2<Float>(40, 40), [20, 20], [40.5, 40]].map { p in human(t, p.x, p.y) { $0.isGrown = true; $0.hushed = self.hushed() } }, v = village(t, all); r.souls[all[1]]!.friend = all[0]; for i in r.land.under([20, 20], Brush(radius: 6)) { r.land.owner[i] = v }
        let k = try XCTUnwrap(g.forge("sword", of: "copper", for: .being(all[0]), r)); r.harm(all[0], 9999, .crush); for _ in 0..<12 where g.packs[k] == nil { t.run(1) }; XCTAssertEqual(g.packs[k], all[2], "his comrade takes it along")
        r.people.place(all[2], at: [20, 20, 0]); t.run(2); XCTAssertEqual(r.items[k]?.holder, .group(v)); XCTAssertNil(g.packs[k]); XCTAssertGreaterThan(r.souls[all[1]]!.feelings[all[2]] ?? 0, 0) }

    // MARK: The god's gifts
    func testPowersReachThoseUnderTheBrush() { for p in GiftsDomain.powers where p.use == .brush { let t = Trial(), a = human(t, 20, 20), far = human(t, 40, 40); if p.id == "gifts.disarm" || p.id == "gifts.mend" { let k = gifts(t).forge("sword", of: "copper", for: .being(a), t.r)!; t.r.items[k]!.wear = 0.3 }; if p.id == "gifts.forget" { t.r.souls[a]!.spells = ["fire"] }; if ["gifts.cure", "gifts.light", "gifts.dispel"].contains(p.id) { t.r.afflict(a, p.id == "gifts.dispel" ? "blessed" : "sick", for: 60) }; if p.id == "gifts.rain" { t.r.people.hurt(a, 0.5, push: .zero, cause: .claw) }; if p.id == "gifts.feed" { t.r.souls[a]!.needs[0] = 0.1 }
        let was = (t.r.souls[a]!, health(t, a), t.r.items), wasFar = t.r.souls[far]!; let s = Stroke(p.id, at: [20, 20]); t.r.wield(s); let now = t.r.souls[a]!
        let same: [Bool] = [was.0.statuses == now.statuses, was.0.traits == now.traits, was.0.spells == now.spells, was.0.items == now.items, was.0.needs == now.needs, was.0.money == now.money, was.1 == health(t, a), was.2 == t.r.items], isSame = same.allSatisfy { $0 }; if p.id != "gifts.give-rust" { XCTAssertFalse(isSame, "\(p.id) does nothing") }; XCTAssertEqual(wasFar.statuses, t.r.souls[far]!.statuses) } }
    func testTheWorkbenchChangesAThing() throws { let t = Trial(), a = human(t, 20, 20), k = try XCTUnwrap(gifts(t).forge("sword", of: "copper", for: .being(a), t.r)); let was = t.r.stats(a)[.damage]; func use(_ p: String, _ v: Value) { t.r.wield(Stroke("gifts.edit." + p, hit: .item(k), value: v)) }
        for _ in 0..<5 { use("quality", .cell(0, "heavy")) }; XCTAssertEqual(t.r.items[k]?.rarity, .legendary); XCTAssertGreaterThan(t.r.stats(a)[.damage], was + 5); use("name", .text("Bob")); XCTAssertEqual(t.r.items[k]?.name, "Bob"); use("material", .list(["gold"])); XCTAssertEqual(t.r.items[k]?.material, "gold"); use("clingy", .switched(true)); t.wield("gifts.disarm", 20, 20); XCTAssertEqual(t.r.souls[a]?.items[.weapon], k, "cannot be put down"); XCTAssertFalse(t.r.page(.item(k)).sections.isEmpty) }
    func testTheCoinTakesHalfAndMorningBringsThemBack() throws { let t = Trial(), r = t.r; var all: [BodyID] = []; for k in 0..<20 { all.append(human(t, 10 + Float(k), 20) { $0.name = "P\(k)" }) }; let v = village(t, all); for k in stride(from: 0, to: 20, by: 2) { r.souls[all[k]]!.lover = all[k + 1]; r.souls[all[k + 1]]!.lover = all[k] }; r.souls[all[3]]!.isFavourite = true; for a in all { gifts(t).forge("boots", of: "leather", for: .being(a), r) }
        r.wield(Stroke("gifts.coin")); XCTAssertEqual(r.souls.count, 11, "half of the nineteen that are not favourites"); XCTAssertTrue(r.isAlive(all[3])); t.run(5)
        // Elsewhere survives a saved world.
        XCTAssertEqual(r.undo(), "Taken back."); XCTAssertEqual(r.souls.count, 20); XCTAssertTrue(gifts(t).away.isEmpty); r.wield(Stroke("gifts.coin")); t.run(1)
        let u = Trial(), (s, l) = try Realm.read(r.saved()); try u.r.open(s, l); u.run(5); u.r.setAge(.longNoon); u.run(1); u.r.setAge(.morning); u.run(1)
        for x in [t, u] { if x === t { x.r.setAge(.longNoon); x.run(1); x.r.setAge(.morning); x.run(1) }; let r = x.r; XCTAssertEqual(r.souls.count, 20); XCTAssertEqual(r.members[v]?.count, 20); XCTAssertTrue(r.souls.values.allSatisfy { $0.items[.boots].map { r.items[$0] != nil } ?? false }, "with their boots on")
            for (id, s) in r.souls { let l = try XCTUnwrap(s.lover, "\(s.name) lost a love"); XCTAssertEqual(r.souls[l]?.lover, id) } } }

    /// Everything of this part, kept busy for a while: which entries never come to life?
    func testNothingIsJustWords() { let t = Trial(side: 64, seed: 5), r = t.r, g = gifts(t); var all: [BodyID] = []; for k in 0..<80 { let x = 10 + Float(k % 20) * 1.5, y = 10 + Float(k / 20) * 2; all.append(human(t, x, y) { $0.spells = k % 3 == 0 ? Set(Spells.all.keys) : []; $0.money = 20 }) }; _ = village(t, all, Dictionary(uniqueKeysWithValues: Good.allCases.map { ($0, 200) }))
        for (n, e) in Lore.all(.status).enumerated() { r.afflict(all[n % 80], e.id, for: 30) }; for (n, e) in Things.items.enumerated() { for q in Things.magic { g.forge(e.id, of: "gold", for: .being(all[(n * 3) % 80]), tries: 6, qualities: [q: 1], r) } }
        for k in 0..<120 { for n in 0..<6 { let a = all[(k * 7 + n * 11) % 80], b = all[(k * 5 + n * 13 + 1) % 80]; r.people.heal(b, 1); r.harm(b, 2, .claw, by: a); r.tell(Tiding(.talked, a, by: b, at: r.place(a))); r.tell(Tiding(.ate, a, at: r.place(a))) }; if k % 10 == 0 { r.tell(Tiding(.blast, at: [20, 15])); r.tell(Tiding(.stole, all[k % 80], by: all[0], at: r.place(all[k % 80]))) }; t.run(1) }
        let mine = GiftsDomain.entries.filter { ![.urge, .trait, .illness].contains($0.kind) }, quiet = mine.filter { (r.tally[$0.key] ?? 0) == 0 && !$0.rules.isEmpty }.map(\.key); print("QUIET", quiet); XCTAssertLessThan(quiet.count, 25, "\(quiet)") }
    func testCost() { let t = Trial(side: 200, seed: 9), r = t.r, g = gifts(t); var all: [BodyID] = []; for k in 0..<5000 { let x = Float(k % 100) * 1.9 + 2, y = Float(k / 100) * 3.8 + 2; all.append(human(t, x, y) { $0.spells = k % 9 == 0 ? ["cure", "fire", "dash"] : [] }) }; for (k, a) in all.enumerated() { if k % 2 == 0 { g.forge("sword", of: "copper", for: .being(a), r) }; if k % 12 == 0 { r.afflict(a, "sick", for: 80) } }; t.run(2)
        let start = ContinuousClock.now; for _ in 0..<600 { r.step(1.0 / 30) }; print("COST all \((ContinuousClock.now - start) / 600)") }
    func testLinksOfThisPart() { let l = Lore.links(); for e in GiftsDomain.entries { let x = l[e.key]!; if x.from < 2 || x.to < 2 { print("GIFTLONER \(e.key) \(x.from) in \(x.to) out") } } }
}

import simd
import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

final class RuinTests: XCTestCase {
    /// A green world whose people stand where they are put.
    private func green(_ side: Int = 48, seed: UInt64 = 3, laws: [String: Bool] = [:]) -> (Trial, RuinDomain) { let t = Trial(side: side, seed: seed); for i in t.r.land.tiles.indices { t.r.land.edit(i) { $0.biome = .meadow; $0.growth = .grass } }; t.r.setLaw("ruin.natural", false); t.r.setLaw("ruin.other", false); for (k, v) in laws { t.r.setLaw(k, v) }; return (t, t.r.part(RuinDomain.self)) }
    private func still(_ t: Trial, _ x: Float, _ y: Float, _ kind: String = "human") -> BodyID { t.r.create(kind, at: [x, y]) { $0.hushed = Set(Lore.urges.map(\.id)) }! }
    private func count(_ t: Trial, _ c: Cover) -> Int { t.r.land.tiles.reduce(0) { $0 + ($1.cover == c ? 1 : 0) } }

    func testABlastDigsThrowsAndKillsByDistance() { let (t, _) = green(), near = still(t, 20.5, 20.5), mid = still(t, 23.6, 20.5), far = still(t, 30, 20.5); t.wield("ruin.thumper", 20.5, 20.5, radius: 0); t.run(2.5)
        XCTAssertFalse(t.r.isAlive(near)); let h = t.hamlet.being(mid)?.health ?? 1; XCTAssertLessThan(h, 1); XCTAssertGreaterThan(h, 0); XCTAssertEqual(t.hamlet.being(far)?.health, 1); XCTAssertGreaterThan(simd_length(t.hamlet.being(mid)!.velocity), 0.3)
        let i = t.r.land.index([20.5, 20.5])!, out = t.r.land.index([30.5, 20.5])!; XCTAssertLessThan(t.r.land[i].rise, 0); XCTAssertEqual(t.r.land[i].growth, .none); XCTAssertGreaterThan(t.r.land[i].char, 60); XCTAssertEqual(t.r.land[out].growth, .grass) }
    func testOnlyOldBurntGroundStandsUpAndOnlyOnce() {
        let (t, d) = green(), r = t.r, i = r.land.index([24.5, 24.5])!, all = r.land.under([24.5, 24.5], Brush(radius: 4))
        func risen() -> Int { r.souls.values.filter { $0.species == "fireElemental" }.count }
        for k in all { r.land.edit(k) { $0.char = 150 } }
        func burnt(_ years: Double) { d.kept.burnt = Dictionary(all.map { (d.patch($0, r), r.years - years) }, uniquingKeysWith: { $1 }) }
        burnt(0.2); d.ember(i, r); XCTAssertEqual(risen(), 0, "it still smokes")
        burnt(1.5); d.ember(i, r); XCTAssertEqual(risen(), 1)
        for k in all { XCTAssertLessThan(r.land[k].char, 60); d.ember(k, r) }
        XCTAssertEqual(risen(), 1, "one fire stands up once")
    }
    func testUnbreakableGroundIsNotBroken() { let (t, _) = green(laws: ["ruin.mercy": true]), a = still(t, 20.5, 20.5), was = t.r.land.tiles.map(\.growth); t.wield("ruin.button", 20.5, 20.5); t.run(3); XCTAssertFalse(t.r.isAlive(a)); XCTAssertEqual(t.r.land.tiles.map(\.growth), was); XCTAssertEqual(t.r.land.tiles.map(\.rise).min(), 0) }
    func testAStrongWallShelters() { let (t, d) = green(), a = still(t, 23.5, 20.5), b = still(t, 17.5, 20.5); for y in 17...24 { let i = t.r.land.index([22.5, Float(y) + 0.5])!; t.r.land.edit(i) { $0.cover = .wallLight; $0.depth = 255 } }
        d.detonate("thumper", at: [20.5, 20.5], t.r); t.run(0.1); XCTAssertGreaterThan(t.hamlet.being(a)!.health, t.hamlet.being(b)!.health + 0.2); XCTAssertEqual(count(t, .wallLight), 8)
        // A plank fence falls.
        for y in 17...24 { t.r.land.edit(t.r.land.index([19.5, Float(y) + 0.5])!) { $0.cover = .wallPlank; $0.depth = 80 } }; d.detonate("thumper", at: [20.5, 20.5], t.r); t.run(0.1); XCTAssertLessThan(count(t, .wallPlank), 8) }

    func testFireRunsAlongAFuseIntoAParcel() { let (t, _) = green(); for x in 10...16 { t.wield("ruin.wick", Float(x) + 0.5, 10.5) }; t.wield("ruin.parcel", 17.5, 10.5, radius: 0)
        // The blast one tile away deals 114 points before armour. A random adult can survive it.
        let far = still(t, 18.5, 10.5); t.r.gain(far, "fragile"); t.run(2)
        XCTAssertTrue(t.r.isAlive(far)); XCTAssertEqual(count(t, .wick), 7); XCTAssertEqual(count(t, .parcel), 1)
        t.r.land.edit(t.r.land.index([10.5, 10.5])!) { $0.fire = 200 }; t.run(3)
        XCTAssertEqual(count(t, .wick) + count(t, .parcel), 0); XCTAssertFalse(t.r.isAlive(far)); XCTAssertEqual(t.r.counts["died.blast"], 1) }
    func testWhatLiesInWaitKnowsWhatItWaitsFor() { let (t, _) = green(); t.wield("ruin.clock", 8.5, 8.5, radius: 0); t.wield("ruin.bath", 20.5, 8.5, radius: 0); t.wield("ruin.squeaker", 30.5, 8.5, radius: 0); t.run(4); XCTAssertEqual(count(t, .clock) + count(t, .bath) + count(t, .squeaker), 3)
        let foot = still(t, 30.5, 8.5); t.r.land.edit(t.r.land.index([20.5, 8.5])!) { $0.water = 90 }; t.run(6); XCTAssertEqual(count(t, .squeaker), 0); XCTAssertEqual(count(t, .bath), 0); XCTAssertLessThan(t.hamlet.being(foot)?.health ?? 0, 0.5); XCTAssertEqual(count(t, .clock), 1); t.run(8); XCTAssertEqual(count(t, .clock), 0, "half a minute, and it is never late") }
    func testTheFrightenedRunFromTheBomb() { let (t, _) = green(), a = t.r.create("human", at: [22, 20.5]) { $0.isGrown = true; $0.hushed = Set(Lore.urges.map(\.id).filter { $0 != "gifts.flee" }) }!
        t.wield("ruin.clock", 20.5, 20.5, radius: 0); t.r.afflict(a, "afraid", for: 5); t.run(4); XCTAssertGreaterThan(simd_distance(t.r.place(a)!, [20.5, 20.5]), 3.5) }

    func testANestSpreadsIsFencedByWaterAndDiesWithItsHeart() { for id in ["tangle", "slumber", "gourd", "foundry"] { let (t, d) = green(), cover = NestKind.all[id]!.cover; for i in t.r.land.tiles.indices where i % 48 == 30 { t.r.land.edit(i) { $0.soil = .deep; $0.rise = -3 } }
        XCTAssertNotNil(t.wield("ruin." + id, 24.5, 24.5)); let ref = d.kept.nests.keys.first!; t.run(8); let some = count(t, cover); XCTAssertGreaterThan(some, 12, id); t.run(40); XCTAssertGreaterThan(count(t, cover), some, id)
        XCTAssertFalse(t.r.land.tiles.indices.contains { $0 % 48 >= 30 && t.r.land[$0].cover == cover }, id)
        if Lore.species[NestKind.all[id]!.guest] != nil { let brood = t.r.souls.values.filter { $0.maker == ref }; XCTAssertFalse(brood.isEmpty, id); XCTAssertLessThanOrEqual(brood.count, 8, id) }
        t.r.batter(ref, 2); t.run(1); XCTAssertNil(t.r.structures[ref]); t.run(90); XCTAssertLessThan(count(t, cover), 6, id); XCTAssertEqual(t.r.counts["nests fell"], 1) } }
    func testPeopleTearDownANest() { let (t, d) = green(); t.wield("ruin.slumber", 24.5, 24.5); t.r.souls.keys.forEach { t.r.erase($0) }; let ref = d.kept.nests.keys.first!; d.kept.nests[ref]!.hatch = 1e9; for k in 0..<10 { t.r.create("human", at: [18 + Float(k), 18]) { $0.traits = ["strongminded"]; $0.needs[Need.safety.rawValue] = 0.2; $0.hushed = Set(Lore.urges.map(\.id).filter { $0 != "ruin.smash" }) } }
        for _ in 0..<40 where t.r.structures[ref] != nil { t.run(2) }; XCTAssertNil(t.r.structures[ref]) }
    func testWhoeverFindsANestTellsAtHomeAndAPartyEndsIt() throws { let (t, d) = green(), r = t.r; t.wield("ruin.slumber", 36.5, 36.5); r.souls.keys.forEach { r.erase($0) }; let ref = try XCTUnwrap(d.kept.nests.keys.first); d.kept.nests[ref]!.hatch = 1e9
        let all = (0..<6).map { k in r.create("human", at: [9 + Float(k), 10]) { $0.isGrown = true; $0.traits = ["strongminded"]; $0.hushed = Set(Lore.urges.map(\.id).filter { $0 != "ruin.smash" }); $0.needs = SIMD8(repeating: 1) }! }
        let v = try XCTUnwrap(r.part(TownsDomain.self).settle(all[0], at: [10.5, 10.5], r)); for a in all.dropFirst() { r.join(a, .village, v) }
        t.run(6); XCTAssertNil(d.menace(for: v, r), "nobody has seen it yet"); r.people.place(all[0], at: [31.5, 36.5, 0]); t.run(4); XCTAssertNil(d.menace(for: v, r), "he has not told anybody yet")
        r.people.place(all[0], at: [10.5, 10.5, 0]); t.run(2); XCTAssertEqual(d.menace(for: v, r), ref); XCTAssertTrue(r.history.contains { $0.text.contains("told everybody in") })
        d.send(all, to: ref, r); for _ in 0..<80 where r.structures[ref] != nil { t.run(2) }; XCTAssertNil(r.structures[ref]); XCTAssertTrue(all.contains { a in r.souls[a]?.memories.contains { $0.what?.contains("tore down") == true } ?? false }) }
    func testAnEarthquakeHasAnEndInTheStory() { let (t, d) = green(), all = (0..<4).map { still(t, 22 + Float($0), 24) }; d.rite("quake", [24.5, 24.5], t.r); t.run(30)
        XCTAssertTrue(t.r.history.contains { $0.text.contains("earthquake") && $0.text.contains("is over") }, "\(t.r.history.map(\.text))"); XCTAssertTrue(all.filter(t.r.isAlive).allSatisfy { t.r.souls[$0]!.memories.contains { $0.what?.contains("earthquake") == true } }); XCTAssertNil(d.kept.woes) }
    func testFireEatsTheTangleAndNotTheTracks() { let (t, _) = green(60); t.wield("ruin.tangle", 14.5, 14.5); t.wield("ruin.foundry", 45.5, 45.5); t.run(15); let a = count(t, .tangle), b = count(t, .tracks); for i in t.r.land.tiles.indices { let c = t.r.land[i].cover; if c == .tangle || c == .tracks { t.r.land.edit(i) { $0.fire = 200 } } }; t.run(2.2); XCTAssertLessThan(count(t, .tangle), a * 2 / 3); XCTAssertGreaterThan(count(t, .tracks), b * 2 / 3) }

    func testBitrotStopsAtSaltAndAtTheBackupStone() { let (t, _) = green(); for i in t.r.land.tiles.indices where i % 48 == 24 { t.r.land.edit(i) { $0.cover = .saltsand; $0.depth = 1; $0.growth = .none } }; XCTAssertEqual(t.wield("ruin.backup", 10.5, 36.5), "The land has been remembered."); t.wield("ruin.bitrot", 12.5, 12.5, radius: 1); t.run(60)
        let l = t.r.land; XCTAssertGreaterThan(l.tiles.indices.filter { l[$0].biome == .none }.count, 300); XCTAssertTrue(l.tiles.indices.filter { $0 % 48 > 24 }.allSatisfy { l[$0].biome == .meadow && l[$0].cover == .none }); XCTAssertTrue(l.under([10.5, 36.5], Brush(radius: 7)).allSatisfy { l[$0].biome == .meadow }) }
    func testTheBackupStoneHealsItsLand() { let (t, d) = green(); t.wield("ruin.backup", 20.5, 20.5); d.detonate("parcel", at: [25.5, 20.5], t.r); t.run(0.2); let i = t.r.land.index([25.5, 20.5])!; XCTAssertEqual(t.r.land[i].growth, .none); t.run(60); XCTAssertEqual(t.r.land[i].growth, .grass); XCTAssertEqual(t.r.land[i].rise, 0) }

    func testOnlyOneEggAndItsAdmirersComeHomeWhenItBreaks() { let (t, d) = green(), a = still(t, 22, 20), hard = still(t, 23, 21); t.r.gain(hard, "strongminded"); let v = t.r.found(.village, "Rackham", by: a); t.r.join(a, .village, v); t.wield("ruin.egg", 20.5, 20.5); t.run(40); XCTAssertEqual(t.r.souls[a]![.village], 0); XCTAssertNotNil(d.kept.flock[a]); XCTAssertNil(d.kept.flock[hard]); XCTAssertEqual(t.wield("ruin.egg", 40.5, 40.5), "There is one already, and one is plenty.")
        let ref = t.r.structures.values.first { $0.kind == "egg" }!.id; t.r.batter(ref, 2); t.run(0.5); XCTAssertEqual(t.r.souls[a]![.village], v); XCTAssertTrue(d.kept.flock.isEmpty) }

    func testTheWhirlStripsThrowsAndEnds() {
        let (t, d) = green(), a = still(t, 25, 24)
        // Whirls pull on staggered physical frames, including those between calendar ticks.
        func run(_ seconds: Double) {
            for _ in 0..<Int(seconds * 30) { t.hamlet.walk(1 / 30); t.r.advance(1 / 30) }
        }
        t.wield("ruin.whirl", 24.5, 24.5)
        run(0.4)
        XCTAssertGreaterThan(simd_length(t.hamlet.being(a)!.velocity), 0.5)
        run(4)
        XCTAssertGreaterThan(t.r.land.tiles.filter { $0.growth == .none }.count, 8)
        let w = d.kept.whirls[0]
        t.r.tell(Tiding(.struck, at: w.at))
        run(0.1)
        XCTAssertEqual(d.kept.whirls.count, 2)
        run(60)
        XCTAssertTrue(d.kept.whirls.isEmpty)
        XCTAssertGreaterThan(t.r.land.tiles.filter { $0.growth == .grass }.count, 1800)
    }
    func testAMeteorLeavesMetal() { let (t, _) = green(); t.wield("ruin.meteor", 24.5, 24.5); t.run(3); XCTAssertEqual(t.r.structures.values.first { $0.kind == "meteorstone" }?.goods[.starmetal], 4); XCTAssertLessThan(t.r.land[t.r.land.index([24.5, 24.5])!].rise, 0) }

    func testEachPowerChangesTheWorld() { var idle: [String] = []
        for p in RuinDomain.powers { let id = String(p.id.dropFirst(5)); let (t, _) = green(100), people = (0..<12).map { still(t, 48 + Float($0 % 4), 48 + Float($0 / 4)) }; t.r.found(.village, "Rackham", by: people[0]); if id == "wake" { guard Lore.species["walkingTree"] != nil else { continue }; t.r.land.edit(t.r.land.index([50.5, 50.5])!) { $0.growth = .tree } }; if id == "ratking" { guard Lore.species["rat"] != nil else { continue }; for k in 0..<10 { _ = still(t, 50 + Float(k) * 0.2, 50, "rat") } }
            func look() -> [Int] { [t.r.land.tiles.reduce(0) { $0 &+ Int($1.cover.rawValue) &* 7 &+ Int($1.growth.rawValue) &* 31 &+ Int($1.rise) &* 101 }, t.r.souls.count, t.r.structures.count, people.filter { t.r.isAlive($0) && t.r.souls[$0]!.statuses.isEmpty && simd_length(t.hamlet.being($0)!.velocity) < 0.01 }.count] }
            let was = look(); var s = Stroke(p.id, at: [50.5, 50.5], brush: Brush(radius: 1)); s.pull = [-3, 0]; s.held = 2; s.isLast = true; var isChanged = false; t.r.wield(s); if p.use == .hold { for _ in 0..<40 { s.isFirst = false; t.r.wield(s) } }; for _ in 0..<24 where !isChanged { t.run(0.5); isChanged = look() != was }; if !isChanged { idle.append(id) } }
        XCTAssertEqual(idle, []) }

    func testDisastersComeAtASaneRateAndNeverEndTheWorld() { let (t, d) = green(64, laws: ["ruin.natural": true, "ruin.other": true]), people = (0..<40).map { still(t, 12 + Float($0 % 8) * 5, 12 + Float($0 / 8) * 8) }; let v = t.r.found(.village, "Rackham", by: people[0]); for p in people { t.r.join(p, .village, v) }
        // Whoever dies here died of ruin: need nobody eats, sleeps or grows old.
        var coming = 0, last = 0.0, gaps: [Double] = []; for _ in 0..<60_000 { for p in people where t.r.steps % 50 == 0 { if t.r.isAlive(p) { t.r.souls[p]!.needs = simd_max(t.r.souls[p]!.needs, SIMD8(repeating: 0.8)); t.r.souls[p]!.born = t.r.years - 25; t.r.mend(p, 5) } }; t.r.step(0.1); let n = d.kept.drawn.filter { $0.key != "hermit.generation" }.values.reduce(0, +); if n > coming { gaps.append(t.r.years - last); last = t.r.years; coming = n } }
        print("ruin: \(coming) in a hundred years, \(d.kept.drawn.sorted { $0.key < $1.key }), alive \(people.filter(t.r.isAlive).count) of 40"); XCTAssertGreaterThan(coming, 12); XCTAssertLessThan(coming, 60); XCTAssertLessThan(gaps.max() ?? 100, 25); XCTAssertGreaterThan(people.filter(t.r.isAlive).count, 14); XCTAssertGreaterThan(t.r.land.tiles.filter { $0.biome != .none }.count, 64 * 64 * 6 / 10) }

    func testAStrokeIsCalledBack() { let (t, d) = green(); t.wield("ruin.whirl", 9, 9); t.wield("ruin.thumper", 24.5, 24.5, radius: 0); XCTAssertEqual(d.kept.falling.count, 1); _ = t.r.undo(); XCTAssertTrue(d.kept.falling.isEmpty); XCTAssertEqual(d.kept.whirls.count, 1) }
    func testRuinIsKeptWithTheWorld() throws { let (t, d) = green(); t.wield("ruin.foundry", 24.5, 24.5); t.wield("ruin.backup", 8.5, 8.5); t.wield("ruin.whirl", 40.5, 40.5); t.run(5); let data = try d.save(t.r), other = RuinDomain(); try other.load(data, t.r); XCTAssertEqual(other.kept.nests.keys.sorted(), d.kept.nests.keys.sorted()); XCTAssertEqual(other.kept.creep, d.kept.creep); XCTAssertEqual(other.kept.memories.values.first?.ground.count, d.kept.memories.values.first?.ground.count); XCTAssertEqual(other.kept.memories.values.first?.ground.first, d.kept.memories.values.first?.ground.first); XCTAssertEqual(other.kept.whirls.count, 1) }
    func testEveryBombAndDisasterHasItsWords() { for id in Bomb.all.keys { XCTAssertTrue(Lore.find(.power, id) != nil || Lore.find(.cover, id) != nil, id) }; for c in Calamity.all { XCTAssertNotNil(Lore.find(.disaster, c.id), c.id); if NestKind.all[c.id] != nil { XCTAssertNotNil(Lore.find(.landmark, c.id)) } }; for p in RuinDomain.powers { XCTAssertEqual(p.icon.map(\.count), Array(repeating: 8, count: 8), p.id); XCTAssertTrue(p.icon.joined().allSatisfy { $0 == "." || Icon.palette[$0] != nil }, p.id) } }
}

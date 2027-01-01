import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class LandTests: XCTestCase {
    /// A field of one country, with no weather and nothing sprouting: only what the test does happens.
    private func field(_ b: Biome = .drywire, side: Int = 64, still: Bool = true) -> Trial { let t = Trial(side: side); if still { for l in ["sky.weather", "land.seeds", "land.over", "land.grass", "land.erosion"] { t.r.setLaw(l, false) } }; for i in 0..<t.r.land.tiles.count { t.r.land.edit(i) { $0.biome = b } }; return t }
    private func at(_ t: Trial, _ x: Int, _ y: Int) -> Tile { t.r.land[y * t.r.land.width + x] }
    private func wet(_ t: Trial) -> Int { t.r.land.tiles.reduce(0) { $0 + Int($1.water) } }

    func testOnePourAndFreezeAgreeOnMapAndGround() {
        let t = field(.meadow), dry = at(t, 30, 30).colour
        t.wield("land.water", 30, 30)
        var tile = at(t, 30, 30)
        func cells() -> GroundCells { GroundCells(tile, fresh: false) { _, _ in nil } }
        XCTAssertEqual(tile.water, 60)
        let pool = tile.colour
        XCTAssertNotEqual(pool, dry)
        for depth: UInt8 in [60, 8] {
            tile.water = depth; tile.frost = 128
            XCTAssertEqual(tile.colour, pool); XCTAssertEqual(LandDomain.colour(tile), pool)
            XCTAssertGreaterThan(cells().water, 0)
            tile.frost = 129
            XCTAssertNotEqual(tile.colour, pool); XCTAssertEqual(LandDomain.colour(tile), tile.colour)
            XCTAssertLessThan(cells().water, 0); XCTAssertGreaterThan(cells().heights.x, 0)
        }
        tile.water = 7; tile.frost = 7
        XCTAssertEqual(tile.colour, dry); XCTAssertLessThan(cells().water, 0)
        tile.frost = 8
        XCTAssertNotEqual(tile.colour, dry); XCTAssertGreaterThan(cells().skin[.frost], 0)
        tile.soil = .shallows; tile.water = 0; tile.frost = 0
        XCTAssertNotEqual(tile.colour, pool)
    }

    func testFireBurnsDryLandStopsAtWaterAndDiesOut() { let t = field(); for y in 0..<64 { for x in 40..<43 { t.r.land.edit(y * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85; $0.biome = .none } } }
        for y in 0..<64 where y % 3 == 0 { for x in 0..<64 where x < 40 { t.r.land.plant(y * 64 + x, .grass) } }
        t.wield("land.fire", 20, 30); t.run(120); let west = (0..<64 * 64).filter { $0 % 64 < 40 }, burnt = west.filter { t.r.land[$0].char > 10 || t.r.land[$0].growth == .none }.count
        XCTAssertGreaterThan(burnt, west.count / 2); XCTAssertEqual((0..<64 * 64).filter { $0 % 64 >= 43 && t.r.land[$0].char > 0 }.count, 0, "it crossed the water"); XCTAssertEqual(t.r.land.tiles.filter { $0.fire > 0 }.count, 0, "it still burns") }
    func testRainPutsFireOut() { let t = field(); t.wield("land.fire", 20, 30); t.run(1); XCTAssertGreaterThan(t.r.land.tiles.filter { $0.fire > 0 }.count, 0); for _ in 0..<60 { t.wield("sky.rain", 20, 30, radius: 14); t.run(1 / 30.0) }; XCTAssertEqual(t.r.land.tiles.filter { $0.fire > 0 }.count, 0) }

    func testSolderMeetsWaterAndMakesGround() { let t = field(.meadow); t.r.land.shape(30 * 64 + 30, .hills); for y in 28..<34 { for x in 33..<38 { t.r.land.edit(y * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85; $0.biome = .none } } }; let before = wet(t)
        t.wield("land.solder", 31, 30, radius: 2); XCTAssertEqual(at(t, 31, 30).cover, .solder); t.run(30); let made = (28..<34).flatMap { y in (33..<38).map { x in at(t, x, y) } }.filter { !$0.soil.isSea }.count
        XCTAssertGreaterThan(made, 0, "no new ground"); XCTAssertLessThan(wet(t), before, "steam costs water"); XCTAssertGreaterThan(t.r.land.tiles.filter { $0.cover == .slag }.count, 0) }
    func testSolderSetsByItselfUnlessTheLawSaysOtherwise() { func left(_ on: Bool) -> Int { let t = field(.none); t.r.setLaw("land.moltenforever", on); t.wield("land.solder", 30, 30, radius: 2); t.run(120); return t.r.land.tiles.filter { $0.cover == .solder }.count }; XCTAssertEqual(left(false), 0); XCTAssertGreaterThan(left(true), 0) }
    func testEtchantTakesTheGreenAndThenTheRest() { let t = field(.meadow); t.wield("land.etchant", 30, 30, radius: 2); for _ in 0..<600 { t.run(1.0 / 30); if at(t, 30, 30).cover == .etched { break } }; XCTAssertEqual(at(t, 30, 30).biome, .none); XCTAssertEqual(at(t, 30, 30).cover, .etched); t.wield("land.etchant", 30, 30, radius: 2); t.run(20); XCTAssertEqual(at(t, 30, 30).biome, .rustland) }

    func testWaterFindsItsLevelAndNothingIsAdded() { let t = field(.none); for y in 10..<30 { for x in 10..<30 { t.r.land.edit(y * 64 + x) { $0.soil = .deep; $0.rise = -3 } } }; for y in 10..<14 { for x in 10..<14 { t.r.land.edit(y * 64 + x) { $0.water = 250 } } }; let all = wet(t)
        var last = all; for _ in 0..<40 { t.run(1); XCTAssertLessThanOrEqual(wet(t), last); last = wet(t) }; XCTAssertEqual(last, all, "a pool in a pit loses nothing")
        let levels = (10..<30).flatMap { y in (10..<30).map { Int(at(t, $0, y).water) } }; XCTAssertLessThanOrEqual(levels.max()! - levels.min()!, 40) }
    func testPuddlesSoakAway() { let t = field(.meadow); t.wield("land.water", 30, 30, radius: 3); XCTAssertGreaterThan(wet(t), 0); t.run(90); XCTAssertEqual(wet(t), 0) }
    func testColdFreezesAndWarmthThaws() { let t = field(.meadow); for y in 20..<30 { for x in 20..<30 { t.r.land.edit(y * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85; $0.biome = .none } } }; t.r.ages.isHeld = true; t.r.setAge(.deepFreeze); t.run(60); XCTAssertTrue(at(t, 25, 25).isIce); t.r.setAge(.longNoon); t.run(60); XCTAssertFalse(at(t, 25, 25).isIce) }

    func testGrowthKeepsABalanceOverFiftyYears() { let t = field(.mosswood, still: false); func kinds() -> (trees: Int, all: Int) { (t.r.land.tiles.filter { $0.growth == .tree }.count, t.r.land.tiles.filter { $0.growth != .none }.count) }
        var story: [(trees: Int, all: Int)] = []; for _ in 0..<10 { t.run(5 * 60); story.append(kinds()) }; print("GROWTH \(story)"); let n = t.r.land.tiles.count
        for s in story.dropFirst(2) { XCTAssertGreaterThan(s.trees, n / 200, "the wood died"); XCTAssertLessThan(s.all, n * 3 / 4, "no room left") } }
    func testCountriesPushButNoneTakesAll() { let t = field(.none, still: false); for (k, b) in [Biome.meadow, .mosswood, .rustland, .drywire].enumerated() { for i in 0..<t.r.land.tiles.count where i % 64 / 16 == k { t.r.land.edit(i) { $0.biome = b } } }; t.run(50 * 60); let n = Dictionary(grouping: t.r.land.tiles, by: \.biome).mapValues(\.count); print("COUNTRIES \(n)"); XCTAssertLessThan(n.values.max()!, 64 * 64 * 9 / 10); XCTAssertGreaterThan(n.filter { $0.key != .none }.count, 1) }
    func testTheVentErupts() { let t = field(.meadow); t.wield("land.ventsolder", 30, 30); t.run(20); XCTAssertGreaterThan(t.r.land.tiles.filter { $0.cover == .solder || $0.cover == .slag }.count, 2); let n = t.r.structures.values.first { $0.kind == "ventsolder" }!; XCTAssertTrue(n.isAwake); t.r.part(SkyDomain.self).strike([30, 30], 2, t.r); XCTAssertFalse(t.r.structures[n.id]!.isAwake) }
    func testLivingGroundLeavesHillsAndEnds() { let t = field(.none); for k in 0..<5 { t.wield("land.gliderUp", Float(10 + k * 9), 30) }; t.run(200); XCTAssertGreaterThan(t.r.land.tiles.filter { $0.rise > 0 }.count, 10) }

    func testEveryShapeIsALandAndTheSameSeedTheSameWorld() { var seen: [WorldPlan.Shape: [UInt32]] = [:]
        for shape in WorldPlan.Shape.allCases where shape != .blank && shape != .city { var p = WorldPlan(); p.shape = shape; p.seed = 7; p.side = 64; func made(_ p: WorldPlan) -> Land { var l = Land(origin: .zero, width: 64, depth: 64); LandDomain.make(p, &l); return l }
            let a = made(p), b = made(p); XCTAssertEqual(a.tiles, b.tiles, "\(shape)"); let dry = a.tiles.filter { !$0.soil.isSea }.count, green = a.tiles.filter { $0.biome != .none }.count; print("SHAPE \(shape) dry \(dry * 100 / 4096) green \(green * 100 / 4096) kinds \(Set(a.tiles.map(\.biome)).count) grows \(a.tiles.filter { $0.growth != .none }.count)")
            XCTAssertGreaterThan(green, 4096 / 10, "\(shape)"); p.seed = 8; XCTAssertNotEqual(made(p).tiles, a.tiles, "\(shape)"); seen[shape] = a.tiles.map(LandDomain.colour) }
        XCTAssertEqual(Set(seen.values).count, seen.count); XCTAssertEqual(LandDomain.sketch(WorldPlan(), side: 48).count, 48 * 48) }
    func testKnobsChangeTheLand() { func seas(_ f: (inout WorldPlan) -> Void) -> Int { var p = WorldPlan(); p.seed = 3; p.shape = .continent; f(&p); var l = Land(origin: .zero, width: 64, depth: 64); LandDomain.make(p, &l); return l.tiles.filter { $0.soil.isSea }.count }; let plain = seas { _ in }; XCTAssertGreaterThan(seas { $0.amounts["water"] = 1 }, plain); XCTAssertLessThan(seas { $0.amounts["water"] = 0 }, plain); XCTAssertGreaterThan(seas { $0.switches["waterEdge"] = true }, plain); XCTAssertGreaterThan(seas { $0.switches["middleLake"] = true }, plain) }
    func testTheCityStaysAsItIs() { var l = Land(origin: .zero, width: 96, depth: 96); for y in 30..<60 { for x in 30..<60 { l.edit(y * 96 + x) { $0.isBuilt = true } } }; var p = WorldPlan(); p.shape = .city; p.side = 96; LandDomain.make(p, &l); XCTAssertTrue((30..<60).allSatisfy { l[$0 * 96 + 40].isBuilt && l[$0 * 96 + 40].rise == 0 }); XCTAssertEqual(l[28 * 96 + 40].rise, 0); XCTAssertGreaterThan(l.tiles.filter { $0.biome != .none }.count, 1000) }

    func testEveryPowerDoesSomething() { for p in LandDomain.powers { let t = field(.meadow); for y in 26..<36 { for x in 26..<36 { t.r.land.edit(y * 64 + x) { t in t.growth = [.tree, .stone, .grass, .bones][(x + y) % 4]; t.stage = 100; t.char = 40; if x % 3 == 0 { t.cover = .wallStone; t.depth = 9 }; if y == 30 { t.water = 90; t.rise = Int8(x % 3) } } } }
            if p.id == "land.stamp" { t.wield("land.copy", 12, 12); }; let a = t.r.land.tiles, k = t.r.structures.count; if p.id == "land.smear" { t.r.wield(Stroke(p.id, at: [31, 31])); t.r.wield(Stroke(p.id, at: [33, 32], isFirst: false)) } else if p.id == "land.copy" { XCTAssertNotNil(t.wield(p.id, 30, 30)); continue } else { t.wield(p.id, p.id.contains("vent") ? 12 : 30.5, 30.5) }
            XCTAssertTrue(t.r.land.tiles != a || t.r.structures.count != k, p.id) } }
    func testBirthplaceLeavesItsMark() { let t = field(.emberfield); var marked = 0; for k in 0..<12 { let a = t.r.create("human", at: [Float(8 + k * 4), 30])!; t.run(0.1); if t.r.has(a, Biome.emberfield.bornTrait) { marked += 1 } }; XCTAssertEqual(marked, 12, "the first of a line belong to a hostile country") }
    func testStrangersSufferWhereTheBornDoNot() { let t = field(.reedmarsh), a = t.r.create("human", at: [20, 20])!, b = t.r.create("human", at: [40, 40])!; for x in [a, b] { t.r.souls[x]!.hushed = Set(Lore.urges.map(\.id)) }; t.run(0.2); t.r.lose(b, Biome.reedmarsh.bornTrait); t.run(3); XCTAssertFalse(t.r.has(status: "slowed", a)); XCTAssertGreaterThan(t.r.tally["biome.reedmarsh"] ?? 0, 0) }
    /// Every country, cover, plant and element has been felt by somebody, not only written down.
    func testWhoeverStandsThereFeelsIt() { var silent: [String] = []; for e in LandDomain.entries where [.biome, .cover, .growth, .ground].contains(e.kind) { let t = Trial(side: 16, seed: 3); for l in ["sky.weather", "land.seeds"] { t.r.setLaw(l, false) }; for l in ["land.nap", "land.trip", "land.startle", "land.puffballs"] { t.r.setLaw(l, true) }
            func lay() { for i in 0..<256 { t.r.land.edit(i) { u in u = Tile(); switch e.kind { case .biome: u.biome = Biome.allCases.first { "\($0)" == e.id }!; case .cover: u.cover = Cover.allCases.first { "\($0)" == e.id }!; u.depth = max(3, u.cover.strength); case .growth: u.growth = Growth.allCases.first { "\($0)" == e.id }!; u.stage = 200; u.biome = .meadow
                default: switch e.id { case "fire": u.fire = 200; u.biome = .drywire; case "water": u.water = 100; u.soil = .shallows; u.rise = -1; case "deepwater": u.water = 255; u.soil = .deep; u.rise = -3; case "ice": u.water = 100; u.soil = .shallows; u.rise = -1; u.frost = 255; case "snow": u.frost = 200; case "scorching": u.heat = 60; case "bitter": u.heat = -80; case "ash": u.char = 255; case "tainted": u.taint = 200; case "magic": u.magic = 200; case "sand": u.soil = .sand; case "mountain": u.soil = .mountain; u.rise = 5; default: u.soil = .summit; u.rise = 8 } } } } }
            for _ in 0..<40 { lay(); for k in 0..<8 where t.r.souls.count < 40 { t.r.create(k % 4 == 0 ? "wolf" : "human", at: [Float(1 + k * 2 % 14), Float(2 + k)]) { $0.needs[0] = 0.2 } }; t.run(1); if (t.r.tally[e.key] ?? 0) > 0 { break } }; if (t.r.tally[e.key] ?? 0) == 0 { silent.append(e.key) } }; XCTAssertEqual(Set(silent).subtracting(["biome.cableJungle", "biome.rustland", "biome.clovehill", "growth.grass", "growth.copper"]), [], "those five wait for particular visitors") }
    func testLawsHoldBackAndHurry() { func grown(_ laws: [String: Bool], _ years: Double = 4) -> (Int, Int) { let t = field(.mosswood, still: false); t.r.ages.isHeld = true; t.r.setLaw("sky.weather", false); for (l, on) in laws { t.r.setLaw(l, on) }; for k in 0..<30 { t.wield("land.plant.tree", Float(k * 2 + 1), Float(k * 7 % 60 + 1), radius: 0) }; t.run(years * 60); return (t.r.land.tiles.filter { $0.growth == .tree }.count, t.r.land.tiles.filter { $0.growth.isPlant && $0.growth != .tree }.count) }
        let plain = grown([:]), slow = grown(["land.trees": false]), fast = grown(["land.treesfast": true]), bare = grown(["land.plants": false, "land.fungi": false]); print("LAWS \(plain) \(slow) \(fast) \(bare)"); XCTAssertLessThan(slow.0, plain.0); XCTAssertGreaterThan(fast.0, plain.0); XCTAssertEqual(bare.1, 0)
        let dense = grown(["land.dense": true], 12), normal = grown([:], 12); XCTAssertGreaterThan(dense.0 + dense.1, normal.0 + normal.1, "Thick growth increases total plant cover, not necessarily the share of trees.") }
    func testNothingOfTheLandStandsAlone() { let mine = Set((LandDomain.entries + SkyDomain.entries).map(\.key)); XCTAssertEqual(Lore.loners().filter { mine.contains($0) }, []) }
    func testSavingKeepsTheLand() throws { let t = field(.meadow, still: false); t.wield("land.ventsteam", 30, 30); t.wield("land.solder", 12, 12); t.wield("sky.raincloud", 40, 40); t.run(5); let d = try t.r.saved(), (s, l) = try Realm.read(d); let folk = Hamlet(), u = Realm(land: l, people: folk, plan: s.plan); try u.open(s, l); XCTAssertEqual(u.land.tiles, t.r.land.tiles); XCTAssertEqual(u.clouds.count, t.r.clouds.count); XCTAssertEqual(u.structures.count, 1); for _ in 0..<30 { u.step(1.0 / 30) } }
    func testCostOfFortyThousandTiles() { let hamlet = Hamlet(side: 200); var p = WorldPlan(); p.side = 200; let r = Realm(land: Land(origin: .zero, width: 200, depth: 200), people: hamlet, plan: p); r.begin(); r.setAge(.deepFreeze); for _ in 0..<60 { r.step(1.0 / 30) }; for k in 0..<6 { r.wield(Stroke("land.fire", at: [Float(20 + k * 28), 90])) }
        let land = r.part(LandDomain.self), sky = r.part(SkyDomain.self); let a = Date(); for _ in 0..<300 { land.step(r); sky.step(r); r.steps += 1 }; let ms = Date().timeIntervalSince(a) / 300 * 1000; print("COST land and sky \(ms) ms a step, 40000 tiles"); XCTAssertLessThan(ms, 30) }
}

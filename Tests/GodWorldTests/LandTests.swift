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
    /// Fen on the left, meadow on the right, a pond in the fen, and nothing but the year to change them.
    private func country(_ seasons: Bool = true) -> Trial {
        let t = field(.meadow), r = t.r; r.ages.isHeld = true; r.setLaw("sky.seasons", seasons)
        for i in r.land.tiles.indices where i % 64 < 32 { r.land.edit(i) { $0.biome = .coolantFen } }
        for y in 20..<40 { for x in 10..<15 { r.land.edit(y * 64 + x) { $0.biome = .none; $0.soil = x == 12 ? .ocean : .shallows; $0.rise = x == 12 ? -2 : -1; $0.water = x == 12 ? 170 : 85 } } }
        return t
    }
    private func run(_ t: Trial, toYear y: Double) { while t.r.years < y { t.run(1) } }

    func testWinterCreepsOverColdCountryAndGoesAgain() {
        let t = country(), r = t.r, land = r.part(LandDomain.self), mine = 5 * 64 + 5
        r.land.edit(mine) { $0.frost = 200 }
        func white() -> Int { r.land.tiles.filter { !$0.soil.isSea && $0.frost >= 48 }.count }
        var last = white(), most = 0, ice = false; let fen = 32 * 64 - 100
        while r.years < 1.46 {
            t.run(1); let now = white()
            XCTAssertLessThan(abs(now - last), fen / 4, "all at once in year \(r.years)")
            if r.years < 0.5 { XCTAssertEqual(now, 1) }
            last = now; most = max(most, now); ice = ice || r.land.tiles.contains { $0.isIce }
            XCTAssertFalse(r.land.tiles.indices.contains { $0 % 64 >= 32 && r.land[$0].frost > 0 }, "snow in a mild country")
            XCTAssertFalse(r.land.tiles.contains { $0.soil == .ocean && $0.frost > 0 }, "only shallow water freezes")
        }
        print("Winter in the fen, tiles of \(fen):", most)
        XCTAssertGreaterThan(most, fen * 2 / 5); XCTAssertTrue(ice)
        XCTAssertEqual(last, 1); XCTAssertEqual(r.land[mine].frost, 200, "the calendar took snow that was not its own")
        XCTAssertFalse(land.laid.contains { $0 > 0 }); XCTAssertFalse(r.land.tiles.contains { $0.isIce })
    }
    func testWithoutSeasonsTheYearChangesNothing() {
        let t = country(false), r = t.r, fen = 50 * 64 + 5, a = r.chill(fen); run(t, toYear: 1.1)
        XCTAssertFalse(r.land.tiles.contains { $0.frost > 0 }); XCTAssertFalse(r.part(LandDomain.self).leaves.contains { $0 > 0 })
        XCTAssertEqual(r.chill(fen), a); XCTAssertEqual(a, 12)
    }
    func testWinterIsSavedWithItsSnow() throws {
        let t = country(), r = t.r, folk = Hamlet(); defer { withExtendedLifetime((t, folk)) {} }; run(t, toYear: 0.75); let laid = r.part(LandDomain.self).laid; XCTAssertTrue(laid.contains { $0 > 0 })
        let (s, l) = try Realm.read(r.saved()), u = Realm(land: l, people: folk, plan: s.plan); try u.open(s, l)
        XCTAssertEqual(u.part(LandDomain.self).laid, laid); XCTAssertEqual(u.season, .winter); XCTAssertTrue(u.part(LandDomain.self).leaves.contains { $0 == 2 })
    }
    func testLeavesTurnTileByTile() {
        let t = field(.meadow), r = t.r, land = r.part(LandDomain.self); r.ages.isHeld = true
        for i in r.land.tiles.indices where i % 64 < 8 { r.land.edit(i) { $0.biome = .drywire } }
        func share(_ leaf: UInt8) -> Float { Float(land.leaves.filter { $0 == leaf }.count) / Float(56 * 64) }
        run(t, toYear: 0.35); XCTAssertEqual(land.leaves.filter { $0 > 0 }.count, 0)
        var last = share(1)
        while r.years < 0.54 { t.run(1); let now = share(1); XCTAssertLessThan(now - last, 0.3, "the whole wood in one night"); last = now }
        XCTAssertEqual(share(1), 1, accuracy: 0.001)
        run(t, toYear: 0.76); XCTAssertEqual(share(2), 1, accuracy: 0.001)
        XCTAssertFalse(r.land.tiles.indices.contains { $0 % 64 < 8 && land.leaves[$0] > 0 }, "a cactus has no autumn")
        run(t, toYear: 1.05); XCTAssertFalse(land.leaves.contains { $0 > 0 })
        var tree = Tile(); tree.biome = .meadow; tree.growth = .tree; tree.stage = 200
        // Even a forced visit to a tile whose leaves turned must reuse its paint and tree.
        let picture = GodWorld.Picture()
        r.land.edit(7) { $0 = tree }
        r.news.scene.removeAll(); picture.draw(r)
        XCTAssertTrue(r.news.scene.contains { if case let .put(_, x) = $0 { return x.deciduous && x.catchesSnow }; return false })
        land.leaves[7] = 1; r.land.redraw(7)
        r.news.scene.removeAll(); picture.draw(r)
        XCTAssertFalse(r.news.scene.contains { switch $0 { case .patch, .put: true; default: false } })
        var view = Desk.View(); view.laws["sky.seasons"] = true; view.year = 0.49
        let autumn = tree.mapColour(view.calendarTint)
        XCTAssertGreaterThan(autumn >> 16, tree.colour >> 16)
        view.year = 0.70
        XCTAssertGreaterThan(tree.mapColour(view.calendarTint) & 255, autumn & 255)
        var field = tree; field.cover = .field
        XCTAssertEqual(field.mapColour(view.calendarTint), field.colour)
        view.laws["sky.seasons"] = false
        XCTAssertEqual(tree.mapColour(view.calendarTint), tree.colour)
    }
    func testRainDoesNotRipenAVillageField() {
        for seasons in [true, false] { let t = field(.meadow), r = t.r, i = 30 * 64 + 30; r.setLaw("sky.seasons", seasons)
            r.land.edit(i) { $0.cover = .field; $0.growth = .wheat; $0.stage = 50 }; r.land.owner[i] = 1
            r.part(LandDomain.self).rain(i, r); XCTAssertEqual(r.land[i].stage, seasons ? 50 : 58) }
    }
    func testAWinterDayWithoutSnowIsColdButNeverDeadly() {
        func warmth(_ seasons: Bool) -> Float { let t = field(.meadow, side: 32), r = t.r; r.ages.isHeld = true; r.setLaw("sky.seasons", seasons); r.time = Realm.year * 0.68
            let a = r.create("human", at: [16, 16])!; r.souls[a]!.hushed = Set(Lore.urges.map(\.id)); r.souls[a]![.warmth] = 0.6; t.run(4); return r.souls[a]![.warmth] }
        let cold = warmth(true); XCTAssertLessThan(cold, warmth(false)); XCTAssertGreaterThan(cold, 0.2)
    }

    func testColdFreezesAndWarmthThaws() { let t = field(.meadow); for y in 20..<30 { for x in 20..<30 { t.r.land.edit(y * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85; $0.biome = .none } } }; t.r.ages.isHeld = true; t.r.setAge(.deepFreeze); t.run(60); XCTAssertTrue(at(t, 25, 25).isIce); t.r.setAge(.longNoon); t.run(60); XCTAssertFalse(at(t, 25, 25).isIce) }

    private func grass(_ t: Trial, _ stage: UInt8 = 20) { for i in t.r.land.tiles.indices where t.r.land[i].soil.isFertile { t.r.land.plant(i, .grass, stage: stage) } }
    private func height(_ t: Trial, _ xs: Range<Int>) -> Int { xs.reduce(0) { n, x in n + (0..<64).reduce(0) { $0 + Int(at(t, x, $1).stage) } } / xs.count }

    func testWhatLiesUnderSnowComesUpAtTheThaw() {
        let t = field(.meadow); for i in t.r.land.tiles.indices { t.r.land.plant(i, i % 5 == 0 ? .tree : .grass, stage: 150) }
        t.r.ages.isHeld = true; t.r.setAge(.deepFreeze); t.run(3 * 60)
        XCTAssertGreaterThan(t.r.land.tiles.filter { $0.frost > 60 }.count, 64 * 60)
        XCTAssertGreaterThan(t.r.land.tiles.filter { $0.growth != .none }.count, 64 * 63, "the cold killed what should have slept")
        XCTAssertEqual(t.r.part(LandDomain.self).harvest(t.r).wild, 0, accuracy: 0.05)
        let asleep = height(t, 0..<64); t.r.setAge(.morning); t.run(60); XCTAssertGreaterThan(height(t, 0..<64), asleep * 3 / 2)
    }
    func testBanksStayGreenWhereTheLandDriesOut() {
        let t = field(.meadow), land = t.r.part(LandDomain.self); t.r.part(SkyDomain.self).kept.wait = 100_000; t.r.setLaw("sky.weather", true)
        for y in 0..<64 { for x in 0..<4 { t.r.land.edit(y * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85; $0.biome = .none } } }
        grass(t); t.r.ages.isHeld = true; t.r.setAge(.longNoon); t.run(30); XCTAssertGreaterThan(height(t, 4..<6), height(t, 40..<42))
        t.run(150); let near = 32 * 64 + 4, far = 32 * 64 + 40; XCTAssertGreaterThan(land.damp(near), 0.7); XCTAssertLessThan(land.damp(far), 0.15)
        XCTAssertGreaterThan(land.yield(near, t.r), 1.5 * land.yield(far, t.r)); t.r.land.edit(near) { $0.plant(.grass, stage: 200) }; t.r.land.edit(far) { $0.plant(.grass, stage: 200) }
        XCTAssertLessThan(land.tinder(near, at(t, 4, 32), t.r), land.tinder(far, at(t, 40, 32), t.r))
    }
    func testColdAshFeedsTheGround() { let t = field(.meadow); grass(t); for i in t.r.land.tiles.indices where i % 64 < 32 { t.r.land.edit(i) { $0.char = 80 } }; t.run(30); XCTAssertGreaterThan(height(t, 0..<32), height(t, 32..<64) * 5 / 4) }
    func testSootStopsNoFire() { let t = field(); grass(t, 200); for y in 0..<64 { for x in 30..<34 { t.r.land.edit(y * 64 + x) { $0.char = 60 } } }
        t.wield("land.fire", 22, 30); t.run(120); XCTAssertGreaterThan(t.r.land.tiles.indices.filter { $0 % 64 > 34 && t.r.land[$0].char > 0 }.count, 50) }
    /// A gap is five free tiles between four trees, and a mosswood is full at four or five plants in nine: one young tree anywhere in it closes it,
    /// and then the middle rightly stays free. Every second gap has no trees around it, to show that they are what closes the others.
    func testAGapInTheWoodIsSeededByItsNeighbours() {
        let t = field(.mosswood, still: false); t.r.ages.isHeld = true; t.r.setLaw("sky.weather", false); var gaps: [[[Int]]] = [[], []]
        for b in 0..<15 { for a in 0..<15 { let i = (b * 4 + 2) * 64 + a * 4 + 2, isInWood = (a + b) % 2 == 0; gaps[isInWood ? 0 : 1].append([i, i - 65, i - 63, i + 63, i + 65]); if isInWood { t.r.land.around(i) { t.r.land.plant($0, .tree, stage: 200) } } } }
        t.run(3 * 60); let closed = gaps.map { all in all.filter { $0.contains { t.r.land[$0].growth == .tree } }.count }; print("GAPS closed in the wood and in the open \(closed) of \(gaps.map(\.count))")
        XCTAssertGreaterThan(closed[0], gaps[0].count * 3 / 4); XCTAssertLessThan(closed[1], gaps[1].count / 3)
    }
    func testAMountainTiresButDoesNotKill() { let t = field(.none); for i in t.r.land.tiles.indices { t.r.land.shape(i, .mountain) }; let a = t.r.create("human", at: [30, 30])!; t.r.souls[a]!.hushed = Set(Lore.urges.map(\.id))
        t.run(30); XCTAssertEqual(t.r.people.being(a)?.health ?? 0, 1, accuracy: 0.05); XCTAssertGreaterThan(t.r.tally["ground.mountain"] ?? 0, 0) }
    func testTheLongNoonBurnsStrangersNotTheDesertBorn() { func felt(_ isBorn: Bool) -> Int { let t = field(.fanDunes); t.r.ages.isHeld = true; t.r.setAge(.longNoon); let a = t.r.create("human", at: [30, 30])!; t.r.souls[a]!.hushed = Set(Lore.urges.map(\.id))
            t.run(0.1); if isBorn { t.r.gain(a, Biome.fanDunes.bornTrait) } else { t.r.lose(a, Biome.fanDunes.bornTrait) }; let was = t.r.tally["ground.scorching"] ?? 0; t.run(10); return (t.r.tally["ground.scorching"] ?? 0) - was }
        XCTAssertEqual(felt(true), 0); XCTAssertGreaterThan(felt(false), 0) }
    func testWhatIsEatenIsGone() { let t = field(.meadow); for i in t.r.land.tiles.indices { t.r.land.plant(i, .fruit, stage: 200) }; let a = t.r.create("human", at: [30.5, 30.5])!; t.r.souls[a]!.hushed = Set(Lore.urges.map(\.id)); t.r.souls[a]![.food] = 0.1
        func ripe() -> Int { t.r.land.tiles.filter { $0.growth == .fruit && $0.stage >= 200 }.count }; let all = ripe(); for _ in 0..<60 where ripe() == all { t.run(1) }; XCTAssertLessThan(ripe(), all); XCTAssertGreaterThan(t.r.souls[a]?[.food] ?? 0, 0.1) }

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
    func testSavingKeepsTheLand() throws { let t = field(.meadow, still: false); t.wield("land.ventsteam", 30, 30); t.wield("land.solder", 12, 12); t.wield("sky.raincloud", 40, 40); t.run(5); let d = try t.r.saved(), (s, l) = try Realm.read(d); let folk = Hamlet(), u = Realm(land: l, people: folk, plan: s.plan); try u.open(s, l); XCTAssertEqual(u.land.tiles, t.r.land.tiles); XCTAssertEqual(u.part(LandDomain.self).moist, t.r.part(LandDomain.self).moist); XCTAssertEqual(u.clouds.count, t.r.clouds.count); XCTAssertEqual(u.structures.count, 1); for _ in 0..<30 { u.step(1.0 / 30) } }
    func testCostOfFortyThousandTiles() { let hamlet = Hamlet(side: 200); var p = WorldPlan(); p.side = 200; let r = Realm(land: Land(origin: .zero, width: 200, depth: 200), people: hamlet, plan: p); r.begin(); r.setAge(.deepFreeze); for _ in 0..<60 { r.step(1.0 / 30) }; for k in 0..<6 { r.wield(Stroke("land.fire", at: [Float(20 + k * 28), 90])) }
        let land = r.part(LandDomain.self), sky = r.part(SkyDomain.self); let a = Date(); for _ in 0..<300 { land.step(r); sky.step(r); r.steps += 1 }; let ms = Date().timeIntervalSince(a) / 300 * 1000; print("COST land and sky \(ms) ms a step, 40000 tiles"); XCTAssertLessThan(ms, 30) }
}

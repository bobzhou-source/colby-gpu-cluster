import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

/// Villages over the years. The ground, the hunger and the regrowth here are stand-ins: TEST DATA.
final class TownsTests: XCTestCase {
    /// Meadow with trees, fruit and rocks; `sea` says where water is.
    private func country(_ side: Int = 64, seed: UInt64 = 1, integrated: Bool = false, sea: @escaping (SIMD2<Float>) -> Bool = { _ in false }) -> Trial { let t = Trial(side: side, seed: seed); t.hamlet.water = sea
        if !integrated {
            // The meadow and live() supply the terrain, regrowth and hunger in these town scenarios.
            for part in Realm.kinds where part.name != "towns" { t.r.laws["hand.run." + part.name] = false }
            t.r.feeder = nil; t.r.thinker = nil; t.r.ages.isHeld = true
        }
        for i in 0..<t.r.land.tiles.count { let p = t.r.land.middle(i), h = Dice.hash(UInt64(i), seed) % 100; t.r.land.edit(i) { if sea(p) { $0.soil = .shallows } else { switch h { case 0..<10: $0.growth = .tree; $0.stage = 200; case 10..<13: $0.growth = .fruit; $0.stage = 200; case 13..<15: $0.growth = .stone; $0.stage = 240; case 15..<17: $0.growth = .flower; default: break } } } }; return t }
    private func towns(_ t: Trial) -> TownsDomain { t.r.part(TownsDomain.self) }
    /// Seconds in which people get hungry and trees grow back, as long as nobody else sees to it.
    private func live(_ t: Trial, _ seconds: Int, regrow: Bool = true, _ each: (Int) -> Void = { _ in }) { let r = t.r; for s in 0..<seconds { t.run(1); each(s); if r.feeder == nil { for id in r.souls.keys.sorted(by: { $0.index < $1.index }) where r.isAlive(id) { r.souls[id]![.food] = max(0, r.souls[id]![.food] - 1 / 120); r.souls[id]![.sleep] = max(0, r.souls[id]![.sleep] - 1 / 150); if r.souls[id]![.food] == 0 { r.harm(id, 100 / 60, .hunger) } } }
            if regrow, s % 5 == 0 { for i in 0..<r.land.tiles.count { let g = r.land[i]; if g.growth == .tree, g.stage < 200 { r.land.edit(i) { $0.stage = min(200, $0.stage + 5) } } else if g.growth == .bush { r.land.edit(i) { if $0.stage >= 195 { $0.growth = .fruit; $0.stage = 200 } else { $0.stage += 10 } } } } } } }
    @discardableResult private func band(_ t: Trial, _ n: Int, _ x: Float, _ y: Float) -> [BodyID] { (0..<n).compactMap { k in t.r.create("human", at: [x + Float(k % 4), y + Float(k / 4)]) { $0.name = "P\(k)" } } }
    private func tell(_ t: Trial, _ label: String) { let d = towns(t); for v in d.order { let g = t.r.groups[v]!, k = d.towns[v]!; var kinds: [String: Int] = [:], jobs: [String: Int] = [:]; for s in k.builds { let x = t.r.structures[s]!; kinds[x.kind + "\(x.tier)" + (x.health <= 0 ? "ruin" : x.done < 1 ? "…" : ""), default: 0] += 1 }; for id in d.people(v, t.r) { jobs[t.r.souls[id]!.job, default: 0] += 1 }; print("TOWN \(label) y\(Int(t.r.years)) \(g.name) people \(d.people(v, t.r).count) beds \(k.beds) food \(d.food(v, t.r)) land \(k.zone.count) fields \(k.fields.count) goods \(g.goods.filter { $0.value > 0 }.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue) \($0.value)" }) builds \(kinds.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }) jobs \(jobs.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" })") }; for h in t.r.history.suffix(6) { print("  SAID \(Int(h.year)) \(h.text)") } }
    private func dry(_ t: Trial) { for x in t.r.structures.values where Blueprint.all[x.kind] != nil { for i in towns(t).covers(x, t.r) { XCTAssertFalse(t.r.land[i].soil.isSea, "\(x.kind) stands in the sea") } } }

    func testTenPeopleFoundAVillageThatFeedsItselfAndGrowsForSixtyYears() { let t = country(80); band(t, 10, 38, 38); let d = towns(t); live(t, 60); XCTAssertFalse(d.order.isEmpty, "nobody lit a fire"); XCTAssertEqual(Set(t.r.souls.values.map { $0[.village] }).count, 1, "all in one village"); var worst = 1.0, starved = 0
        for k in 1...6 { live(t, k == 1 ? 540 : 600); if k == 6 { tell(t, "sixty") }; let all = d.order.reduce(0) { $0 + d.people($1, t.r).count }; let roofed = t.r.souls.filter { t.r.isAlive($0.key) && $0.value.home != 0 }.count; starved = t.r.souls.filter { !t.r.isAlive($0.key) && $0.value[.food] == 0 }.count; worst = min(worst, Double(roofed) / Double(max(1, all))) }
        let all = d.order.reduce(0) { $0 + d.people($1, t.r).count }; XCTAssertGreaterThan(all, 25); XCTAssertGreaterThan(worst, 0.6, "people without a roof"); for (id, s) in t.r.souls where !t.r.isAlive(id) { print("DEAD \(s.name) food \(s[.food]) urge \(s.urge) job \(s.job) village \(s[.village]) at \(t.r.place(id) ?? .zero) \(s.thoughts.suffix(3).map(\.text))") }; XCTAssertEqual(starved, 0, "somebody starved"); XCTAssertGreaterThan(d.order.reduce(0) { $0 + d.food($1, t.r) }, all / 2)
        XCTAssertTrue(t.r.structures.values.contains { $0.kind == "hall" && $0.done >= 1 }); XCTAssertTrue(t.r.structures.values.contains { $0.kind == "house" && $0.tier >= 2 }); XCTAssertTrue(t.r.land.tiles.contains { $0.cover == .road }); dry(t) }

    func testBurnedFieldsBringFamine() { let t = country(); band(t, 10, 30, 30); let d = towns(t); live(t, 420); let v = d.order[0]; tell(t, "before"); XCTAssertNil(t.r.groups[v]!.numbers["famine"]); XCTAssertGreaterThan(d.towns[v]!.fields.count, 5)
        for i in 0..<t.r.land.tiles.count where t.r.land[i].growth == .fruit || t.r.land[i].growth == .flower || t.r.land[i].growth == .mushroom { t.r.land.edit(i) { $0.growth = .none } }; var hadFamine = false, hungry: Float = 1; for g in Good.allCases where g.isFood { t.r.groups[v]!.goods[g] = 0 }
        live(t, 240, regrow: false) { s in if s % 4 == 0 { for i in 0..<t.r.land.tiles.count where t.r.land[i].growth == .wheat { t.r.land.edit(i) { $0.growth = .none; $0.stage = 0; $0.fire = 0; $0.char = 255 } } }; if t.r.groups[v]?.numbers["famine"] != nil { hadFamine = true }; hungry = min(hungry, t.r.souls.values.map { $0[.food] }.reduce(0, +) / Float(t.r.souls.count)) }
        tell(t, "burned"); XCTAssertTrue(hadFamine); XCTAssertLessThan(hungry, 0.3); XCTAssertTrue(t.r.history.contains { $0.text.contains("Famine") }) }

    /// Two shores with a channel between them.
    private func shores() -> (Trial, Ref, Ref) { let t = country(64) { $0.x > 27 && $0.x < 36 }; let a = band(t, 8, 12, 30), b = band(t, 8, 48, 30), d = towns(t); let v = d.settle(a[0], at: [16.5, 30.5], t.r)!, w = d.settle(b[0], at: [48.5, 30.5], t.r)!; for id in a.dropFirst() { t.r.join(id, .village, v) }; for id in b.dropFirst() { t.r.join(id, .village, w) }; XCTAssertNotNil(d.raise("dock", t.r.land.index([25.5, 30.5])!, v, tier: 1, done: 1, t.r)); XCTAssertNotNil(d.raise("dock", t.r.land.index([36.5, 30.5])!, w, tier: 1, done: 1, t.r)); return (t, v, w) }
    func testABoatTradesBetweenTwoShores() { let (t, v, w) = shores(), d = towns(t); for x in [v, w] { t.r.groups[x]!.goods = [.wood: 60, .grain: 40] }; t.r.groups[v]!.goods[.honey] = 60; t.r.groups[w]!.goods[.stone] = 90; t.r.groups[w]!.money = 0; var sawAboard = false
        live(t, 240) { _ in if d.boats.contains(where: { $0.value.kind == "tradeBoat" && !$0.value.cargo.isEmpty && t.r.land[t.r.land.index(t.r.structures[$0.key]!.middle)!].soil.isSea }) { sawAboard = true } }; tell(t, "trade"); XCTAssertTrue(sawAboard); XCTAssertGreaterThan(t.r.groups[w]!.goods[.honey] ?? 0, 0, "nothing came across"); XCTAssertGreaterThan(t.r.groups[v]!.numbers["trades"] ?? 0, 0); XCTAssertLessThan(t.r.groups[v]!.goods[.honey] ?? 0, 60); dry(t) }
    func testAFerryTakesPeopleAcross() { let (t, v, _) = shores(), d = towns(t); t.r.groups[v]!.goods = [.wood: 60, .grain: 60]; var ids: [BodyID] = []; for _ in 0..<120 where ids.isEmpty { live(t, 1); if d.towns[v]!.boats.contains(where: { t.r.structures[$0]?.kind == "ferryBoat" }) { ids = Array(d.people(v, t.r).prefix(3)); XCTAssertTrue(d.ferry(ids, from: v, to: [50, 12], t.r)) } }; XCTAssertEqual(ids.count, 3); var across = Set<BodyID>(); live(t, 100) { _ in for id in ids where t.r.place(id)!.x >= 36 && !t.r.people.being(id)!.isIndoors { across.insert(id) } }; XCTAssertEqual(across.count, 3, "left on the wrong shore"); for id in ids { XCTAssertFalse(t.r.people.being(id)!.isIndoors && d.inside[id] == nil) } }

    func testARuinedHouseIsBuiltAgain() { let t = country(); band(t, 10, 30, 30); let d = towns(t); live(t, 200); guard let s = t.r.structures.values.filter({ $0.kind == "house" && $0.done >= 1 }).map(\.id).min() else { return XCTFail("no house") }; t.r.batter(s, 9); t.run(1); XCTAssertLessThanOrEqual(t.r.structures[s]!.health, 0); XCTAssertTrue(t.r.structures[s]!.residents.isEmpty)
        // Once it stands again it may be enlarged, and people live in it meanwhile.
        var wasWhole = false; live(t, 400) { _ in if let x = t.r.structures[s], x.health > 0, x.done >= 1 { wasWhole = true } }; tell(t, "ruin"); XCTAssertTrue(wasWhole); XCTAssertTrue(d.works(s, t.r)); XCTAssertGreaterThan(t.r.structures[s]?.numbers["again"] ?? 0, 0); XCTAssertNil(t.r.structures[s]?.numbers["fell"]); _ = d }
    func testWhatIsBegunIsFinishedUnlessThereIsHunger() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r); town.beds = 20; r.groups[v]!.numbers["homeless"] = 0; r.groups[v]!.numbers["adults"] = 8
        fill(v, for: 0.9, t); d.hire(town, r); XCTAssertEqual(town.roofers, 0)
        let s = try XCTUnwrap(d.raise("house", try XCTUnwrap(r.land.index([12.5, 36.5])), v, done: 0.35, r)); r.structures[s]!.numbers["open"] = 1
        d.hire(town, r); XCTAssertEqual(town.roofers, 1); XCTAssertTrue(d.people(v, r).contains { r.souls[$0]!.job == "builder" })
        r.groups[v]!.goods = [:]; d.hire(town, r); XCTAssertEqual(town.roofers, 0)
    }
    func testABadHarvestIsToldOnceAfterAGoodOneAndFishCounts() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), folk = d.people(v, r); var year = 0.0
        func harvest(_ years: Float, besides: Double = 0) -> Int { year += 1; r.time = Realm.year * year; town.isReaping = false; town.isCounted = false; r.groups[v]!.numbers["harvest"] = 40; r.groups[v]!.numbers["besides"] = besides * Double(folk.count); r.groups[v]!.numbers["besides.months"] = 120
            d.judge(town, folk, years, r); return r.history.filter { $0.text.contains("it is too small") }.count }
        XCTAssertEqual(harvest(1.2), 0); XCTAssertEqual(harvest(0.4, besides: 0.8), 0, "fish feeds them too"); XCTAssertEqual(harvest(0.4), 1); XCTAssertEqual(harvest(0.4), 1, "the second bad one is no news")
        XCTAssertEqual(harvest(1.2), 1); XCTAssertEqual(harvest(0.4), 2)
    }
    func testFireCrewFetchesWellWaterOrBeatsSmallFlames() throws {
        for wet in [true, false] {
            let t = country(), r = t.r, d = towns(t), folk = band(t, 8, 30, 30)
            let v = try XCTUnwrap(d.settle(folk[0], at: [31, 31], r))
            for id in folk.dropFirst() { r.join(id, .village, v) }
            for id in folk { r.souls[id]!.job = "farmer"; r.renew(id) }
            r.gain(folk[0], "coward"); r.souls[folk[1]]!.isGrown = false
            let i = try XCTUnwrap(r.land.index([33, 31]))
            let house = try XCTUnwrap(d.raise("house", i, v, done: 1, r))
            if wet { _ = try XCTUnwrap(d.raise("well", try XCTUnwrap(r.land.index([30, 32])), v, done: 1, r)) }
            r.laws["hand.run.gifts"] = true
            let origin = try XCTUnwrap(r.structures[house]?.middle)
            let before = try folk.prefix(2).map { simd_distance(try XCTUnwrap(r.place($0)), origin) }
            d.rezone(r); d.ignite(house, nil, r)
            live(t, 1)
            for (id, start) in zip(folk, before) {
                XCTAssertGreaterThan(simd_distance(try XCTUnwrap(r.place(id)), origin), start)
            }
            XCTAssertTrue(folk.contains { r.souls[$0]?.job == "firefighter" })
            XCTAssertNotEqual(r.souls[folk[0]]?.job, "firefighter")
            XCTAssertNotEqual(r.souls[folk[1]]?.job, "firefighter")
            live(t, 14)
            let saved = try XCTUnwrap(r.structures[house])
            XCTAssertEqual(saved.fire, 0); XCTAssertGreaterThan(saved.health, 0)
            XCTAssertEqual(r.land[i].water > 0, wet)
            XCTAssertFalse(try XCTUnwrap(d.towns[v]).isAlarmed)
            XCTAssertTrue(r.history.contains { $0.subject == .group(v) && $0.text.contains("buckets") })
        }
    }

    func testOneBurningFieldRaisesTheAlarm() throws {
        let t = country(), r = t.r, d = towns(t), folk = band(t, 4, 30, 30)
        let v = try XCTUnwrap(d.settle(folk[0], at: [31, 31], r))
        for id in folk.dropFirst() { r.join(id, .village, v) }
        let i = try XCTUnwrap(r.land.index([32, 30]))
        r.land.edit(i) { $0.cover = .field; $0.growth = .wheat; $0.fire = 90 }
        d.alarm(at: r.land.middle(i), r)
        XCTAssertTrue(try XCTUnwrap(d.towns[v]).isAlarmed)
        live(t, 10)
        XCTAssertEqual(r.land[i].fire, 0)
        XCTAssertFalse(try XCTUnwrap(d.towns[v]).isAlarmed)
    }

    func testNeighboursPutTheFireOut() { let t = country(); band(t, 12, 30, 30); let d = towns(t); live(t, 260); let v = d.order[0]; guard let s = t.r.structures.values.filter({ $0.group == v && $0.kind == "house" && $0.health > 0 && $0.done >= 1 && d.isBurnable($0) && !d.protectedRoof($0, t.r) }).map(\.id).min() else { return XCTFail("no house") }; let before = t.r.tally["urge.towns.quench", default: 0]
        d.ignite(s, nil, t.r); XCTAssertGreaterThan(t.r.structures[s]!.fire, 0)
        live(t, 52)
        XCTAssertGreaterThan(t.r.tally["urge.towns.quench", default: 0], before); XCTAssertEqual(t.r.structures[s]!.fire, 0); XCTAssertGreaterThan(t.r.structures[s]!.health, 0); XCTAssertFalse(d.towns[v]!.isAlarmed) }
    func testNoVillageBuildsInTheSea() { for seed in UInt64(2)...4 { let t = country(48, seed: seed) { p in sin(p.x * 0.35 + Float(seed)) + cos(p.y * 0.3) > 0.55 }; var made = 0; for k in 0..<400 where made < 12 { let p = SIMD2(Float(k % 20) + 14, Float(k / 20) + 14); if !t.hamlet.water(p), t.r.create("human", at: p) != nil { made += 1 } }; live(t, 700); tell(t, "coast"); XCTAssertFalse(towns(t).order.isEmpty); dry(t) } }
    func testAVillageOpensAsItWasKept() throws { let (t, v, _) = shores(); t.r.groups[v]!.goods = [.wood: 90, .grain: 90, .honey: 60]; live(t, 90); let (kept, land) = try Realm.read(t.r.saved()), b = Trial(seed: 9); b.hamlet.water = t.hamlet.water; try b.r.open(kept, land); b.r.thinker = nil; b.r.feeder = nil; let r = b.r, d = towns(b); XCTAssertEqual(r.structures.count, t.r.structures.count); XCTAssertEqual(d.boats.count, towns(t).boats.count); XCTAssertEqual(d.towns[v]?.zone.count, towns(t).towns[v]?.zone.count); live(b, 30); XCTAssertFalse(d.people(v, r).isEmpty) }
    func testTheHandBuildsImprovesAndTakesBack() { let (t, v, _) = shores(), d = towns(t); func raise(_ k: String, _ x: Float, _ y: Float) -> Set<Ref> { let was = Set(t.r.structures.keys); var s = Stroke("towns.raise", at: [x, y], brush: .init(radius: 0), from: .group(v)); s.value = .text(k); _ = t.r.wield(s); return Set(t.r.structures.keys).subtracting(was) }
        XCTAssertTrue(raise("house", 31.5, 30.5).isEmpty, "a house in the channel"); var made = Set<Ref>(); for k in 0..<12 where made.isEmpty { made = raise("house", 8.5 + Float(k), 20.5) }; guard let h = made.first else { return XCTFail("no house") }; XCTAssertEqual(t.r.structures[h]?.group, v); XCTAssertEqual(t.r.structures[h]?.done, 1); live(t, 5)
        XCTAssertTrue(d.towns[v]!.builds.contains(h)); let tier = t.r.structures[h]!.tier; t.wield("towns.improve", 0, 0, hit: .structure(h)); XCTAssertEqual(t.r.structures[h]!.tier, tier + 1); t.r.undo(); XCTAssertEqual(t.r.structures[h]!.tier, tier); t.wield("towns.raze", 0, 0, hit: .structure(h)); XCTAssertNil(t.r.structures[h]); live(t, 2); t.r.undo(); live(t, 4); XCTAssertEqual(t.r.structures[h]?.kind, "house"); XCTAssertTrue(d.towns[v]!.builds.contains(h), "the village forgot it") }
    func testSurvivorCanReturnToAVillageDesertedDuringFamine() throws {
        let t = country(), r = t.r, d = towns(t)
        let id = try XCTUnwrap(band(t, 1, 31, 31).first)
        let village = try XCTUnwrap(d.settle(nil, at: [32, 32], r))
        r.groups[village]!.numbers["famine"] = r.years
        XCTAssertEqual(d.pursue("towns.found", id, r), .done)
        XCTAssertEqual(r.souls[id]?[.village], village)
    }

    func testPeopleKeepHomesAndAKingdomWithRealHungerAndBirths() {
        let t = country(80, integrated: true), r = t.r, d = towns(t)
        for part in Realm.kinds where !["towns", "body", "states"].contains(part.name) { r.laws["hand.run." + part.name] = false }
        r.ages.isHeld = true
        band(t, 10, 38, 38)
        let body = r.part(BodyDomain.self)
        var deaths: [String: Int] = [:], matings = 0, personSeconds = 0, eligibleSeconds = 0
        r.measure = { [unowned r] part, _ in
            guard part == TownsDomain.name else { return }
            for event in r.tidings where event.event == .mated || event.event == .died {
                guard let id = event.who, r.souls[id]?.species == "human" else { continue }
                if event.event == .mated { matings += 1 }
                else { deaths[event.cause.map { String(describing: $0) } ?? "age", default: 0] += 1 }
            }
        }
        defer { r.measure = nil }
        for year in [5, 10, 15, 20] {
            live(t, 300) { _ in
                for (id, soul) in r.souls where soul.species == "human" && r.isAlive(id) {
                    personSeconds += 1
                    if soul.sex == .female && body.mayBear(id, r) { eligibleSeconds += 1 }
                }
            }
            let years = Double(personSeconds) / Realm.year
            let rates = deaths.keys.sorted().map { "\($0)=\(Double(deaths[$0]!) / years)" }
            let wait = matings > 0 ? Double(eligibleSeconds) / Realm.year / Double(matings) : Double.infinity
            print("HAZARD year \(year) personYears \(years) deaths per person-year \(rates) chances \(matings) eligible woman-years/chance \(wait)")
            tell(t, "integrated")
            let ids = d.order.flatMap { d.people($0, r) }
            let housed = ids.filter { id in r.souls[id].map { d.works($0.home, r) } ?? false }.count
            XCTAssertFalse(r.part(StatesDomain.self).all(.kingdom).isEmpty, "year \(year)")
            XCTAssertGreaterThan(ids.count, 10, "year \(year)")
            XCTAssertGreaterThan(housed * 2, ids.count, "year \(year)")
        }
    }

    /// An age in which wheat ripens only after the shelves are empty.
    private func darken(_ t: Trial) throws { t.r.setAge(.yellowSign); XCTAssertGreaterThan(48 / Double(Age.yellowSign.climate.crops), 2 * Realm.year) }
    func testNobodySowsInAnAgeWithoutHarvest() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r); town.wantFields = 20
        let folk = d.people(v, r); for id in folk { r.souls[id]!.job = "farmer" }
        XCTAssertEqual(d.pursue("towns.farmer", folk[0], r), .going)
        t.r.setAge(.blackout); XCTAssertEqual(d.pursue("towns.farmer", folk[2], r), .going, "a slow harvest is still a harvest")
        try darken(t); XCTAssertEqual(d.pursue("towns.farmer", folk[1], r), .failed)
    }
    func testABandWithEmptyShelvesStillBuildsRoofsForAll() throws {
        let t = country(), r = t.r, d = towns(t), folk = band(t, 12, 30, 30), v = try XCTUnwrap(d.settle(folk[0], at: [32.5, 32.5], r)); for id in folk.dropFirst() { r.join(id, .village, v) }
        // They live from hand to mouth: nobody starves, and nothing is ever left on the shelf.
        live(t, 240) { _ in for g in Good.allCases where g.isFood || g == .grain { r.groups[v]?.goods[g] = nil }; for id in folk { r.souls[id]?[.food] = 1 } }
        let outside = folk.filter { id in r.isAlive(id) && !(r.souls[id].map { d.works($0.home, r) } ?? false) }; XCTAssertTrue(outside.isEmpty, "\(outside.count) still sleep outside"); tell(t, "roofs")
    }
    func testNobodyIsPutOutOfBedWhileAsleep() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r)
        let house = try XCTUnwrap(d.raise("house", try XCTUnwrap(d.spot("house", town, r)), v, done: 1, r)), id = try XCTUnwrap(d.people(v, r).first)
        d.enter(id, house, "towns.sleep", r); r.souls[id]!.statuses["asleep"] = r.time + 30; r.souls[id]!.urge = "gifts.helpless"
        d.tidy(r); XCTAssertEqual(r.people.being(id)?.isIndoors, true)
        r.souls[id]!.statuses["asleep"] = nil; d.tidy(r); XCTAssertEqual(r.people.being(id)?.isIndoors, false)
    }
    func testAnEmptyStoreSendsHandsToWhereFoodIs() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r); try darken(t); r.groups[v]!.goods = [:]; d.hire(town, r)
        let jobs = d.people(v, r).map { r.souls[$0]!.job }; XCTAssertFalse(jobs.contains("farmer"), "\(jobs)")
        XCTAssertGreaterThanOrEqual(jobs.filter { ["gatherer", "fisher", "hunter"].contains($0) }.count, 3, "\(jobs)"); XCTAssertFalse(town.needed.isEmpty)
    }
    /// The store of a village filled until it lasts at least so many years.
    private func fill(_ v: Ref, for years: Float, _ t: Trial) { let d = towns(t), r = t.r; r.groups[v]!.goods = [:]; while d.lasts(v, d.eaters(d.people(v, r), r), r) < years { r.groups[v]!.goods[.grain, default: 0] += 1 } }
    func testSeedIsSownBeforeTheLastSackIsEaten() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r)
        fill(v, for: 0.6, t); d.hire(town, r); XCTAssertTrue(town.needed.contains("farmer"), "\(town.needed)")
        fill(v, for: 4, t); d.hire(town, r); XCTAssertFalse(town.needed.contains("farmer"), "\(town.needed)")
    }
    func testAShelfFullOfMeatFeedsNoElf() throws {
        let t = country(), r = t.r, d = towns(t), elves = (0..<6).compactMap { r.create("elf", at: [30 + Float($0), 30]) }, v = try XCTUnwrap(d.settle(elves[0], at: [32.5, 32.5], r)); for id in elves.dropFirst() { r.join(id, .village, v) }
        let town = try XCTUnwrap(d.towns[v]); d.survey(town, r); r.groups[v]!.goods = [.meat: 60]; d.hire(town, r)
        XCTAssertEqual(d.lasts(v, d.eaters(elves, r), r), 0); XCTAssertFalse(town.needed.isEmpty); XCTAssertFalse(elves.contains { r.souls[$0]?.job == "hunter" })
    }
    func testElvesPayInMeatAndKeepTheirFruit() throws {
        let t = country(), r = t.r, d = towns(t), states = r.part(StatesDomain.self)
        func village(_ kind: String, _ x: Float) throws -> Ref {
            let all = (0..<6).compactMap { r.create(kind, at: [x + Float($0), 30]) }, v = try XCTUnwrap(d.settle(all[0], at: [x + 2.5, 32.5], r))
            for id in all.dropFirst() { r.join(id, .village, v) }; return v
        }
        let elves = try village("elf", 12), orcs = try village("orc", 46)
        r.groups[elves]!.goods = [.meat: 56, .fruit: 11]; r.groups[orcs]!.goods = [:]
        // Nine of the eleven fruits are supper for six.
        XCTAssertEqual(states.spare(elves, food: true, for: orcs, r), 58)
        XCTAssertEqual(states.haul(41, from: elves, to: orcs, r, isFair: true) { $0.isFood }, 41)
        XCTAssertEqual(r.groups[elves]!.goods[.fruit], 11); XCTAssertEqual(r.groups[elves]!.goods[.meat], 15)
        states.haul(99, from: elves, to: orcs, r, isFair: true) { $0.isFood }
        XCTAssertEqual(r.groups[elves]!.goods[.fruit], 9); XCTAssertEqual(r.groups[elves]!.goods[.meat], 0)
        // In a famine the meat can still go, the last fruit cannot. And nobody sends meat to elves.
        r.groups[elves]!.goods = [.meat: 20, .fruit: 40]; r.groups[elves]!.numbers["famine"] = r.years
        XCTAssertEqual(states.spare(elves, food: true, for: orcs, r), 20)
        r.groups[orcs]!.goods = [.meat: 40]; XCTAssertEqual(states.spare(orcs, food: true, for: elves, r), 0)
    }
    func testTheDeadDoNotComeToSupper() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t); r.groups[v]!.goods = [.bread: 20]; let before = d.lasts(v, d.eaters(d.people(v, r), r), r)
        for k in 0..<5 { r.join(try XCTUnwrap(r.create("skeleton", at: [12 + Float(k), 34])), .village, v) }
        XCTAssertEqual(d.lasts(v, d.eaters(d.people(v, r), r), r), before)
    }
    func testOlderChildrenHelpWhenTheStoreIsShort() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), folk = d.people(v, r); d.survey(town, r)
        for (k, id) in folk.enumerated() { r.souls[id]!.isGrown = false; r.souls[id]!.born = r.years - (k < 4 ? 9 : 2); r.renew(id) }
        r.groups[v]!.goods = [:]; d.hire(town, r); let jobs = folk.map { r.souls[$0]!.job }
        XCTAssertTrue(jobs.prefix(4).contains { !$0.isEmpty }, "\(jobs)"); XCTAssertTrue(jobs.allSatisfy { ["", "gatherer", "farmer", "cook"].contains($0) }, "\(jobs)"); XCTAssertTrue(jobs.dropFirst(4).allSatisfy(\.isEmpty), "\(jobs)")
        r.groups[v]!.goods = [.bread: 400]; d.hire(town, r); XCTAssertTrue(folk.allSatisfy { r.souls[$0]!.job.isEmpty })
    }
    func testMuckGoesStraightToTheGrowingField() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), id = try XCTUnwrap(d.people(v, r).first); d.survey(town, r)
        for i in town.tillable.prefix(4) { r.land.edit(i) { $0.cover = .field; $0.growth = .wheat; $0.stage = 0 } }; d.survey(town, r); XCTAssertEqual(town.fields.count, 4)
        r.groups[v]!.numbers["muck"] = 4; r.souls[id]!.job = "mucker"
        for _ in 0..<80 where town.rich.isEmpty { _ = d.pursue("towns.mucker", id, r); t.run(0.5) }
        XCTAssertFalse(town.rich.isEmpty, "the fields saw nothing of it")
    }
    func testAHunterLeavesARhinoAlone() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), id = try XCTUnwrap(d.people(v, r).first), p = try XCTUnwrap(r.place(id))
        r.souls[id]!.traits = []; r.souls[id]!.job = "hunter"; r.renew(id); town.needed = ["hunter"]
        _ = try XCTUnwrap(r.create("rhino", at: p + SIMD2(0, 3))); XCTAssertEqual(d.pursue("towns.hunter", id, r), .failed)
        _ = try XCTUnwrap(r.create("goat", at: p + SIMD2(0, 5))); XCTAssertEqual(d.pursue("towns.hunter", id, r), .going)
    }
    func testAHungryVillageSparesFewerPeople() {
        let (t, v, _) = shores(), r = t.r, d = towns(t); r.groups[v]!.goods = [.bread: 400]; let full = d.canSpare(v, r)
        r.groups[v]!.goods = [:]; let empty = d.canSpare(v, r); XCTAssertLessThan(empty, full)
        r.groups[v]!.numbers["famine"] = r.years; XCTAssertLessThanOrEqual(d.canSpare(v, r), 0)
    }
    func testGrainIsCarriedToTheMill() throws {
        let t = country(), r = t.r, d = towns(t), folk = band(t, 12, 30, 30), v = try XCTUnwrap(d.settle(folk[0], at: [32.5, 32.5], r)); for id in folk.dropFirst() { r.join(id, .village, v) }
        let town = try XCTUnwrap(d.towns[v]); d.survey(town, r); live(t, 2); r.groups[v]!.goods = [.wood: 60, .grain: 200]
        let mill = try XCTUnwrap(d.raise("mill", try XCTUnwrap(d.spot("mill", town, r)), v, done: 1, r)); live(t, 240)
        XCTAssertGreaterThan(r.structures[mill]?.numbers["ground"] ?? 0, 0)
    }
    func testNatureTakesADeadVillageBack() throws {
        let t = country(), r = t.r, d = towns(t), v = try XCTUnwrap(d.settle(nil, at: [32.5, 32.5], r)), town = try XCTUnwrap(d.towns[v]); d.survey(town, r)
        let house = try XCTUnwrap(d.raise("house", try XCTUnwrap(d.spot("house", town, r)), v, done: 1, r)); live(t, 60, regrow: false); XCTAssertNotNil(r.structures[house])
        for _ in 0..<80 where r.structures[house] != nil { live(t, 60, regrow: false) }
        XCTAssertNil(r.structures[house], "the ruin never goes away")
    }
    func testWhoFleesAFamineArrivesElsewhere() throws {
        let t = country(96), r = t.r, d = towns(t); r.laws["towns.migrants"] = false; let a = band(t, 6, 14, 48), b = band(t, 5, 78, 48)
        let v = try XCTUnwrap(d.settle(a[0], at: [16.5, 48.5], r)), w = try XCTUnwrap(d.settle(b[0], at: [80.5, 48.5], r)); for id in a.dropFirst() { r.join(id, .village, v) }; for id in b.dropFirst() { r.join(id, .village, w) }
        let town = try XCTUnwrap(d.towns[w]); d.survey(town, r); for _ in 0..<3 { _ = d.raise("house", try XCTUnwrap(d.spot("house", town, r)), w, tier: 2, done: 1, r) }; r.groups[w]!.goods = [.bread: 300]; live(t, 12)
        r.groups[v]!.numbers["famine"] = r.years - 1
        live(t, 240) { _ in r.groups[v]!.goods = [:]; for id in a where r.isAlive(id) && r.souls[id]![.village] != w { r.souls[id]![.food] = 0.2 } }
        XCTAssertTrue(a.contains { r.souls[$0]?[.village] == w }, "nobody arrived"); XCTAssertTrue(r.history.contains { $0.text.contains("came to \(r.groups[w]!.name) and stayed") })
    }
    /// Two villages a walk apart: a few at the one, five with beds and bread at the other.
    private func lastOnes(_ n: Int, grown: Bool) throws -> (t: Trial, few: [BodyID], from: Ref, to: Ref) {
        let t = country(96), r = t.r, d = towns(t); r.laws["towns.migrants"] = false; let a = band(t, n, 14, 48), b = band(t, 5, 78, 48)
        for id in a { r.souls[id]!.isGrown = grown }
        let v = try XCTUnwrap(d.settle(a[0], at: [16.5, 48.5], r)), w = try XCTUnwrap(d.settle(b[0], at: [80.5, 48.5], r)); for id in a.dropFirst() { r.join(id, .village, v) }; for id in b.dropFirst() { r.join(id, .village, w) }
        let town = try XCTUnwrap(d.towns[w]); d.survey(town, r); for _ in 0..<3 { _ = d.raise("house", try XCTUnwrap(d.spot("house", town, r)), w, tier: 2, done: 1, r) }
        r.groups[v]!.goods = [.bread: 60]; r.groups[w]!.goods = [.bread: 300]; return (t, a, v, w)
    }
    func testChildrenWithoutAGrownUpAreTakenIn() throws {
        let (t, few, _, w) = try lastOnes(3, grown: false), r = t.r
        live(t, 60) { _ in for id in r.souls.keys { r.souls[id]![.food] = 0.9 } }
        for id in few { XCTAssertEqual(r.souls[id]?[.village], w) }
    }
    func testTheLastOneMovesToWherePeopleAreAndNotAtOnce() throws {
        let (t, few, v, w) = try lastOnes(1, grown: true), r = t.r, id = few[0]
        live(t, 60) { _ in for x in r.souls.keys { r.souls[x]![.food] = 0.9 } }; XCTAssertEqual(r.souls[id]?[.village], v, "strangers might still turn up")
        live(t, 90) { _ in for x in r.souls.keys { r.souls[x]![.food] = 0.9 } }; XCTAssertEqual(r.souls[id]?[.village], w)
    }
    func testACoupleStaysWhereItIs() throws {
        let (t, few, v, _) = try lastOnes(2, grown: true), r = t.r; r.souls[few[0]]!.sex = .female; r.souls[few[1]]!.sex = .male; r.souls[few[0]]!.lover = few[1]; r.souls[few[1]]!.lover = few[0]
        live(t, 150) { _ in for x in r.souls.keys { r.souls[x]![.food] = 0.9 } }; for id in few { XCTAssertEqual(r.souls[id]?[.village], v) }
    }
    func testTheEndOfAFamineIsAFeast() {
        let (t, v, _) = shores(), r = t.r; live(t, 6); r.groups[v]!.numbers["famine"] = r.years; r.groups[v]!.goods = [.bread: 60]; var feasted = false
        live(t, 20) { _ in for id in r.souls.keys { r.souls[id]![.food] = 0.8 }; if r.souls.values.contains(where: { $0.urge == "towns.feast" }) { feasted = true } }
        XCTAssertNil(r.groups[v]!.numbers["famine"]); XCTAssertTrue(feasted, "nobody came to the fire")
    }
    func testGearLeftLyingIsBroughtHome() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), gifts = r.part(GiftsDomain.self), id = try XCTUnwrap(d.people(v, r).first); let tile = try XCTUnwrap(r.land.index(try XCTUnwrap(r.place(id))))
        let sword = try XCTUnwrap(gifts.forge("sword", of: "copper", for: .ground(tile), r)); r.souls[id]!.job = "cleaner"
        for _ in 0..<40 where r.items[sword]?.holder != .group(v) { _ = d.pursue("towns.cleaner", id, r); t.run(0.5) }
        XCTAssertEqual(r.items[sword]?.holder, .group(v))
    }
    func testATowerShootsANeighbourWhoTurnedIntoAWolf() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r)
        let tower = try XCTUnwrap(d.raise("tower", try XCTUnwrap(d.spot("tower", town, r)), v, done: 1, r)), id = try XCTUnwrap(d.people(v, r).last)
        live(t, 3); XCTAssertFalse(t.hamlet.shots.contains { $0.0 == .arrow }, "it shot at neighbours")
        r.turn(id, into: "werewolf", forSeconds: 60); XCTAssertEqual(r.souls[id]?[.village], v)
        let p = d.door(tower, r); for _ in 0..<3 { r.people.place(id, at: SIMD3(p, 0)); live(t, 1) }
        XCTAssertTrue(t.hamlet.shots.contains { $0.0 == .arrow }, "the tower looked away")
    }
    func testThePageSaysWhatIsMissing() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t); r.groups[v]!.goods = [:]; func line() -> String? { d.lack(d.towns[v]!, r) }
        XCTAssertEqual(line()?.hasPrefix("Food"), true); r.groups[v]!.goods = [.bread: 300]; XCTAssertNotEqual(line()?.hasPrefix("Food"), true)
    }

    func testNightOwlsAnswerTheCallToWorkAfterDark() throws {
        // Deep in winter there is nothing to do in the fields, but there is in the woods.
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), ids = d.people(v, r); d.survey(town, r); XCTAssertFalse(town.trees.isEmpty); town.needed = ["woodcutter"]
        for id in ids.prefix(2) { r.souls[id]!.job = "woodcutter"; r.souls[id]!.traits.remove("nightowl"); r.souls[id]![.sleep] = 1 }; r.souls[ids[1]]!.traits.insert("nightowl")
        r.time = Realm.day * 2 / 3; XCTAssertTrue(r.isNight)
        XCTAssertEqual(d.pursue("towns.needed", ids[0], r), .failed); XCTAssertEqual(d.pursue("towns.needed", ids[1], r), .going)
    }
    func testTheHarvestGoesOnAfterDark() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), id = try XCTUnwrap(d.people(v, r).first), fields = sow(town, t); for i in fields { r.land.edit(i) { $0.stage = Tile.ripe } }
        r.souls[id]!.job = "farmer"; r.souls[id]!.traits.remove("nightowl"); r.souls[id]![.sleep] = 1; town.needed = ["farmer"]
        r.time = 33; XCTAssertTrue(r.isNight); XCTAssertEqual(r.season, .autumn); XCTAssertEqual(d.pursue("towns.needed", id, r), .failed); town.isReaping = true; XCTAssertEqual(d.pursue("towns.needed", id, r), .going)
    }
    func testABuildingIsOnTheListAsSoonAsItStands() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r); let fold = try XCTUnwrap(d.raise("fold", try XCTUnwrap(d.spot("fold", town, r)), v, done: 1, r))
        XCTAssertEqual(town.builds.filter { $0 == fold }.count, 1); XCTAssertEqual(d.find("fold", town, near: r.groups[v]!.middle, r), fold); d.rezone(r); XCTAssertEqual(town.builds.filter { $0 == fold }.count, 1)
    }
    func testNobodyHasAChildWhileTheVillageStarves() throws {
        let (t, v, _) = shores(), r = t.r, body = r.part(BodyDomain.self), id = try XCTUnwrap(towns(t).people(v, r).first { body.mayBear($0, r) }, "nobody could have a child to begin with")
        r.groups[v]!.numbers["famine"] = r.years; XCTAssertFalse(body.mayBear(id, r)); r.groups[v]!.numbers["famine"] = nil; XCTAssertTrue(body.mayBear(id, r))
    }
    func testNobodyEatsGreenWheatAndTheRestOfARipeTileComesHome() throws {
        var g = Tile(); g.growth = .wheat; g.stage = Tile.ripe - 1; XCTAssertNil(BodyFoods.bite(g, .grain)); g.stage = Tile.ripe; XCTAssertEqual(BodyFoods.bite(g, .grain), "grain")
        let (t, v, w) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), id = try XCTUnwrap(d.people(v, r).first), guest = try XCTUnwrap(d.people(w, r).first); d.survey(town, r)
        let i = try XCTUnwrap(town.tillable.first); r.land.edit(i) { $0.cover = .field; $0.growth = .wheat; $0.stage = Tile.ripe }; r.groups[v]!.goods = [:]; r.groups[w]!.goods = [:]
        d.glean(i, by: guest, r); XCTAssertNil(r.groups[w]!.goods[.grain]); d.glean(i, by: id, r); XCTAssertEqual(r.groups[v]!.goods[.grain], 3)
    }
    func testOnlyAHungryCowBreaksIntoTheField() throws {
        let t = country(), r = t.r, life = r.part(LifeDomain.self), id = try XCTUnwrap(r.create("cow", at: [30, 30])), c = try XCTUnwrap(Creature.of["cow"]); var s = try XCTUnwrap(r.souls[id]), g = Tile(); g.growth = .wheat; g.stage = 100
        func keepsOff(_ food: Float) -> Bool { s[.food] = food; return life.keepsOff(LifeDomain.Life(id: id, p: [30, 30], s: s, c: c, urge: "life.graze"), g) }
        XCTAssertFalse(keepsOff(0.9), "wild wheat is anybody's"); g.cover = .field; XCTAssertTrue(keepsOff(0.9)); XCTAssertFalse(keepsOff(0.1))
    }
    func testAVillageInTheWoodsClearsItsOwnFields() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), id = try XCTUnwrap(d.people(v, r).first)
        for i in town.zone where !r.land[i].isBuilt && !r.land[i].soil.isSea { r.land.edit(i) { $0.cover = .none; $0.growth = .tree; $0.stage = 200 } }
        d.survey(town, r); XCTAssertFalse(town.tillable.isEmpty, "no room for bread"); XCTAssertLessThanOrEqual(town.tillable.count, town.wantFields)
        r.souls[id]!.hushed = Set(Lore.urges.map(\.id)); r.souls[id]!.job = "farmer"; r.groups[v]!.goods = [:]
        for _ in 0..<140 where town.fields.isEmpty { _ = d.pursue("towns.farmer", id, r); t.run(0.5) }
        XCTAssertTrue(town.zone.contains { r.land[$0].cover == .field && r.land[$0].growth == .wheat })
    }
    func testAHungryVillageFetchesBreadAndLeavesTheSellersTheirSupper() throws {
        let t = country(), r = t.r, d = towns(t), a = band(t, 6, 12, 30), b = band(t, 5, 42, 30)
        let v = try XCTUnwrap(d.settle(a[0], at: [14.5, 32.5], r)), w = try XCTUnwrap(d.settle(b[0], at: [44.5, 32.5], r)); for id in a.dropFirst() { r.join(id, .village, v) }; for id in b.dropFirst() { r.join(id, .village, w) }
        r.groups[v]!.goods = [.wood: 40]; r.groups[w]!.goods = [.bread: 60]; let mouths = d.eaters(a, r); XCTAssertEqual(d.pantry(for: v, mouths, r), w)
        r.groups[w]!.goods = [.bread: 9]; XCTAssertNil(d.pantry(for: v, mouths, r), "nine loaves for five are no surplus"); r.groups[w]!.goods = [.bread: 60]
        r.souls[a[0]]!.hushed = Set(Lore.urges.map(\.id)); r.souls[a[0]]!.job = "carter"
        for _ in 0..<440 where (r.groups[v]!.goods[.bread] ?? 0) == 0 { _ = d.pursue("towns.carter", a[0], r); t.run(0.5) }
        XCTAssertGreaterThan(r.groups[v]!.goods[.bread] ?? 0, 0); XCTAssertGreaterThanOrEqual(r.groups[w]!.goods[.bread] ?? 0, 7)
    }
    // MARK: The year
    /// Ten fields of a village, sown today.
    private func sow(_ town: Town, _ t: Trial, _ n: Int = 10) -> [Int] { let d = towns(t), r = t.r; d.survey(town, r); let tiles = Array(town.tillable.prefix(n)); for i in tiles { r.land.edit(i) { $0.cover = .field; $0.growth = .wheat; $0.stage = 0 }; d.grown[i] = 0 }; d.survey(town, r); return tiles }
    private func wait(_ t: Trial, _ town: Town, from a: Double, to b: Double) { var x = a; while x < b { t.r.time = x; towns(t).grow(town, t.r); x += 6 }; t.r.time = b }
    func testWheatIsRipeInAutumnAndLateSeedGivesLess() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); r.time = 52; XCTAssertEqual(r.season, .spring); XCTAssertTrue(d.sowsNow(r)); let early = try XCTUnwrap(sow(town, t).first)
        wait(t, town, from: 52, to: 75); XCTAssertLessThan(r.land[early].stage, Tile.ripe, "summer is no time for the scythe"); wait(t, town, from: 76, to: 88); XCTAssertEqual(r.season, .autumn); XCTAssertEqual(r.land[early].stage, Tile.ripe); let good = d.sheaves(early, r)
        r.land.edit(early) { $0.stage = 0 }; d.grown[early] = 0; wait(t, town, from: 69, to: 88); XCTAssertEqual(r.land[early].stage, Tile.ripe); XCTAssertLessThan(d.sheaves(early, r), good)
    }
    func testNobodySowsIntoTheSnowUnlessThereAreNoSeasons() throws {
        let (t, _, _) = shores(), r = t.r, d = towns(t); r.time = 65; XCTAssertTrue(d.sowsNow(r)); for x in [76.0, 85, 100] { r.time = x; XCTAssertFalse(d.sowsNow(r), "\(x)") }
        r.laws["sky.seasons"] = false; XCTAssertTrue(d.sowsNow(r)); d.grown[7] = 2; XCTAssertEqual(d.sheaves(7, r), TownsDomain.sheaf)
    }
    func testTheFirstSnowTakesTheUncutWheatOnce() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), fields = sow(town, t); for i in fields { r.land.edit(i) { $0.stage = Tile.ripe } }
        let first = try XCTUnwrap(fields.first)
        r.time = 82; r.land.edit(first) { $0.frost = 80 }; d.turn(town, r)
        XCTAssertEqual(r.land[first].growth, .none)
        XCTAssertTrue(fields.dropFirst().allSatisfy { r.land[$0].growth == .wheat })
        r.time = 95; d.turn(town, r); d.turn(town, r)
        XCTAssertTrue(fields.allSatisfy { r.land[$0].growth == .none && d.grown[$0] == nil })
        XCTAssertEqual(r.groups[v]!.numbers["lost wheat"], Double(fields.count))
        XCTAssertEqual(r.history.filter { $0.text.contains("The snow came before") }.count, 1)
        r.time = 111; d.turn(town, r); XCTAssertEqual(r.season, .spring); XCTAssertNil(r.groups[v]!.numbers["lost wheat"])
    }
    func testSixAdultsBringSevenFieldsHomeThenSowAllSevenInSpring() throws {
        let t = country(), r = t.r, d = towns(t), folk = band(t, 7, 30, 30)
        let v = try XCTUnwrap(d.settle(folk[0], at: [32.5, 32.5], r))
        for id in folk.dropFirst() { r.join(id, .village, v) }
        let child = folk[6], town = try XCTUnwrap(d.towns[v]), fields = sow(town, t, 7)
        r.souls[child]!.isGrown = false; r.souls[child]!.born = -9; r.renew(child)
        XCTAssertEqual(fields.count, 7)
        for i in fields { r.land.edit(i) { $0.stage = Tile.ripe }; d.grown[i] = 1 }
        r.groups[v]!.goods = [.grain: 22, .fruit: 8, .mushrooms: 9]
        r.groups[v]!.numbers["seed"] = nil
        r.time = 20; r.audit = Audit()
        for id in folk { r.souls[id]!.urge = "towns.sit" }
        d.turn(town, r)
        XCTAssertEqual(folk.filter { r.souls[$0]!.isGrown && r.souls[$0]!.urge == "towns.fieldwork" }.count, 6)
        t.run(14.9)
        XCTAssertEqual(r.audit?.events["harvested.grain"], 7)
        XCTAssertGreaterThanOrEqual(r.groups[v]!.numbers["harvest"] ?? 0, 35)
        XCTAssertTrue(fields.allSatisfy { r.land[$0].growth == .none })
        XCTAssertTrue(folk.allSatisfy { d.loads[$0]?.isHarvest != true })
        XCTAssertGreaterThanOrEqual(r.groups[v]!.numbers["seed"] ?? 0, 7)
        XCTAssertNotNil(r.groups[v]!.numbers["feast"])
        // The last edible sack has gone. The seed was never on that shelf.
        r.groups[v]!.goods[.grain] = 0
        t.run(30)
        XCTAssertEqual(r.season, .spring)
        XCTAssertTrue(fields.allSatisfy { r.land[$0].growth == .wheat })
        XCTAssertEqual(r.tally["fields.sown"], 7)
    }
    func testChildrenCarryAndTheWatchAndTheSickStayOutOfTheFields() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), folk = d.people(v, r)
        for i in sow(town, t) { r.land.edit(i) { $0.stage = Tile.ripe } }
        r.time = 22
        let child = folk[0], cutter = folk[1], guardID = folk[2], sick = folk[3], nurse = folk[4]
        r.souls[child]!.isGrown = false; r.souls[child]!.born = -9; r.renew(child)
        r.afflict(guardID, "sentry", for: 12); r.afflict(sick, "sick", for: 12); r.souls[nurse]!.urge = "body.nurse"
        d.turn(town, r)
        for id in [guardID, sick, nurse] { XCTAssertNotEqual(r.souls[id]!.urge, "towns.fieldwork") }
        XCTAssertEqual(r.souls[child]!.urge, "towns.fieldwork")
        d.loads[cutter] = Load(good: .grain, count: 5, isHarvest: true)
        XCTAssertEqual(d.pursue("towns.fieldwork", child, r), .going)
        XCTAssertNil(d.loads[cutter]); XCTAssertEqual(d.loads[child]?.count, 5)
        XCTAssertFalse(d.taken.values.contains(child))
    }
    func testEverybodyBringsInTheHarvest() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), fields = sow(town, t); XCTAssertGreaterThan(fields.count, 5); for i in fields { r.land.edit(i) { $0.stage = Tile.ripe } }
        r.groups[v]!.goods = [.wood: 40]; r.time = 85; d.turn(town, r); XCTAssertTrue(town.isReaping); XCTAssertTrue(town.needed.contains("farmer"))
        XCTAssertGreaterThanOrEqual(d.people(v, r).filter { r.souls[$0]!.job == "farmer" }.count, 3); for i in fields { r.land.edit(i) { $0.growth = .none } }; d.turn(town, r); XCTAssertFalse(town.isReaping); XCTAssertFalse(town.isCounted)
    }
    func testChildrenEatFirstWhenTheStoreWillNotReach() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]), folk = d.people(v, r), child = folk[0], adult = folk[1]; for id in folk { r.souls[id]![.food] = 0.3 }; r.souls[child]!.isGrown = false
        r.groups[v]!.goods = [.bread: 1]; d.save(town, folk, d.eaters(folk, r), r); XCTAssertTrue(town.isSaving); XCTAssertEqual(town.kids, 1)
        XCTAssertTrue(d.maySup(child, r.souls[child]!, town, r)); XCTAssertFalse(d.maySup(adult, r.souls[adult]!, town, r)); r.souls[adult]![.food] = 0.1; XCTAssertTrue(d.maySup(adult, r.souls[adult]!, town, r), "nobody has to drop dead for manners")
        r.groups[v]!.goods = [.bread: 400]; d.save(town, folk, d.eaters(folk, r), r); XCTAssertFalse(town.isSaving)
    }
    func testTheStoreIsCountedInMonths() { let (t, v, _) = shores(); fill(v, for: 1, t); let s = t.r.stores(v); XCTAssertEqual(s.months, 12, accuracy: 2); XCTAssertGreaterThan(s.food, 0) }
    func testACrowdedVillageSendsSomebodyForWood() throws {
        let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r); town.beds = 2; r.groups[v]!.numbers["homeless"] = 0; r.groups[v]!.numbers["adults"] = 8; r.groups[v]!.goods = [:]; d.hire(town, r)
        XCTAssertTrue(d.people(v, r).contains { r.souls[$0]!.job == "woodcutter" }); XCTAssertTrue(town.needed.contains("woodcutter"))
    }

    // MARK: The herd
    private func folded(_ sheep: Int) throws -> (Trial, Ref, Town, [BodyID]) { let (t, v, _) = shores(), r = t.r, d = towns(t), town = try XCTUnwrap(d.towns[v]); d.survey(town, r); XCTAssertNotNil(d.raise("fold", try XCTUnwrap(d.spot("fold", town, r)), v, done: 1, r)); let home = try XCTUnwrap(d.fold(of: v, r))
        let flock = (0..<sheep).compactMap { k in r.create("sheep", at: home + SIMD2(Float(k) * 0.5, 0)) }; XCTAssertEqual(flock.count, sheep); for (k, x) in flock.enumerated() { r.part(LifeDomain.self).keep(x, by: v, nil, r); r.souls[x]!.isGrown = true; r.souls[x]!.sex = .female; r.souls[x]!.born = r.years - 9 + Double(k) }; d.countPens(town, r); return (t, v, town, flock) }
    func testSheepAreShornOnceAYearAndNotInWinter() throws {
        let (t, v, town, flock) = try folded(2), r = t.r, d = towns(t), id = try XCTUnwrap(d.people(v, r).first); XCTAssertEqual(d.penRoom(v, r), town.pens - 2); XCTAssertEqual(d.due(flock[0], r)?.good, .wool)
        r.souls[id]!.hushed = Set(Lore.urges.map(\.id)); r.souls[id]!.job = "shepherd"; r.groups[v]!.goods[.wool] = nil
        for _ in 0..<200 where r.groups[v]!.goods[.wool] == nil { _ = d.pursue("towns.shepherd", id, r); t.run(0.5) }
        XCTAssertGreaterThan(r.groups[v]!.goods[.wool] ?? 0, 0); let shorn = try XCTUnwrap(flock.first { d.tended[$0] != nil }); XCTAssertNil(d.due(shorn, r)); d.tended = [:]; r.time = 100; XCTAssertEqual(r.season, .winter); XCTAssertNil(d.due(shorn, r))
    }
    func testWhatAnAnimalGives() { XCTAssertEqual(TownsDomain.gift(of: "cow")?.good, .milk); XCTAssertEqual(TownsDomain.gift(of: "hen")?.good, .eggs); XCTAssertEqual(TownsDomain.gift(of: "alpaca")?.good, .wool); XCTAssertNil(TownsDomain.gift(of: "wolf")); XCTAssertNil(TownsDomain.gift(of: "human")) }
    func testOnlyTheSurplusGoesToTheKnifeOldestFirst() throws {
        let (t, _, town, flock) = try folded(4), r = t.r, d = towns(t); town.pens = 4; XCTAssertNil(d.culled(town, flock, r)); town.pens = 3; XCTAssertEqual(d.culled(town, flock, r), flock[0])
        r.souls[flock[0]]!.owner = d.people(town.id, r)[0]; XCTAssertEqual(d.culled(town, flock, r), flock[1], "that one is somebody's own"); r.souls[flock[1]]!.isFavourite = true; XCTAssertEqual(d.culled(town, flock, r), flock[2])
        XCTAssertNil(d.culled(town, Array(flock.suffix(2)), r), "a pair stays"); town.culled = r.time; XCTAssertNil(d.culled(town, flock, r), "one a month")
    }
    func testAHunterLeavesTheHerdAlone() throws {
        let (t, v, town, _) = try folded(2), r = t.r, d = towns(t), id = try XCTUnwrap(d.people(v, r).first); town.pens = 0; r.souls[id]!.job = "hunter"; town.needed = ["hunter"]; XCTAssertEqual(d.pursue("towns.hunter", id, r), .failed)
    }
    func testAnOldSaveWithoutFieldsAndHerdsLoads() throws {
        let (t, _, _) = shores(), d = towns(t); d.grown = [5: 1]; let old = try PropertyListEncoder().encode(TownsDomain.Kept(boats: [:], journeys: [], loads: [:], shoals: [:], origin: nil, grown: nil, tended: nil))
        try d.load(old, t.r); XCTAssertTrue(d.grown.isEmpty); XCTAssertTrue(d.tended.isEmpty); XCTAssertFalse(d.towns.isEmpty)
    }
    func testCostOfAHundredVillages() { let t = country(200, integrated: true), d = towns(t); for k in 0..<100 { let p = SIMD2(Float(k % 10) * 20 + 10, Float(k / 10) * 20 + 10), a = band(t, 50, p.x - 2, p.y - 5); if let v = d.settle(a[0], at: p, t.r) { for id in a.dropFirst() { t.r.join(id, .village, v) }; t.r.groups[v]!.goods = [.wood: 60, .stone: 60, .grain: 120] } }; t.run(20); var totals: [String: UInt64] = [:], worst = 0.0
        t.r.measure = { part, ns in totals[part, default: 0] += ns; if part == "towns" { worst = max(worst, Double(ns) / 1e6) } }
        let a = Date(); t.run(3); let all = Date().timeIntervalSince(a) / 90 * 1000; t.r.measure = nil
        let own = Double(totals["towns"] ?? 0) / 90e6
        for part in totals.keys.sorted() { print("COST \(part) \(Double(totals[part]!) / 90e6) ms") }
        print("COST villages \(d.order.count): whole step \(all) ms, of which towns.step \(own), worst \(worst)"); XCTAssertGreaterThan(d.order.count, 60); XCTAssertLessThan(all, 60) }
}

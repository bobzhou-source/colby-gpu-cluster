import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class SkyTests: XCTestCase {
    func testLongNoonAndBlackoutChangeTheSkyNotTheClock() {
        let t = Trial(side: 16), r = t.r
        r.time = Realm.day * 2 / 3
        XCTAssertEqual(r.hour, 0, accuracy: 0.0001)
        XCTAssertTrue(r.isNight)
        r.setAge(.longNoon)
        XCTAssertFalse(r.isNight)
        XCTAssertEqual(r.skyHour, 12)
        XCTAssertEqual(LandDomain.firelight(r), 0)
        XCTAssertEqual(r.hour, 0, accuracy: 0.0001)
        r.time = Realm.day / 6
        r.setAge(.blackout)
        XCTAssertTrue(r.isNight)
        XCTAssertEqual(r.skyHour, 0)
        XCTAssertEqual(LandDomain.firelight(r), 1)
        XCTAssertEqual(r.hour, 12, accuracy: 0.0001)
    }
    /// What an age changes, in numbers: people, plants, clouds and warmth after some while of it.
    private func mark(_ a: Age) -> [String] { let t = Trial(); t.r.ages.isHeld = true; for i in 0..<t.r.land.tiles.count { t.r.land.edit(i) { $0.biome = .meadow } }; let h = t.r.create("human", at: [20, 20])!; t.r.setAge(a); t.run(2); let s = t.r.stats(h); t.run(60); let kinds = Set(t.r.clouds.values.map(\.kind)).sorted()
        return [Stat.loyalty, .pace, .sight, .haste, .fertility, .spark, .will].map { "\($0) \(s[$0])" } + ["warm \(t.r.warmth(5))", "grow \(a.climate.growth) \(a.climate.crops)"] + kinds }
    func testEachAgeChangesSomethingMeasurable() { let calm = mark(.morning); for a in Age.allCases where a != .morning { let m = mark(a); XCTAssertNotEqual(Array(m.prefix(7)), Array(calm.prefix(7)), "\(a): people"); XCTAssertNotEqual(Array(m[7..<9]), Array(calm[7..<9]), "\(a): land") } }
    func testAgesFollowTheOrderAndMorningFollowsTheYellowSign() { let t = Trial(side: 16); t.r.ages.slots = [.yellowSign, .smog, .greatRain]; t.r.ages.now = 0; t.r.setAge(.yellowSign); var seen: [Age] = [.yellowSign]; for _ in 0..<(60 * 60) { t.run(1); if t.r.age != seen.last { seen.append(t.r.age) } }; print("AGES \(seen)"); let clean = seen.filter { $0 != .smog || true }; let k = clean.firstIndex(of: .morning); XCTAssertNotNil(k); XCTAssertLessThanOrEqual(k ?? 9, 2); XCTAssertTrue(seen.contains(.smog)) }
    /// Every age comes round in a new world; no two hard ones follow each other, and the first after Morning is mild.
    func testANewWorldMeetsEveryAgeAndGetsItsBreathBack() {
        let hard: Set<Age> = [.longNoon, .smog, .blackout, .overclock, .deepFreeze, .yellowSign]; var orders: Set<[Age]> = []
        for seed in 1...20 as ClosedRange<UInt64> {
            let t = Trial(side: 16, seed: seed), a = t.r.ages.slots; orders.insert(a)
            XCTAssertEqual(a.first, t.r.age); XCTAssertEqual(Set(a), Set(Age.allCases)); XCTAssertFalse(hard.contains(a[1]))
            for (k, x) in a.enumerated() where hard.contains(x) { XCTAssertFalse(hard.contains(a[(k + 1) % a.count]), "\(a)") }
        }
        XCTAssertGreaterThan(orders.count, 5)
        XCTAssertEqual(Trial(side: 16, seed: 9).r.ages.slots, Trial(side: 16, seed: 9).r.ages.slots)
    }
    func testRainEndsADroughtAndIsNoticed() {
        let t = Trial(side: 32), r = t.r, land = r.part(LandDomain.self); r.setLaw("sky.weather", false)
        for i in r.land.tiles.indices { r.land.edit(i) { $0.biome = .meadow }; land.moist[i] = 10 }
        let all: [BodyID] = (0..<12).map { (k: Int) -> BodyID in let x = Float(12 + k % 4 * 2), y = Float(13 + k / 4 * 2); return r.create("human", at: SIMD2<Float>(x, y))! }; for a in all { r.souls[a]!.hushed = Set(Lore.urges.map(\.id)) }; let i = 16 * 32 + 16, dry = land.yield(i, r)
        r.part(SkyDomain.self).send("raincloud", at: [14, 16], r, seconds: 15, size: 6); var felt = false
        for _ in 0..<15 { t.run(1); felt = felt || all.contains { a in (r.souls[a]?.thoughts ?? []).contains { $0.text.hasPrefix("Rain. Actual rain.") } } }
        XCTAssertTrue(felt); XCTAssertGreaterThan(land.yield(i, r), dry * 1.2)
    }
    func testTheYearBeginsInMay() {
        let t = Trial(side: 16), r = t.r; defer { withExtendedLifetime(t) {} }
        let year: [Season] = [.spring, .summer, .summer, .summer, .autumn, .autumn, .autumn, .winter, .winter, .winter, .spring, .spring]
        XCTAssertEqual(r.season, .spring); XCTAssertEqual(Month.common[r.month], "May"); XCTAssertEqual(r.untilSeason(.autumn), Realm.month * 4, accuracy: 0.001); XCTAssertEqual(r.seasonSpent, 2.0 / 3, accuracy: 0.001)
        for y in 0..<3 { for m in 0..<12 {
            r.time = (Double(y * 12 + m) + 0.5) * Realm.month
            XCTAssertEqual(r.season, year[m], "month \(m)"); XCTAssertEqual(r.untilSeason(r.season), 0)
            XCTAssertEqual(r.seasonSpent, (Double((m + 2) % 3) + 0.5) / 3, accuracy: 0.001)
            XCTAssertEqual(Season.at(year: Double(y * 12 + m) * Realm.month / Realm.year), year[m])
        } }
        XCTAssertEqual(Season.depth(year: 3), 0); XCTAssertEqual(Season.depth(year: 1.3), 0); XCTAssertEqual(Season.depth(year: 0.7), 1)
        XCTAssertEqual(Season.allCases.reduce(0) { $0 + $1.growth }, 4, accuracy: 0.001)
    }
    func testHeldAgesStay() { let t = Trial(side: 16); t.wield("sky.hold", 0, 0); t.run(60 * 30); XCTAssertEqual(t.r.age, .morning) }
    func testEveryCloudChangesWhatIsBelow() { for k in SkyDomain.clouds.keys.sorted() { let t = Trial(); t.r.setLaw("sky.weather", false); t.r.setLaw("land.seeds", false); for i in 0..<t.r.land.tiles.count { t.r.land.edit(i) { $0.biome = .drywire } }; let a = t.r.land.tiles; t.wield("sky." + k, 30, 30); XCTAssertEqual(t.r.clouds.count, 1); t.run(15); XCTAssertNotEqual(t.r.land.tiles, a, k); t.run(60); XCTAssertEqual(t.r.clouds.count, 0, k) } }
    func testLightningHurtsChargesAndRunsAlongWater() { let t = Trial(); for x in 20..<30 { t.r.land.edit(30 * 64 + x) { $0.soil = .shallows; $0.rise = -1; $0.water = 85 } }; let a = t.r.create("human", at: [28.5, 30.5])!; t.r.souls[a]!.hushed = Set(Lore.urges.map(\.id)); t.r.part(SkyDomain.self).strike([24.5, 30.5], 1, t.r); XCTAssertLessThan(t.r.people.being(a)!.health, 1); XCTAssertGreaterThan(t.r.land[30 * 64 + 24].heat, 0) }
    func testAStormFollowsItsVictim() { let t = Trial(), a = t.r.create("human", at: [50, 50])!; t.r.souls[a]!.hushed = Set(Lore.urges.map(\.id)); let c = t.r.part(SkyDomain.self).send("thundercloud", at: [30, 50], t.r, seconds: 60, chasing: a); t.run(20); let p = t.r.clouds[c]!.at; XCTAssertLessThan(simd_distance(SIMD2(p.x, p.y), t.r.place(a) ?? [50, 50]), 3) }
    func testEveryPowerOfTheSkyDoesSomething() { for p in SkyDomain.powers { let t = Trial(); for i in 0..<t.r.land.tiles.count { t.r.land.edit(i) { $0.char = 40 } }; if p.id == "sky.clear" { t.wield("sky.raincloud", 20, 20) }; if p.id == "sky.age.morning" { t.r.setAge(.smog) }; let a = t.r.land.tiles, n = t.r.clouds.mapValues(\.left), g = t.r.age, s = t.r.ages; t.wield(p.id, 30, 30); XCTAssertTrue(a != t.r.land.tiles || n != t.r.clouds.mapValues(\.left) || g != t.r.age || s.slots != t.r.ages.slots || s.isHeld != t.r.ages.isHeld, p.id) } }
}

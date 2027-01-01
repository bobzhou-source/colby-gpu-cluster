import XCTest
import WorldSim
@testable import GodWorld

final class FireWeatherTests: XCTestCase {
    private func wood(_ seed: UInt64 = 1) -> Trial {
        let t = Trial(side: 24, seed: seed)
        for law in ["sky.weather", "land.seeds", "land.over", "land.grass", "land.erosion"] { t.r.setLaw(law, false) }
        t.r.time = Realm.month * 6
        for i in t.r.land.tiles.indices { t.r.land.edit(i) { $0.biome = .meadow; $0.growth = .tree; $0.stage = 200 } }
        return t
    }

    func testSameSparkInFiveWeathers() {
        enum Weather: CaseIterable { case summer, shower, snow, deep, falling }
        let areas = Weather.allCases.map { weather in
            var area = 0
            for seed in 1...16 {
                let t = wood(UInt64(seed)), r = t.r, land = r.part(LandDomain.self)
                for i in r.land.tiles.indices {
                    switch weather {
                    case .summer: break
                    case .shower: land.rain(i, r)
                    case .snow: r.land.edit(i) { $0.frost = 64 }
                    case .deep, .falling: r.land.edit(i) { $0.frost = 192 }
                    }
                }
                if weather == .falling { r.part(SkyDomain.self).send("snowcloud", at: [13.5, 12.5], r, size: 6) }
                // A single hot strike, strong enough to reach wood even through three layers.
                r.land.edit(12 * 24 + 13) { $0.fire = 180 }
                land.fires.add(12 * 24 + 13)
                t.run(5)
                area += r.land.tiles.filter { $0.char > 0 }.count
            }
            print("Burnt area \(weather): \(area) tiles across 16 woods")
            return area
        }
        for (a, b) in zip(areas, areas.dropFirst()) { XCTAssertGreaterThan(Double(a), 1.25 * Double(b), "\(areas)") }
    }

    func testFirePreviewShowsExactlyWhereTheSparkLands() {
        let t = wood(), r = t.r, middle = 12 * 24 + 12
        defer { withExtendedLifetime(t) {} }
        r.land.edit(middle) { $0.frost = 192 }
        r.land.edit(middle - 1) { $0.cover = .road }
        r.land.edit(middle + 1) { $0.fire = 60 }
        r.land.edit(middle - 24) { $0.cover = .solder }
        r.land.edit(middle + 24) { $0.water = 85 }
        let stroke = Stroke("land.fire", at: r.land.middle(middle), brush: Brush(radius: 1, shape: .square))
        let preview = AimWorld(r, names: nil).preview(stroke, style: .paint)
        let before = r.land.tiles
        XCTAssertNil(r.wield(stroke))
        let lit = Set(before.indices.filter { before[$0].fire == 0 && r.land[$0].fire > 0 })
        XCTAssertTrue(lit.contains(middle))
        XCTAssertTrue(lit.isDisjoint(with: [middle - 1, middle + 1, middle - 24, middle + 24]))
        XCTAssertEqual(Set(preview.cells.map { $0.0 }), lit)
    }

    func testFireBrushCanCatchAPersonOnBareGround() throws {
        let t = Trial(side: 24), r = t.r
        defer { withExtendedLifetime(t) {} }
        let point = SIMD2<Float>(12.5, 12.5), stroke = Stroke("land.fire", at: point, brush: Brush(radius: 0))
        XCTAssertNotNil(r.wield(stroke))
        let id = try XCTUnwrap(r.create("human", at: point))
        let preview = AimWorld(r, names: nil).preview(stroke, style: .paint)
        XCTAssertTrue(preview.cells.isEmpty)
        XCTAssertEqual(preview.number, 1)
        XCTAssertNil(r.wield(stroke))
        XCTAssertTrue(r.has(status: "burning", id))
        XCTAssertFalse(r.land.tiles.contains { $0.fire > 0 })
    }
    func testSparkPaysForMeltwaterBeforeItCanCharWood() {
        let t = wood(), i = 12 * 24 + 13
        t.r.land.edit(i) { $0.frost = 192 }
        t.wield("land.fire", 13.5, 12.5, radius: 0)
        t.run(0.1)
        let wet = t.r.land[i]
        XCTAssertGreaterThan(wet.water, 0); XCTAssertGreaterThan(wet.frost, 0)
        XCTAssertLessThan(wet.fire, 90); XCTAssertEqual(wet.char, 0)
        t.run(2)
        XCTAssertEqual(t.r.land[i].growth, .tree)
        XCTAssertFalse(t.r.land.tiles.contains { $0.fire > 0 || $0.char > 0 }, "\(t.r.land[i])")
    }

    func testGreatFireInDroughtLeavesAScarThatHeals() {
        let t = wood(3), r = t.r
        // This is about one fire. A meteor, or something made of fire that walks out of the ashes, may light another, and that one is theirs.
        for law in ["ruin.natural", "ruin.other"] { r.setLaw(law, false) }
        r.ages.isHeld = true; r.setAge(.longNoon)
        t.wield("land.fire", 12.5, 12.5, radius: 2)
        t.run(Realm.month * 3)
        let burnt = r.land.tiles.filter { $0.char > 0 }.count
        XCTAssertGreaterThan(burnt, r.land.tiles.count / 4)
        r.setAge(.morning); r.setLaw("land.seeds", true)
        t.run(Realm.year)
        let scar = r.land.tiles.filter { $0.char > 0 }.count
        XCTAssertGreaterThan(scar, 0)
        XCTAssertFalse(r.land.tiles.contains { $0.fire > 0 }, "a year later it still burns")
        for month in 1...36 { t.run(Realm.month); XCTAssertFalse(r.land.tiles.contains { $0.fire > 0 }, "it came back after \(month) months") }
        let left = r.land.tiles.filter { $0.char > 0 }.count
        print("Drought fire, after one and four years", burnt, scar, left)
        XCTAssertLessThan(left, scar / 4)
        XCTAssertFalse(r.land.tiles.contains { $0.fire > 0 })
    }

    func testSmallGroundFiresMeetWinter() {
        // Ground effects use the same field for an ember dart, hot feet, a fuse and a struck match.
        for amount: Float in [0.3, 0.6] {
            var counts: [Int] = []
            for weather in 0...2 {
                var burnt = 0
                for seed in 1...32 {
                    let t = wood(UInt64(seed)), r = t.r
                    for i in r.land.tiles.indices {
                        if weather == 1 { r.part(LandDomain.self).rain(i, r) }
                        if weather == 2 { r.land.edit(i) { $0.frost = 192 } }
                    }
                    r.land.edit(12 * 24 + 13) { $0[.fire] = amount }
                    t.run(Realm.month)
                    burnt += r.land.tiles.filter { $0.char > 0 }.count
                }
                counts.append(burnt)
            }
            print("Small ground fire", amount, counts)
            XCTAssertGreaterThan(counts[0], counts[1])
            XCTAssertGreaterThan(counts[1], counts[2])
        }
    }

    func testWinterHearthAndHouseStillWarmPeople() throws {
        let t = Trial(side: 32), r = t.r, towns = r.part(TownsDomain.self)
        let id = try XCTUnwrap(r.create("human", at: [15.5, 16.5]))
        let village = try XCTUnwrap(towns.settle(id, at: [16.5, 16.5], r))
        let fire = try XCTUnwrap(r.structures.values.first { $0.kind == "fire" })
        let house = try XCTUnwrap(towns.raise("house", 13 * 32 + 18, village, done: 1, r))
        r.setAge(.deepFreeze)
        r.part(SkyDomain.self).send("snowcloud", at: fire.middle, r, size: 7)
        t.run(0.5)
        r.souls[id]![.warmth] = 0.2
        towns.visit(fire.id, r)
        XCTAssertGreaterThan(r.souls[id]![.warmth], 0.3)
        towns.enter(id, house, "towns.warm", r)
        towns.visit(house, r)
        XCTAssertGreaterThan(r.souls[id]![.warmth], 0.4)
    }
}

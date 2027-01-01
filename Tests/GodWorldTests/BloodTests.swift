import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class BloodTests: XCTestCase {
    // Advance the real staggered weather pass without also evolving the test
    // substrate: no spontaneous fires, erosion, migrating animals or new rain.
    private func weather(_ r: Realm, _ units: Int) {
        let g = r.part(GoreDomain.self)
        for _ in 0..<(units * 30) { r.steps += 1; g.soak(r) }
    }
    private func skin(_ i: Int, _ r: Realm) throws -> GroundSkin {
        r.news.scene.removeAll(); Picture().draw(r)
        let x = (i % r.land.width) * 2, y = (i / r.land.width) * 2
        for change in r.news.scene {
            guard case let .patch(low, size, _, _, _, skin) = change else { continue }
            let a = x - Int(low.x), b = y - Int(low.y)
            if a >= 0, a < Int(size.x), b >= 0, b < Int(size.y) { return skin[b * Int(size.x) + a] }
        }
        XCTFail("No ground patch was emitted at \(i)")
        return GroundSkin()
    }
    func testSmallWoundSinksBeforeTheBattlefieldAndFeedsGrass() throws {
        let t = Trial(side: 16), r = t.r, g = r.part(GoreDomain.self), wound = 52, field = 120
        for i in [wound, field] { r.land.edit(i) { $0.growth = .grass; $0.biome = .meadow; $0.stage = 30 } }
        g.spill(r, at: r.land.middle(wound), 0.3, .red)
        for _ in 0..<3 { g.spill(r, at: r.land.middle(field), 0.7, .red) }
        let wet = try skin(wound, r)
        weather(r, 30)
        let dry = try skin(wound, r)
        XCTAssertLessThan(dry[.blood], wet[.blood]); XCTAssertGreaterThan(dry[.blood], 0)
        XCTAssertGreaterThan(dry.drying, wet.drying)
        weather(r, 80)
        XCTAssertEqual(g.smell(wound), 0); XCTAssertEqual(try skin(wound, r)[.blood], 0)
        XCTAssertGreaterThan(try skin(field, r)[.blood], 0); XCTAssertLessThan(r.land[field].blood, 64)
        XCTAssertGreaterThan(r.land[field].stage, r.land[wound].stage)
        weather(r, 60); XCTAssertEqual(r.land[field].blood, 0); XCTAssertTrue(g.stains.isEmpty)
    }
    func testStonePavingFloorAndIceHoldOnLongerThanSand() {
        let t = Trial(side: 16), r = t.r, g = r.part(GoreDomain.self)
        r.land.edit(50) { $0.soil = .sand }; r.land.edit(51) { $0.soil = .mountain }
        r.land.edit(52) { $0.cover = .road }; r.land.edit(53) { $0.isBuilt = true }
        r.land.edit(54) { $0.water = 180; $0.frost = 220 }
        for i in 50...54 { g.spill(r, at: r.land.middle(i), 0.3, .red) }
        weather(r, 90); XCTAssertEqual(r.land[50].blood, 0)
        for i in 51...54 { XCTAssertGreaterThan(r.land[i].blood, 0) }
        weather(r, 240); for i in 51...54 { XCTAssertEqual(r.land[i].blood, 0) }
    }
    func testRepeatedShowersWetTheGrassWithoutRaisingOrRepaintingIt() throws {
        let t = Trial(side: 16), r = t.r, land = r.part(LandDomain.self)
        let i = 99
        r.land.edit(i) { $0 = Tile() }
        let dry = try skin(i, r)
        for _ in 0..<10 { land.rain(i, r) }
        let wet = try skin(i, r)
        XCTAssertEqual(r.land[i].rise, 0); XCTAssertEqual(r.land[i].soil, .soil)
        XCTAssertFalse(r.land[i].hasPool)
        XCTAssertGreaterThan(wet[.wet], 0)
        var clean = wet; clean[.wet] = 0
        XCTAssertEqual(clean, dry)
        land.water.add(i); land.flow(r)
        XCTAssertGreaterThan(r.land[i - 1].water, 0)
        XCTAssertFalse(r.land[i - 1].isTouched)
    }
    func testShowerCarriesPigmentDownhillAndTheWaterClears() throws {
        let t = Trial(side: 16), r = t.r, g = r.part(GoreDomain.self)
        r.land.edit(56) { $0.rise = -1; $0.water = 85; $0.soil = .shallows }
        g.spill(r, at: r.land.middle(55), 0.4, .sap)
        let was = r.land[55].blood
        r.part(LandDomain.self).rain(55, r)
        XCTAssertLessThan(r.land[55].blood + r.land[56].blood, was)
        XCTAssertGreaterThan(try skin(56, r)[.blood], 0); XCTAssertEqual(g.colour(at: 56), GoreDomain.Juice.sap.colour)
        let after = g.smell(55); weather(r, 4)
        XCTAssertLessThan(g.smell(55), after); XCTAssertEqual(g.smell(56), 0)
        XCTAssertEqual(try skin(56, r)[.blood], 0)
        for _ in 0..<5 { r.part(LandDomain.self).rain(55, r) }
        weather(r, 10); XCTAssertEqual(g.smell(55), 0); XCTAssertEqual(g.smell(56), 0)
    }
    func testSnowCoversThePatchAndThawLeavesOnlyTheDregs() throws {
        let t = Trial(side: 16), r = t.r, g = r.part(GoreDomain.self)
        g.addBlood(r, 99, 0.6); let initial = r.land[99].blood
        r.land.edit(99) { $0.frost = 70 }; weather(r, 12)
        XCTAssertEqual(try skin(99, r)[.blood], 0)
        r.land.edit(99) { $0.frost = 0 }; weather(r, 1)
        let patch = try skin(99, r)
        XCTAssertGreaterThan(patch[.blood], 0); XCTAssertLessThan(r.land[99].blood, initial / 4)
        XCTAssertGreaterThan(patch.drying, 0); weather(r, 35); XCTAssertEqual(g.smell(99), 0)
    }
    func testBusyVillagerWaitsUntilFreeToCleanTheHearth() throws {
        let t = Trial(side: 24), r = t.r, g = r.part(GoreDomain.self), p = SIMD2<Float>(13.5, 12.5)
        let id = try XCTUnwrap(r.create("human", at: p) { $0.isGrown = true })
        _ = try XCTUnwrap(r.part(TownsDomain.self).settle(id, at: [12.5, 12.5], r))
        let i = try XCTUnwrap(r.land.index(p)), k = i + 1
        g.addBlood(r, k, 0.6)
        r.souls[id]!.urge = "gore.bury"; g.track(id, i, r.souls[id]!, r)
        XCTAssertGreaterThan(r.land[k].blood, 150)
        r.souls[id]!.urge = ""
        for _ in 0..<3 { g.track(id, i, r.souls[id]!, r) }
        XCTAssertEqual(g.smell(k), 0); XCTAssertEqual(try skin(k, r)[.blood], 0)
    }
    func testFreshBloodDrawsFliesAndHungryWolvesButASpongeAndFireEndTheTrail() throws {
        let t = Trial(side: 24), r = t.r, g = r.part(GoreDomain.self)
        let fly = try XCTUnwrap(r.create("fly", at: [9, 9])), wolf = try XCTUnwrap(r.create("wolf", at: [12, 10]))
        r.souls[wolf]![.food] = 0.25
        t.wield("gore.blood", 12, 12, radius: 0)
        for id in [fly, wolf] { XCTAssertTrue(r.has(status: "scenting", id)) }
        let i = try XCTUnwrap(r.land.index([12, 12]))
        t.wield("land.sponge", 12, 12, radius: 0); XCTAssertEqual(g.smell(i), 0)
        g.addBlood(r, i, 0.5); r.land.edit(i) { $0.fire = 120 }; weather(r, 1)
        XCTAssertEqual(g.smell(i), 0); XCTAssertEqual(try skin(i, r)[.blood], 0)
    }
    func testOpeningKeepsDryingAndTheLawOnlyChangesThePicture() throws {
        let t = Trial(side: 16), r = t.r, g = r.part(GoreDomain.self)
        g.addBlood(r, 69, 0.6); weather(r, 25)
        let full = try skin(69, r), smell = g.smell(69)
        r.setLaw("gore.some", true); let some = try skin(69, r)
        XCTAssertGreaterThan(some[.blood], 0); XCTAssertLessThan(some[.blood], full[.blood])
        r.setLaw("gore.off", true); XCTAssertEqual(try skin(69, r)[.blood], 0)
        let (save, land) = try Realm.read(r.saved()); try r.open(save, land)
        XCTAssertEqual(smell, g.smell(69)); r.setLaw("gore.off", false); r.setLaw("gore.some", false)
        XCTAssertEqual(try skin(69, r), full); weather(r, 85); XCTAssertEqual(g.smell(69), 0)
    }
    func testTheLastSickSpecksClearOnTheirOwn() throws {
        let t = Trial(side: 16), r = t.r
        r.land.edit(99) { $0.taint = 24 }
        XCTAssertGreaterThan(try skin(99, r)[.taint], 0)
        t.run(30)
        XCTAssertEqual(r.land[99].taint, 0)
        XCTAssertEqual(try skin(99, r)[.taint], 0)
    }
    func testOldHalfAndHiddenWorldsRestoreOneAmountAndDry() throws {
        for law in [GodWorld.Gore.some, .off] {
            let t = Trial(side: 16), r = t.r, g = r.part(GoreDomain.self)
            var scent = Data(repeating: 0, count: 256); scent[80] = 125
            r.land.edit(80) { $0.blood = law == .some ? 62 : 0 }
            let old = GoreDomain.Kept(stains: nil, soles: nil, scent: scent, juice: Data(repeating: 0, count: 256), remains: [], graves: [:], stirs: [], next: 1, digs: nil, noses: nil, bites: nil, shown: law.rawValue, haunts: nil)
            try g.load(PropertyListEncoder.binary.encode(old), r)
            XCTAssertEqual(r.land[80].blood, 125); weather(r, 100); XCTAssertEqual(g.smell(80), 0)
        }
    }
}

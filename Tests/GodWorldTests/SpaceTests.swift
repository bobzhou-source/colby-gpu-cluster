import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class SpaceTests: XCTestCase {
    final class Clock: @unchecked Sendable { var now = 100.0 }
    final class Wood {
        let clock = Clock(), driver: SimDriver, desk: Desk
        var r: Realm { desk.realm! }
        init() {
            var plan = WorldPlan(); plan.shape = .blank; plan.side = 48; plan.seed = 713
            desk = Desk(map: Land(origin: [-24, -24], width: 48, depth: 48), plan: plan)
            let clock = self.clock
            driver = SimDriver(.init(now: { clock.now }, calendar: { clock.now }, show: { _, _, _ in }), automatic: false)
            driver.post([.terrain(origin: [-24, -24], cell: 0.5, columns: 96, heights: .init(repeating: 0, count: 9216), paint: .init(repeating: 7 << 24, count: 9216), water: .init(repeating: -1e9, count: 9216))], whole: true)
            driver.join(desk); driver.settle(on: SimGround(low: [-24, -24], high: [24, 24], streets: [], seed: plan.seed))
            desk.setHaste(0); driver.show(); beat(); desk.setHaste(1)
        }
        func beat() { driver.stepOnce(); clock.now += SimDriver.dt; _ = driver.drain() }
        func grow(_ p: SIMD2<Float>, _ g: Growth, _ b: Biome = .meadow) {
            let i = r.land.index(p)!; r.land.edit(i) { $0.biome = b; $0.growth = g; $0.stage = 200 }
        }
        func root(_ i: Int) -> SIMD2<Float> {
            let h = Dice.hash(UInt64(i), 91), offset: Float = r.land[i].growth == .tree ? 0.12 : 0.18
            return r.land.middle(i) + SIMD2(Float(h & 255) / 255 - 0.5, Float(h >> 8 & 255) / 255 - 0.5) * 2 * offset
        }
    }

    func testForestVillage() throws {
        let w = Wood(), r = w.r
        for i in r.land.tiles.indices {
            let p = r.land.middle(i), h = Dice.hash(UInt64(i), 136) % 100
            guard simd_length(p) > 2, simd_length(p) < 17 else { continue }
            if h < 26 { w.grow(p, .tree, h < 8 ? .toadstool : .mosswood) }
            else if h < 31 { w.grow(p, .stone) }
            else if h < 39 { w.grow(p, .fruit) }
            else if h == 39 { r.land.edit(i) { $0.cover = .wallStone; $0.depth = 200 } }
        }
        w.beat(); w.beat()
        let town = try XCTUnwrap(r.part(TownsDomain.self).settle(nil, at: .zero, r))
        for j in 0..<96 {
            let p = SIMD2(Float(j % 12) - 5.5, Float(j / 12) - 3.5)
            let id = try XCTUnwrap(r.create(j < 60 ? "human" : j < 80 ? "sheep" : "goat", at: p) { $0.born = -22 })
            if j < 60 { r.join(id, .village, town) }
        }
        var middles = 0, pairs = 0, overlaps = 0, observations = 0, atRisk = 0
        for _ in 0..<1800 {
            w.beat()
            var bodies: [(SIMD2<Float>, Float)] = []
            for row in 0..<r.people.rows {
                guard let b = r.people.being(row), !b.isIndoors, !b.isDead,
                      [.civilian, .sheep, .goat].contains(b.kind) else { continue }
                let p = SIMD2(b.place.x, b.place.y), i = try XCTUnwrap(r.land.index(p)), t = r.land[i]
                observations += 1
                if t.growth == .tree && t.stage >= 150 && simd_distance(p, w.root(i)) < (t.biome == .toadstool ? 0.15 : 0.10) || t.growth == .stone && simd_distance(p, w.root(i)) < 0.28 || t.cover.isWall && simd_distance(p, r.land.middle(i)) < 0.24 { middles += 1 }
                if b.posture == .sleeping || b.posture == .feeding || b.posture == .down { continue }
                let radius: Float = b.kind == .civilian ? 0.18 : 0.20
                for (q, other) in bodies {
                    let d = simd_distance_squared(p, q); guard d < 1 else { continue }; pairs += 1
                    if d < (radius + other) * (radius + other) { overlaps += 1 }
                }
                bodies.append((p, radius))
            }
            atRisk += bodies.count
        }
        print("SPACE 60s: inside \(middles)/\(observations); overlapping \(overlaps)/\(pairs) pairs within one tile; awake \(atRisk)")
        XCTAssertGreaterThan(observations, 60_000); XCTAssertGreaterThan(pairs, 10_000)
        XCTAssertEqual(middles, 0); XCTAssertLessThan(Double(overlaps) / Double(pairs), 0.02)
    }
}

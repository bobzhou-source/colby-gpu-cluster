import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld
import class GodWorld.Picture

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

    func testClickAndWideBrushLandWherePreviewed() throws {
        let w = Wood(), r = w.r, p: SIMD2<Float> = [-6.123, 0.678]
        let click = Stroke("hand.spawn.human", at: p, brush: Brush(radius: 5))
        let preview = try XCTUnwrap(SpawnPlan.make("human", stroke: click, on: SpawnGround(r), seed: r.plan.seed).first)
        let before = Set(r.souls.keys)
        _ = r.ask(click)
        let arrivals = Set(r.souls.keys).subtracting(before)
        XCTAssertEqual(arrivals.count, 1)
        let one = try XCTUnwrap(arrivals.first.flatMap { r.people.being($0) })
        XCTAssertLessThan(simd_distance(SIMD2(one.place.x, one.place.y), p), 0.1)
        XCTAssertEqual(one.place.z, 0, accuracy: 0.001); XCTAssertEqual(one.place, preview.place)
        XCTAssertEqual(one.look, preview.look); XCTAssertEqual(one.posture, .standing)
        var brush = Stroke("hand.spawn.sheep", at: [5, 0], brush: Brush(radius: 4)); brush.amount = 20
        let ground = SpawnGround(r), plan = SpawnPlan.make("sheep", stroke: brush, on: ground, seed: ground.seed)
        let herd = Set(r.souls.keys); _ = r.ask(brush)
        let born = Set(r.souls.keys).subtracting(herd).compactMap { r.people.being($0) }
        XCTAssertEqual(born.count, 20)
        for (i, b) in born.enumerated() {
            XCTAssertTrue(plan.contains { $0.place == b.place && $0.look == b.look })
            XCTAssertLessThan(simd_distance(SIMD2(b.place.x, b.place.y), brush.at), 4)
            for c in born.prefix(i) { XCTAssertGreaterThanOrEqual(simd_distance(b.place, c.place), 0.55) }
        }
        let snapshot = SpawnGround(r), start = DispatchTime.now().uptimeNanoseconds
        var total: Float = 0
        for k in 0..<500 {
            let s = Stroke("hand.spawn.human", at: p + SIMD2(Float(k) * 0.008, 0))
            total += SpawnPlan.make("human", stroke: s, on: snapshot, seed: r.plan.seed)[0].place.x
        }
        print("SPACE pointer \((DispatchTime.now().uptimeNanoseconds - start) / 500) ns/plan, checksum \(total); Instance stride \(MemoryLayout<Instance>.stride), size \(MemoryLayout<Instance>.size)")
    }

    func testWalkAroundWoodAndFellFromBesideIt() throws {
        let w = Wood(), r = w.r
        for y in -2...2 { w.grow([0.5, Float(y) + 0.5], .tree, .toadstool) }
        w.beat(); w.beat()
        let id = try XCTUnwrap(r.create("human", at: [-4, 0.5]) { $0.born = -22; $0.isGrown = true })
        r.held.insert(id)
        let end: SIMD2<Float> = [5, 0.5]
        r.people.order(id, .go(SIMD3(end, 0), run: false))
        var excursion: Float = 0, closest = Float.infinity
        for _ in 0..<900 {
            w.beat()
            let p = try XCTUnwrap(r.place(id))
            excursion = max(excursion, abs(p.y - 0.5))
            for y in -2...2 { closest = min(closest, simd_distance(p, w.root(r.land.index([0.5, Float(y) + 0.5])!))) }
            if simd_distance(p, end) < 0.6 { break }
        }
        print("SPACE walk end \(try XCTUnwrap(r.place(id))) excursion \(excursion), closest trunk \(closest)")
        XCTAssertLessThan(simd_distance(try XCTUnwrap(r.place(id)), end), 0.65)
        XCTAssertGreaterThan(excursion, 0.25); XCTAssertGreaterThan(closest, 0.27)

        let forest = Wood(), village = forest.r, towns = village.part(TownsDomain.self)
        let tree: SIMD2<Float> = [4.5, 0.5], tile = village.land.index(tree)!
        forest.grow(tree, .tree, .mosswood); forest.beat(); forest.beat()
        let v = try XCTUnwrap(towns.settle(nil, at: .zero, village))
        let cutter = try XCTUnwrap(village.create("human", at: [1.75, 0.5]) { $0.born = -22; $0.isGrown = true })
        village.join(cutter, .village, v); village.held.insert(cutter)
        let root = forest.root(tile)
        for step in 0..<600 {
            if step % 6 == 0 { _ = towns.pursue("towns.woodcutter", cutter, village) }
            if village.land[tile].growth != .tree { break }
            forest.beat()
        }
        let distance = simd_distance(try XCTUnwrap(village.place(cutter)), root)
        print("SPACE felling distance \(distance)")
        XCTAssertNotEqual(village.land[tile].growth, .tree); XCTAssertGreaterThan(distance, 0.25); XCTAssertLessThan(distance, 1.3)
    }

    func testQuarterTurnedRackBlocksTheSameSideAsItsSpawnPreview() throws {
        let t = Trial(side: 24), r = t.r, picture = Picture()
        let i = try XCTUnwrap(r.land.tiles.indices.first { Dice.hash(UInt64($0), 91) >> 16 & 3 == 1 })
        r.land.edit(i) { $0.biome = .oldServers; $0.growth = .tree; $0.stage = 200 }
        picture.draw(r)
        let rack = try XCTUnwrap(r.news.scene.compactMap { c -> Instance? in
            if case let .put(_, x) = c, x.model.hasPrefix("god.plant.tree.") { return x }; return nil
        }.first)
        let root = try XCTUnwrap(SpawnGround.root(.tree, r.land[i], i, 200))
        let solids = SolidWorld(); solids.apply(r.news.scene)
        let edge: Float = 8.5 / 36
        XCTAssertLessThan(root.x, edge); XCTAssertGreaterThan(root.y, edge)
        XCTAssertFalse(solids.isSolid(rack.position + [edge, 0, 0.25]))
        XCTAssertTrue(solids.isSolid(rack.position + [0, edge, 0.25]))
    }

    func testFerryFacesItsCourseOnLaunchAndAfterTurning() throws {
        let t = Trial(side: 24), r = t.r, picture = Picture(), ref = r.ref()
        r.structures[ref] = Structure(id: ref, kind: "ferryBoat", low: [7, 7], high: [8, 8])
        r.structures[ref]!.numbers["yaw"] = 3
        picture.draw(r)
        let boat = try XCTUnwrap(r.news.scene.compactMap { c -> (InstanceID, Instance)? in
            if case let .put(id, x) = c, x.model.hasPrefix("god.house.ferryBoat.") { return (id, x) }; return nil
        }.first)
        XCTAssertEqual(boat.1.yaw, 3)
        r.structures[ref]!.numbers["yaw"] = 12
        picture.draw(r)
        XCTAssertTrue(r.news.scene.contains { c in
            if case let .move(id, _, yaw, _) = c { return id == boat.0 && yaw == 12 }; return false
        })
    }

    func testTrunkNotCrownInVoxelPhysics() {
        let solids = SolidWorld()
        var tree = Instance(model: "boughs", position: .zero); tree.collision = "trunk"
        let crown = Box(low: [-30, -30, 15], high: [30, 30, 32], color: 0x807050, material: .foliage)
        let trunk = Box(low: [-3, -3, 0], high: [3, 3, 28], color: 0x403024, material: .wood)
        solids.apply([.define("boughs", [trunk, crown]), .define("trunk", [trunk]), .put(17, tree)])
        XCTAssertNil(solids.trace(from: [-1, 0.4, 0.6], to: [1, 0.4, 0.6]))
        XCTAssertNotNil(solids.trace(from: [-1, 0, 0.6], to: [1, 0, 0.6]))
        solids.apply([.remove(17)])
        XCTAssertNil(solids.trace(from: [-1, 0, 0.6], to: [1, 0, 0.6]))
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
        var close = [String: Int]()
        for _ in 0..<1800 {
            w.beat()
            var bodies: [(SIMD2<Float>, Float, BodyKind, Float)] = []
            for row in 0..<r.people.rows {
                guard let b = r.people.being(row), !b.isIndoors, !b.isDead,
                      [.civilian, .sheep, .goat].contains(b.kind) else { continue }
                let p = SIMD2(b.place.x, b.place.y), i = try XCTUnwrap(r.land.index(p)), t = r.land[i]
                observations += 1
                if t.growth == .tree && t.stage >= 150 && simd_distance(p, w.root(i)) < (t.biome == .toadstool ? 0.15 : 0.10) || t.growth == .stone && simd_distance(p, w.root(i)) < 0.28 || t.cover.isWall && simd_distance(p, r.land.middle(i)) < 0.24 { middles += 1 }
                if b.posture == .sleeping || b.posture == .feeding || b.posture == .down { continue }
                let radius: Float = b.kind == .civilian ? 0.18 : 0.20
                for (q, other, kind, z) in bodies {
                    let d = simd_distance_squared(p, q); guard d < 1 else { continue }; pairs += 1
                    if d < (radius + other) * (radius + other) {
                        overlaps += 1
                        let slice = abs(b.place.z - z) >= 0.5 ? "on different levels" : "\(kind) + \(b.kind) \(b.posture)"
                        close[slice, default: 0] += 1
                    }
                }
                bodies.append((p, radius, b.kind, b.place.z))
            }
            atRisk += bodies.count
        }
        print("SPACE 60s: inside \(middles)/\(observations); overlapping \(overlaps)/\(pairs) pairs within one tile; awake \(atRisk)")
        print("SPACE close pairs \(close.sorted { $0.key < $1.key })")
        XCTAssertGreaterThan(observations, 60_000); XCTAssertGreaterThan(pairs, 10_000)
        XCTAssertEqual(middles, 0); XCTAssertLessThan(Double(overlaps) / Double(pairs), 0.02)
    }
}

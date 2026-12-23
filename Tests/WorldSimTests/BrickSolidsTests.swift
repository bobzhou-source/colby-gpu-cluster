import Metal
import XCTest
import simd
@testable import VoxelEngine
@testable import WorldSim

/// Everything `SolidWorld` answers, checked against a slow reading of the contract that shares no code with it.
final class BrickSolidsTests: XCTestCase {
    /// Boxes, instances and blows taken literally: a point is solid when the voxel it falls in is in a box and in no blow.
    private struct Brute {
        struct Thing { var i: Instance, boxes: [Box], cuts: [Edit] = [] }
        var things: [InstanceID: Thing] = [:], ground: Float = 0, half: Float = 12
        static func local(_ p: SIMD3<Float>, _ i: Instance) -> SIMD3<Float> {
            let d = p - i.position, a = -Float(i.yaw) * .pi / 8, z = d.z - d.x * i.tilt.x - d.y * i.tilt.y
            return SIMD3(cos(a) * d.x - sin(a) * d.y, sin(a) * d.x + cos(a) * d.y, z) * 36 / i.scale
        }
        /// Below zero inside the blow, measured at a voxel's centre.
        static func outside(_ v: SIMD3<Float>, _ e: Edit, _ i: Instance) -> Float {
            switch e {
            case let .sphere(c, r, _): return simd_distance(v, local(c, i)) - r * 36 / i.scale
            case let .box(low, high, _):
                let h = (high - low) * 18 / i.scale, d = v - local((low + high) / 2, i), a = Float(i.yaw) * .pi / 8
                return max(abs(cos(a) * d.x - sin(a) * d.y) - h.x, abs(sin(a) * d.x + cos(a) * d.y) - h.y, abs(d.z) - h.z)
            case .restore: return 1
            }
        }
        /// The instance and material at a point; nil in `sure` where rounding may decide.
        func at(_ p: SIMD3<Float>) -> (id: InstanceID?, solid: Bool, material: Material, sure: Bool) {
            if max(abs(p.x), abs(p.y)) < half, p.z < ground { return (nil, true, .meadow, ground - p.z > 0.001) }
            var sure = abs(p.z - ground) > 0.001, found: (InstanceID, Material)?
            for (id, t) in things.sorted(by: { $0.key < $1.key }) {
                let q = Self.local(p, t.i), v = SIMD3(q.x.rounded(.down), q.y.rounded(.down), q.z.rounded(.down)), f = q - v
                let edge = min(f.min(), 1 - f.max()) < 0.02
                func here(_ v: SIMD3<Float>) -> Material? { t.boxes.last { all($0.low .<= v) && all($0.high .> v) }?.material }
                if edge, (-1...1).contains(where: { dz in (-1...1).contains { dy in (-1...1).contains { dx in here(v + SIMD3(Float(dx), Float(dy), Float(dz))) != nil } } }) { sure = false }
                guard let m = here(v) else { continue }
                let cut = t.cuts.map { Self.outside(v + 0.5, $0, t.i) }.min() ?? 1
                if abs(cut) < 0.02 { sure = false }
                if cut > 0, found == nil { found = (id, m) }
            }
            return (found?.0, found != nil, found?.1 ?? .matte, sure)
        }
    }

    private struct Dice { var s: UInt64
        mutating func next(_ a: Float, _ b: Float) -> Float { s = s &* 6364136223846793005 &+ 1442695040888963407; let x = (s ^ s >> 33) &* 0xff51afd7ed558ccd; return a + (b - a) * Float((x ^ x >> 33) >> 40) / 16_777_216 }
        mutating func pick(_ n: Int) -> Int { min(n - 1, Int(next(0, Float(n)))) }
        mutating func point(_ r: Float, _ z0: Float, _ z1: Float) -> SIMD3<Float> { SIMD3(next(-r, r), next(-r, r), next(z0, z1)) }
    }

    private func land(_ half: Float) -> SceneChange { let n = Int(half) * 2
        return .terrain(origin: SIMD2(-half, -half), cell: 1, columns: n, heights: .init(repeating: 0, count: n * n), paint: .init(repeating: 7 << 24, count: n * n), water: .init(repeating: -9999, count: n * n)) }

    /// A crowded square: every yaw, some leaning, some large, some small, a third of them shot at.
    private func scene(_ seed: UInt64, things n: Int = 14, blows: Bool = true) -> (SolidWorld, Brute, Dice, [SceneChange]) {
        var d = Dice(s: seed), brute = Brute(), list = [land(12)]; let world = SolidWorld(bake: nil)
        for k in 0..<n {
            var boxes: [Box] = []
            for _ in 0..<(1 + d.pick(5)) {
                let low = SIMD3(Float(d.pick(60) - 40), Float(d.pick(60) - 40), Float(d.pick(30) - 2)), size = SIMD3(Float(1 + d.pick(40)), Float(1 + d.pick(40)), Float(1 + d.pick(60)))
                boxes.append(Box(low: low, high: low + size, color: 0x808080, material: Material.allCases[d.pick(9)]))
            }
            var i = Instance(model: "m\(k)", position: d.point(5, -0.3, 1), yaw: UInt8(k % 16), scale: k % 4 == 1 ? 1.7 : k % 4 == 2 ? 0.6 : 1)
            if k % 3 == 0 { i.tilt = SIMD2(d.next(-0.3, 0.3), d.next(-0.3, 0.3)) }
            let id = InstanceID(100 + k); brute.things[id] = .init(i: i, boxes: boxes)
            list += [.define(i.model, boxes), .put(id, i)]
            if blows, k % 3 != 2 { for _ in 0..<3 {
                let c = i.position + d.point(1, 0, 1.4), r = d.next(0.1, 0.7), e: Edit = d.pick(2) == 0 ? .sphere(center: c, radius: r, char: true) : .box(low: c - SIMD3(r, r * 0.4, r * 0.8), high: c + SIMD3(r, r * 0.4, r * 0.8), char: false)
                brute.things[id]!.cuts.append(e); list.append(.edit(id, e))
            } }
        }
        world.apply(list); return (world, brute, d, list)
    }

    func testEveryPointIsSolidExactlyWhenItsVoxelIs() {
        for seed in 1...12 as ClosedRange<UInt64> { var (w, b, d, _) = scene(seed), sure = 0, solid = 0
            for _ in 0..<6000 { let p = d.point(7, -0.5, 3.5), want = b.at(p); guard want.sure else { continue }
                sure += 1; if want.solid { solid += 1 }
                XCTAssertEqual(w.isSolid(p), want.solid, "seed \(seed) at \(p), \(String(describing: want.id))") }
            XCTAssertGreaterThan(sure, 4000); XCTAssertGreaterThan(solid, 400)
        }
    }

    func testSupportIsTheFirstSolidBelow() {
        for seed in 21...28 as ClosedRange<UInt64> { var (w, b, d, _) = scene(seed), checked = 0
            for _ in 0..<250 { let p = d.point(7, 0.2, 3.5); var q = p; while !b.at(q).solid { q.z -= 0.003 }
                let got = w.support(p); if b.at(q - SIMD3(0, 0, 0.004)).sure { checked += 1; XCTAssertEqual(got.z, q.z, accuracy: 0.012, "seed \(seed) under \(p)") } }
            XCTAssertGreaterThan(checked, 150)
        }
    }

    func testALineStopsAtTheFirstVoxelInItsWay() {
        for seed in 41...48 as ClosedRange<UInt64> { var (w, b, d, _) = scene(seed), hits = 0, free = 0
            for _ in 0..<250 { let p = d.point(7, 0.1, 3), q = d.point(7, -0.4, 3), n = Int(simd_distance(p, q) / 0.004) + 1
                let first = (0...n).first { b.at(p + (q - p) * (Float($0) / Float(n))).solid }.map { Float($0) / Float(n) }, got = w.trace(from: p, to: q)
                guard let got else { free += 1
                    // Between two samples of a corner rounding may decide; a real wall is met by many.
                    if let first { XCTAssertFalse((1...4).allSatisfy { let s = b.at(p + (q - p) * min(1, first + Float($0) / Float(n))); return s.solid && s.sure }, "seed \(seed): passed through a solid from \(p) to \(q)") }
                    continue }
                hits += 1; let t = simd_distance(p, got.point) / simd_distance(p, q)
                if let first { XCTAssertLessThan(t, first + 0.004, "seed \(seed): went too far from \(p) to \(q)") }
                guard t > 0 else { continue }
                XCTAssertEqual(simd_length(got.normal), 1, accuracy: 1e-3); XCTAssertLessThanOrEqual(simd_dot(got.normal, q - p), 1e-3, "the surface faces away")
                let inside = b.at(got.point - got.normal * 0.0015 + simd_normalize(q - p) * 0.0005)
                if inside.sure { XCTAssertTrue(inside.solid, "seed \(seed): stopped in the open at \(got.point)"); if inside.solid { XCTAssertEqual(got.material, inside.material); XCTAssertEqual(got.instance, inside.id ?? .max) } }
            }
            XCTAssertGreaterThan(hits, 60); XCTAssertGreaterThan(free, 5)
        }
    }

    /// Distance from a body's upright middle line to the nearest voxel there is, voxel by voxel, in each thing's own frame. The land is flat at zero and below everyone here.
    private func nearest(_ b: Brute, _ foot: SIMD3<Float>, _ r: Float, _ h: Float) -> Float {
        var best = Float.infinity
        for t in b.things.values { let unit = t.i.scale / 36, a = Brute.local(foot + SIMD3(0, 0, r), t.i), top = a.z + max(0, h - 2 * r) / unit, reach = r / unit + 1
            for z in Int((a.z - reach).rounded(.down))...Int(top + reach) { for y in Int((a.y - reach).rounded(.down))...Int((a.y + reach).rounded(.down)) { for x in Int((a.x - reach).rounded(.down))...Int((a.x + reach).rounded(.down)) {
                let v = SIMD3(Float(x), Float(y), Float(z)); guard t.boxes.contains(where: { all($0.low .<= v) && all($0.high .> v) }), t.cuts.allSatisfy({ Brute.outside(v + 0.5, $0, t.i) > 0 }) else { continue }
                let d = SIMD3(max(v.x - a.x, a.x - v.x - 1, 0), max(v.y - a.y, a.y - v.y - 1, 0), max(v.z - top, a.z - v.z - 1, 0)); best = min(best, simd_length(d) * unit) } } } }
        return best }

    func testABodyIsPushedOutOrIsFreeAlready() {
        var pushed = 0, stuck = 0, free = 0
        for seed in 61...70 as ClosedRange<UInt64> { var (w, b, d, _) = scene(seed, things: 6)
            let things = b.things.values.sorted { $0.i.model < $1.i.model }
            // Around the things themselves: most of an empty square tells nothing.
            for n in 0..<160 { let p = things[n % things.count].i.position * SIMD3(1, 1, 0) + d.point(1.6, 0, 1.5), r = d.next(0.1, 0.3), h = d.next(0.65, 1.1)
                guard let q = w.depenetrate(p, radius: r, height: h) else { free += 1; XCTAssertGreaterThan(nearest(b, p, r, h), r - 0.002, "seed \(seed): \(p) was called free"); continue }
                XCTAssertLessThan(nearest(b, p, r, h), r + 0.001, "seed \(seed): pushed out of nothing at \(p)")
                pushed += 1; if nearest(b, q, r, h) < r - 0.003 { stuck += 1 }
            }
        }
        print("depenetrate: \(pushed) pushed, \(stuck) still in a wall afterwards, \(free) free")
        XCTAssertGreaterThan(pushed, 300); XCTAssertGreaterThan(free, 100); XCTAssertLessThan(stuck, pushed / 50 + 1)
    }

    func testWaterEndsAtTheShoreAndUnderADeck() {
        let w = SolidWorld(bake: nil), n = 10, wet = (0..<n * n).map { $0 % n < 5 }
        w.apply([.terrain(origin: SIMD2(0, 0), cell: 1, columns: n, heights: wet.map { $0 ? -2 : 0 }, paint: .init(repeating: 0, count: n * n), water: wet.map { $0 ? -0.25 : -9999 }),
                 .define("pier", [Box(low: SIMD3(0, 0, -40), high: SIMD3(36, 36, 9), color: 0, material: .wood)]), .put(1, Instance(model: "pier", position: SIMD3(2, 2, 0)))])
        XCTAssertEqual(w.water(at: SIMD2(1.5, 1.5)) ?? 9, -0.25, accuracy: 1e-4); XCTAssertNil(w.water(at: SIMD2(7.5, 1.5))); XCTAssertNil(w.water(at: SIMD2(2.5, 2.5))); XCTAssertNil(w.water(at: SIMD2(40, 1)))
    }

    // MARK: Changes

    /// Whatever may answer differently lies in a region reported dirty, and equal things stay independent.
    func testChangesAreReportedWhereTheyHappenAndTwinsStayWhole() {
        var (w, _, d, _) = scene(81), last = w.revision
        let twin = [Box(low: SIMD3(-20, -20, 0), high: SIMD3(20, 20, 80), color: 0, material: .stone)]
        func difference(_ what: String, _ change: [SceneChange]) { let points = (0..<20_000).map { _ in d.point(9, -0.4, 4) }, before = points.map(w.isSolid); w.apply(change)
            let regions = w.dirty(since: last); XCTAssertGreaterThan(w.revision, last, what); last = w.revision; var changed = 0
            for (p, was) in zip(points, before) where w.isSolid(p) != was { changed += 1; XCTAssertTrue(regions.contains { all($0.low - 1e-3 .<= p) && all($0.high + 1e-3 .>= p) }, "\(what) changed \(p) in silence") }
            XCTAssertGreaterThan(changed, 0, what) }
        difference("put", [.define("twin", twin), .put(1, Instance(model: "twin", position: SIMD3(7, 7, 0), yaw: 1)), .put(2, Instance(model: "twin", position: SIMD3(-7, 7, 0), yaw: 1))])
        difference("edit", [.edit(1, .sphere(center: SIMD3(7, 7, 1), radius: 0.5, char: true))])
        XCTAssertFalse(w.isSolid(SIMD3(7, 7, 1))); XCTAssertTrue(w.isSolid(SIMD3(-7, 7, 1)), "a blow went through to the twin")
        for _ in 0..<20 { w.tick() }
        difference("move", [.move(1, to: SIMD3(7, -7, 0), yaw: 5, duration: 0.1)]); XCTAssertFalse(w.isSolid(SIMD3(7, -7, 1)), "the hole stayed behind")
        difference("restore", [.edit(1, .restore(fraction: 1))]); XCTAssertTrue(w.isSolid(SIMD3(7, -7, 1)))
        difference("remove", [.remove(1)])
        XCTAssertTrue(w.dirty(since: w.revision).isEmpty)
    }

    /// Tiles with the same fingerprint must answer alike, and bricks given back must come again the same, also when many ask at once.
    func testFingerprintsTellEveryDifferenceAndBricksComeBack() {
        let (w, _, dice, list) = scene(83); var d = dice; let points = (0..<30_000).map { _ in d.point(7, -0.4, 3.5) }, before = points.map(w.isSolid), prints = w.fingerprints(); w.rest()
        nonisolated(unsafe) var again = [Bool](repeating: false, count: points.count); again.withUnsafeMutableBufferPointer { out in nonisolated(unsafe) let out = out; DispatchQueue.concurrentPerform(iterations: 64) { k in for i in stride(from: k, to: points.count, by: 64) { out[i] = w.isSolid(points[i]) } } }
        XCTAssertEqual(before, again)
        let other = SolidWorld(bake: nil); other.apply(list); XCTAssertEqual(other.fingerprints(), prints, "the same city has other fingerprints")
        for (k, change) in [SceneChange.edit(100, .sphere(center: SIMD3(0, 0, 1), radius: 1, char: true)), .remove(103), .move(105, to: SIMD3(4, 4, 0), yaw: 3, duration: 0)].enumerated() {
            let one = SolidWorld(bake: nil); one.apply(list + [change]); let regions = SolidWorld.changes(prints, one.fingerprints())!; XCTAssertFalse(regions.isEmpty)
            for (p, was) in zip(points, before) where one.isSolid(p) != was { XCTAssertTrue(regions.contains { all($0.low .<= p) && all($0.high .>= p) }, "change \(k) at \(p) goes unnoticed") } }
        XCTAssertNil(SolidWorld.changes([], prints))
    }

    /// Hours of small changes must neither lose a region nor grow the log.
    func testForgottenChangesDirtyEverything() { let w = SolidWorld(bake: nil); w.apply([land(12), .define("b", [Box(low: SIMD3(0, 0, 0), high: SIMD3(9, 9, 9), color: 0, material: .stone)])])
        let old = w.revision; for k in 0..<3000 { w.apply([.put(UInt64(k), Instance(model: "b", position: SIMD3(Float(k % 20) - 10, 0, 0)))]) }
        XCTAssertTrue(w.dirty(since: old).contains { $0.low.x <= -500 && $0.high.x >= 500 }); XCTAssertLessThan(w.dirty(since: old).count, 1100) }

    /// Many things moved at once at two ends of the city leave what lies between alone.
    func testAHundredChangesAreNotTheWholeCity() { let w = SolidWorld(bake: nil); w.apply([land(12), .define("b", [Box(low: .zero, high: SIMD3(9, 9, 9), color: 0, material: .stone)])]); let old = w.revision
        let at = (0..<200).map { k -> SIMD3<Float> in let x: Float = k % 2 == 0 ? -200 : 200; return SIMD3(x + Float(k % 10) * 2, Float(k / 10) * 2, 0) }
        w.apply(at.enumerated().map { n, p -> SceneChange in .put(UInt64(n), Instance(model: "b", position: p)) }); let regions = w.dirty(since: old); XCTAssertLessThanOrEqual(regions.count, 64)
        for p in at { XCTAssertTrue(regions.contains { all($0.low .<= p) && all($0.high .>= p + 0.24) }) }
        XCTAssertLessThan(regions.reduce(0) { $0 + ($1.high.x - $1.low.x) * ($1.high.y - $1.low.y) }, 3000) }

    /// Bricks given back while somebody else cuts them are either all there or not said to be.
    func testBricksGivenBackWhileTheyAreCutAreNotLost() { let w = SolidWorld(bake: nil)
        w.apply([.define("b", [Box(low: .zero, high: SIMD3(36, 36, 36), color: 0, material: .stone)]), .put(1, Instance(model: "b", position: .zero))])
        let shape = w.uncut(near: [(low: .zero, high: SIMD2(1, 1))])[0]; var lost = 0
        for _ in 0..<300 { DispatchQueue.concurrentPerform(iterations: 4) { k in for _ in 0..<50 { if k == 0 { w.rest() } else { shape.cut() } } }; if !w.isSolid(SIMD3(0.5, 0.5, 0.5)) { lost += 1; w.rest() } }
        XCTAssertEqual(lost, 0) }

    /// The renderer's own answers come from the bricks it draws. Both must agree, blows and partial repairs included.
    func testThePictureAndTheSimulationShareEveryHole() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
        let engine = try EngineRenderer(device: device, store: XCTUnwrap(BrickPool(device: device, bake: nil, cache: nil, megabytes: 24)), library: EngineRenderer.library(on: device))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 128, height: 128, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; let target = device.makeTexture(descriptor: d)!
        let camera = Camera(scale: 1, translation: CGSize(width: -200, height: 0), viewport: CGSize(width: 64, height: 64), displayScale: 2); var time = 0.0
        func settle() { engine.world.finishEdits(); for _ in 0..<600 { time += 0.1; let c = queue.makeCommandBuffer()!; let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted()
            if !r.refining, engine.isSettled, !engine.world.bodies.contains(where: \.moving) { return }; usleep(1000) }; XCTFail(engine.unsettled) }
        var (w, _, dice, list) = scene(91)
        func same(_ what: String) { settle(); var solid = 0, wrong = 0
            for _ in 0..<30_000 { let p = dice.point(7, -0.2, 3.5), a = w.isSolid(p), b = engine.query.isSolid(p); if a { solid += 1 }
                // Two roundings of one float may differ on a voxel's very face.
                if a != b, Set([-1, 1].flatMap { s in [SIMD3<Float>(s, 0, 0), SIMD3(0, s, 0), SIMD3(0, 0, s)].map { w.isSolid(p + $0 * 1e-4) } }).count == 1 { wrong += 1 } }
            XCTAssertEqual(wrong, 0, what); XCTAssertGreaterThan(solid, 1000, what) }
        engine.apply(list); same("as built")
        list = [.edit(100, .sphere(center: SIMD3(0, 0, 1), radius: 3, char: true)), .edit(101, .box(low: SIMD3(-3, -3, 0), high: SIMD3(3, 3, 1), char: false))]; w.apply(list); engine.apply(list); same("after a blow")
        list = [.edit(100, .restore(fraction: 0.5)), .edit(103, .restore(fraction: 0.4))]; w.apply(list); engine.apply(list); same("half repaired")
        list = [.edit(100, .restore(fraction: 1))]; w.apply(list); engine.apply(list); same("repaired")
    }

    /// The frames prepared for walkers must be the ones the shader will look for: each of a cycle in its turn.
    func testEveryFrameOfAWalkIsPrepared() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let pass = try CrowdPass(device: device, library: EngineRenderer.library(on: device), format: EngineRenderer.format)
        pass.costumes = [.init(kind: 0, posture: 0, frames: [["stand"]], cloth: []), .init(kind: 0, posture: 1, frames: [(0..<8).map { "walk\($0)" }], cloth: [])]
        XCTAssertEqual((0..<256).map { pass.pose(CrowdBody(phase: UInt8($0), posture: 1, generation: 1)) }, (0..<256).map { 1 + $0 * 8 / 256 })
    }

    // MARK: A city of bricks

    /// The box city as models: one per instance, in its own voxels.
    static func city(_ box: BoxWorld) -> [SceneChange] {
        var list: [SceneChange] = [], columns = 200, heights: [Float] = [], water: [Float] = []; columns = 200
        for y in 0..<250 { for _ in 0..<columns { let g = BoxWorld.ground(1, Float(y) + 0.5); heights.append(g); water.append(g < BoxWorld.waterLevel ? BoxWorld.waterLevel : -9999) } }
        list.append(.terrain(origin: .zero, cell: 1, columns: columns, heights: heights, paint: .init(repeating: 7 << 24, count: heights.count), water: water))
        for (id, all) in Dictionary(grouping: box.boxes, by: \.instance).sorted(by: { $0.key < $1.key }) {
            let o = all.reduce(all[0].low) { simd_min($0, $1.low) }
            list += [.define("c\(id)", all.map { b in Box(low: ((b.low - o) * 36).rounded(.toNearestOrEven), high: ((b.high - o) * 36).rounded(.toNearestOrEven), color: 0x808080, material: b.material) }), .put(id, Instance(model: "c\(id)", position: o))]
        }
        return list
    }
    private func truth(_ box: BoxWorld, _ people: Int) -> Truth { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: people / 40, atWork: 0, low: p.low, high: p.high) }; return t }

    func testTheSameInputGivesTheSameHistoryThroughBricks() {
        let box = BoxWorld(), scene = Self.city(box), base = truth(box, 2000)
        func run(_ threads: Int) -> [UInt64] {
            let solid = SolidWorld(bake: nil); solid.apply(scene)
            let w = CrowdWorld(solids: solid, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 6000, threads: threads)
            return (0..<600).map { step in solid.tick(); var input = SimInput(truth: base)
                if step == 60 { input.cues = [.outbreak(at: [40, 23, 0], count: 600)] }
                if step == 200 { solid.apply([.edit(BoxWorld.twoStoreyID, .sphere(center: [100, 25.2, 0.8], radius: 1.6, char: true))]) }
                if step == 300 { solid.apply([.move(12, to: [84, 49, 0], yaw: 0, duration: 1)]) }
                w.step(input)
                if step % 60 == 59 { let c = w.store.columns; for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working && !c.flags[i].contains(.airborne) && !c.flags[i].contains(.stray) {
                    XCTAssertFalse(solid.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.3]), "row \(i) stands in a wall at step \(step)") } }
                return w.stateHash } }
        let one = run(1); XCTAssertEqual(Set(one).count, one.count, "the world stood still")
        for n in [2, 4] { XCTAssertNil(zip(one, run(n)).enumerated().first { $0.element.0 != $0.element.1 }?.offset, "first differing step on \(n) threads") }
    }

    /// The same city surveyed twice, by however many cores, is the same ground with the same people on it.
    func testTwoSurveysOfOneCityAreOne() {
        let box = BoxWorld(), scene = Self.city(box), base = truth(box, 2000)
        func compare(_ what: String, _ times: Int, _ make: () -> any Solids) { var grounds: [Data] = [], people: [[SIMD4<Float>]] = [], hashes: [UInt64] = []
            for _ in 0..<times { let w = CrowdWorld(solids: make(), low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 6000, threads: 1); grounds.append(w.survey()); w.step(.init(truth: base)); let c = w.store.columns
                people.append((0..<w.store.rows).map { SIMD4(c.place[$0].x, c.place[$0].y, c.height[$0], Float(c.goal[$0])) }); hashes.append(w.stateHash) }
            for k in 1..<times { let bytes = grounds[0] == grounds[k] ? 0 : zip(grounds[0], grounds[k]).lazy.filter { $0 != $1 }.count, rows = zip(people[0], people[k]).filter { $0 != $1 }.count
                if k == 1 || bytes + rows > 0 { print("TWICE \(what): \(grounds[0].count) and \(grounds[k].count) bytes, \(bytes) differ; \(people[0].count) and \(people[k].count) rows, \(rows) differ; hash \(hashes[0] == hashes[k])") }
                XCTAssertEqual(bytes, 0, what); XCTAssertEqual(rows, 0, what); XCTAssertEqual(hashes[0], hashes[k], what) } }
        compare("boxes", 20) { BoxWorld() }
        compare("bricks on demand", 5) { let s = SolidWorld(bake: nil); s.apply(scene); return s }
        compare("bricks beforehand", 2) { let s = SolidWorld(bake: nil); s.apply(scene); for b in box.boxes { _ = s.isSolid((b.low + b.high) / 2) }; return s }
    }

    /// Ground read from a file and looked at again where the city changed is the ground a fresh survey finds: every floor, how high it is, who fits there,
    /// what connects, and where people rest. The order in which storeys were numbered may differ, and with it who goes where.
    func testAChangedCityFromTheFileIsTheFreshOne() {
        let box = BoxWorld(), scene = Self.city(box), base = truth(box, 800), old = SolidWorld(bake: nil); old.apply(scene)
        func make(_ s: SolidWorld, _ file: Data?, _ c: [(low: SIMD3<Float>, high: SIMD3<Float>)]) -> CrowdWorld { CrowdWorld(solids: s, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 6000, threads: 1, survey: file, changed: c) }
        let file = make(old, nil, []).survey()
        for (what, change) in [("hole", SceneChange.edit(BoxWorld.twoStoreyID, .sphere(center: [100, 25.2, 0.8], radius: 1.6, char: true))), ("gone", .remove(12)), ("moved", .move(3, to: [84, 49, 0], yaw: 0, duration: 0))] {
            let now = SolidWorld(bake: nil); now.apply(scene + [change]); let regions = SolidWorld.changes(old.fingerprints(), now.fingerprints())!, a = make(now, nil, []), b = make(now, file, regions)
            XCTAssertTrue(b.recalled)
            /// Both storeys of every cell, the lower first.
            func stands(_ w: CrowdWorld) -> [SIMD4<Float>] { let v = w.footing.view; return (0..<v.base).map { c in var all = [(Float(v.z[c]), Float(v.clear[c]))]; let x = c % v.width, y = c / v.width, t = v.upper[(y >> 4) * v.tilesAcross + (x >> 4)]
                if t >= 0 { let n = Int(t) + (y & 15) << 4 + (x & 15); all.append((Float(v.z[n]), Float(v.clear[n]))) } else { all.append((-.infinity, -64)) }; all.sort { $0 < $1 }; return SIMD4(all[0].0, all[0].1, all[1].0, all[1].1) } }
            /// Every floor of the surface with who fits, which ways are open, and the island it lies on, named by its first cell.
            func floors(_ w: CrowdWorld) -> [SIMD4<Int32>] { let s = w.paths.surface; var names: [Int32: Int32] = [:], out: [SIMD4<Int32>] = []
                for y in 0..<s.depth { for x in 0..<s.width { for r in 0..<Surface.floors { let n = s.node(x, y, rank: r); if n < 0 { break }; let i = w.paths.portals.island(n, .person), k = Int32((y * s.width + x) * 4 + r); if i >= 0, names[i] == nil { names[i] = k }
                    out.append(SIMD4(k, Int32(s.floor[n]) << 8 | Int32(s.fit[n]), Int32(s.open[n * 3]) | Int32(s.open[n * 3 + 1]) << 8 | Int32(s.open[n * 3 + 2]) << 16, i < 0 ? -1 : names[i]!)) } } }; return out }
            let p = stands(a), q = stands(b), f = floors(a), g = floors(b), odd = zip(p, q).filter { $0 != $1 }.count, off = zip(f, g).filter { $0 != $1 }.count
            a.step(.init(truth: base)); b.step(.init(truth: base)); func rests(_ w: CrowdWorld) -> Set<SIMD3<Float>> { Set((0..<w.spotCount).map { w.spots[$0].at }) }; let r = rests(a), t = rests(b)
            print("CHANGED \(what): \(regions.count) regions; \(odd) of \(p.count) cells stand otherwise; \(f.count) and \(g.count) floors, \(off) differ; \(r.count) places, \(r.symmetricDifference(t).count) not shared; same history \(a.stateHash == b.stateHash)")
            for k in p.indices.filter({ p[$0] != q[$0] }).prefix(4) { let c = a.footing.view.center(k); print("  cell at \(c.x),\(c.y): fresh \(p[k]), from the file \(q[k])") }
            XCTAssertEqual(odd, 0, what); XCTAssertEqual(f.count, g.count, what); XCTAssertEqual(off, 0, what); XCTAssertEqual(r, t, what) }
    }

    /// BRICK_BENCH=1: what a step costs on bricks against the same city as plain boxes.
    func testBenchBricksAgainstBoxes() throws {
        guard ProcessInfo.processInfo.environment["BRICK_BENCH"] != nil else { throw XCTSkip("set BRICK_BENCH=1") }
        let box = BoxWorld(), base = truth(box, 9000), bricks = SolidWorld(bake: nil); bricks.apply(Self.city(box)); let clock = ContinuousClock()
        for (what, solids) in [("boxes", box as any Solids), ("bricks", bricks as any Solids), ("boxes again", BoxWorld() as any Solids)] {
            let w = CrowdWorld(solids: solids, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 12_000, threads: 1); var t: [Double] = []
            for step in 0..<960 { var input = SimInput(truth: base); if step == 480 { input.cues = [.outbreak(at: [40, 23, 0], count: 2000)] }; let d = clock.measure { w.step(input) }; if step >= 60 { t.append(Double(d.components.attoseconds) * 1e-15) } }
            func say(_ a: ArraySlice<Double>) -> String { let v = a.sorted(); return String(format: "median %.2f p95 %.2f worst %.2f", v[v.count / 2], v[v.count * 95 / 100], v.last!) }
            print("BRICKBENCH \(what): \(w.population) people; quiet \(say(t[..<420])) ms; with an outbreak \(say(t[420...])) ms; survey \(w.opening)") }
    }

    /// A thing of a new model comes with its model in the same news, and neither it nor its neighbours are cut inside a step.
    func testEverythingAboutANewModelIsCutBeforehand() {
        let solid = SolidWorld(bake: nil)
        solid.apply([.define("old", [Box(low: .zero, high: SIMD3(36, 36, 72), color: 0, material: .stone)]), .put(1, Instance(model: "old", position: SIMD3(10, 10, 0)))])
        let news: [SceneChange] = [.define("new", [Box(low: .zero, high: SIMD3(72, 36, 36), color: 0, material: .stone)]), .put(2, Instance(model: "new", position: SIMD3(12, 10, 0)))]
        let list = solid.uncut(about: news); XCTAssertEqual(list.count, 2, "the new one and its neighbour"); for u in list { u.cut() }
        solid.apply(news); XCTAssertTrue(solid.uncut(near: [(low: SIMD2(8, 8), high: SIMD2(16, 14))]).isEmpty)
        XCTAssertTrue(solid.isSolid(SIMD3(13, 10.5, 0.5)))
    }

    /// A wall across the only bridge shuts it; the simulation's own blow opens it again, for walkers as for eyes.
    func testAHoleTheSimulationMakesIsAWay() {
        let solid = SolidWorld(bake: nil), scene = Self.city(BoxWorld()); solid.apply(scene)
        solid.apply([.define("wall", [Box(low: .zero, high: SIMD3(216, 36, 108), color: 0, material: .stone)]), .put(5000, Instance(model: "wall", position: SIMD3(77, 120, 0)))])
        let paths = Fields(surface: Surface(low: [0, 0, -4], high: [200, 250, 40])); paths.surface.rebuildAll(solid); paths.refresh(solid, work: .max)
        let goal = paths.goal([[80, 158, 0]]), from = SIMD3<Float>(80, 92, 0)
        _ = paths.heading(from: from, goal: goal, size: .person); paths.refresh(solid, work: .max)
        XCTAssertNil(paths.heading(from: from, goal: goal, size: .person), "a shut bridge has no way")
        solid.apply([.edit(5000, .box(low: SIMD3(79, 119, 0), high: SIMD3(81, 122, 2), char: true))])
        for _ in 0..<4 { paths.refresh(solid, work: .max); _ = paths.heading(from: from, goal: goal, size: .person) }
        guard let h = paths.heading(from: from, goal: goal, size: .person) else { return XCTFail("the hole is no way") }
        XCTAssertGreaterThan(h.y, 0.3)
    }
}

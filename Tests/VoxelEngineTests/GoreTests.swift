import Metal
import XCTest
import simd
@testable import VoxelEngine

/// Blood, shots and blasts on a small street of their own.
final class GoreTests: XCTestCase {
    private static let shared: (MTLDevice, MTLCommandQueue, MTLLibrary)? = MTLCreateSystemDefaultDevice().flatMap { d in d.makeCommandQueue().flatMap { q in (try? EngineRenderer.library(on: d)).map { (d, q, $0) } } }
    private static func box(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: Material) -> Box { Box(low: SIMD3(x, y, z), high: SIMD3(x + w, y + d, z + h), color: c, material: m) }
    /// A tower from (1, 1) to (3.5, 3.2), 11 high, on a paved street.
    private final class Street { let engine: EngineRenderer, queue: MTLCommandQueue, target: MTLTexture, width: Int, height: Int; var camera: Camera, time = 0.0, sky = Sky()
        init(scale: CGFloat = 2.6, width: Int = 480, height: Int = 360) throws { guard let g = GoreTests.shared else { throw XCTSkip("no Metal device") }
            (queue, self.width, self.height) = (g.1, width, height); engine = try EngineRenderer(device: g.0, store: XCTUnwrap(BrickPool(device: g.0, bake: nil, cache: nil, megabytes: 24)), library: g.2)
            let size = CGSize(width: width / 2, height: height / 2); camera = Camera(scale: scale, translation: CGSize(width: size.width / 2 - 250 * scale, height: size.height * 0.4 - 62 * scale), viewport: size, displayScale: 2)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared; target = g.0.makeTexture(descriptor: d)!
            sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1
            var slab = Instance(model: "slab", position: SIMD3(-12, -12, 0)); slab.flat = true
            engine.apply([.sky(sky), .terrain(origin: SIMD2(-20, -20), cell: 1, columns: 40, heights: .init(repeating: 0, count: 1600), paint: .init(repeating: 7 << 24 | 0xB4BB95, count: 1600), water: .init(repeating: -9999, count: 1600)),
                .define("tower", [GoreTests.box(0, 0, 0, 90, 80, 400, 0xB47B4D, .stone)]), .define("post", [GoreTests.box(0, 0, 0, 12, 12, 60, 0x6A6A6A, .stone)]), .define("slab", [GoreTests.box(0, 0, 0, 900, 900, 6, 0xC5B99F, .hardscape)]), .put(1, slab), .put(2, Instance(model: "tower", position: SIMD3(1, 1, 0)))]) }
        @discardableResult func frame(_ dt: Double = 1.0 / 60) -> FrameReport { time += dt; let c = queue.makeCommandBuffer()!; let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); XCTAssertNil(c.error); return r }
        func settle() { for _ in 0..<600 { if !frame(0.02).refining && engine.isSettled { return }; usleep(1000) }; XCTFail("never settled") }
        var picture: [UInt32] { var p = [UInt32](repeating: 0, count: width * height); target.getBytes(&p, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0); return p } }
    private func changed(_ a: [UInt32], _ b: [UInt32]) -> Int { zip(a, b).filter { $0 != $1 }.count }
    /// How far a picture is from another in all, so half a stain counts half.
    private func far(_ a: [UInt32], _ b: [UInt32]) -> Int { zip(a, b).reduce(0) { s, p in [UInt32(0), 8, 16].reduce(s) { $0 + abs(Int(p.0 >> $1 & 255) - Int(p.1 >> $1 & 255)) } } }

    func testStructsMatchTheShader() { XCTAssertEqual(MemoryLayout<GoreThrow>.stride, 112); XCTAssertEqual(MemoryLayout<Gore.View>.stride, 80) }

    func testAQuietStreetDrawsNothing() throws { let s = try Street(); s.settle(); let before = s.picture
        s.engine.gore.add([], at: s.time, over: 0.03); XCTAssertFalse(s.frame().moving); XCTAssertFalse(s.engine.gore.isLive); XCTAssertEqual(s.engine.gore.bytes + s.engine.gore.keptBytes, 0); XCTAssertEqual(s.picture, before) }

    func testABattleNeverOverfillsTheRings() throws { let s = try Street(); s.settle(); let gore = s.engine.gore, busy = Burst.Kind.allCases.flatMap { k in (0..<40).map { Burst(k, at: SIMD3(Float($0 % 8) - 4, 5, 0.5), along: SIMD3(2, 0, 0)) } }
        var most = ([0, 0, 0], 0)
        for i in 0..<900 { gore.add(busy, at: s.time, over: 1.0 / 30); if i % 3 == 0 { s.frame(0.1); let n = gore.counts; most = (zip(most.0, n.bits).map(max), max(most.1, n.stains)) } }
        for (n, limit) in zip(most.0, Gore.bits) { XCTAssertLessThanOrEqual(n, limit); XCTAssertGreaterThan(n, 100) }; XCTAssertEqual(most.1, Gore.stains); XCTAssertLessThanOrEqual(gore.bytes, 3 << 20)
        gore.add((0..<5000).map { _ in Burst(.spray, at: SIMD3(0, 5, 0.5), along: SIMD3(1, 0, 0)) }, at: s.time, over: 0); s.frame(); XCTAssertLessThanOrEqual(gore.counts.bits[0], Gore.bits[0]) }

    func testStainsStayThenFadeAndLeaveNothing() throws { let s = try Street(); s.settle(); let before = s.picture, gore = s.engine.gore, fought = s.time
        gore.add([Burst(.pool, at: SIMD3(-1, 4, 0.4)), Burst(.spray, at: SIMD3(-1, 4, 0.6), along: SIMD3(1, 0, 0))], at: fought, over: 0); XCTAssertTrue(s.frame().moving, "blood in the air asks for frames")
        for _ in 0..<40 { s.frame(0.4) }; let stained = s.picture; XCTAssertGreaterThan(changed(stained, before), 150); XCTAssertFalse(s.frame().moving, "dry stains ask for none")
        s.frame(fought + 89 - s.time); XCTAssertEqual(gore.strength, 1); let old = far(s.picture, before); XCTAssertGreaterThan(old, 0)
        s.frame(fought + 95.5 - s.time); XCTAssertTrue(s.frame().moving); XCTAssertLessThan(far(s.picture, before), old * 7 / 10)
        s.frame(fought + 101 - s.time); XCTAssertFalse(gore.isLive); XCTAssertEqual(gore.bytes + gore.keptBytes, 0); XCTAssertEqual(s.picture, before); XCTAssertFalse(s.frame().moving) }

    /// Fresh stains are laid again and again by a battle that lasts; the first must not be gone before the last is over.
    func testStainsCountFromTheEndOfTheFight() throws { let s = try Street(); s.settle(); let gore = s.engine.gore; gore.add([Burst(.pool, at: SIMD3(-1, 4, 0.4))], at: s.time, over: 0); s.frame()
        s.frame(80); gore.add([Burst(.shot, at: SIMD3(-1, 4, 0.6), along: SIMD3(2, 0, 0))], at: s.time, over: 0); s.frame(); s.frame(60); XCTAssertEqual(gore.strength, 1); s.frame(45); XCTAssertFalse(gore.isLive) }

    func testRainWashesBloodAway() throws { func left(_ rain: Float) throws -> Int { let s = try Street(); s.sky.rain = rain; s.engine.apply([.sky(s.sky)]); s.settle(); s.engine.passes = [s.engine.passes[0]]; s.frame()
            s.engine.gore.add([Burst(.pool, at: SIMD3(-1, 4, 0.4)), Burst(.spray, at: SIMD3(-1, 4, 0.6), along: SIMD3(1, 0, 0))], at: s.time, over: 0); for _ in 0..<200 { s.frame(0.25) }; let stained = s.picture; s.engine.gore.sleep(); s.frame(0)
            for _ in 0..<240 { s.frame(0.25) }; XCTAssertFalse(s.engine.gore.isLive); return far(stained, s.picture) }
        let dry = try left(0), wet = try left(1); XCTAssertGreaterThan(dry, 0); XCTAssertLessThan(wet, dry * 6 / 10) }

    func testAPoolBehindTheTowerStaysHidden() throws { let s = try Street(); s.settle(); let before = s.picture; s.engine.gore.add([Burst(.pool, at: SIMD3(0.4, 0.4, 0.4), force: 0.5)], at: s.time, over: 0); for _ in 0..<30 { s.frame(0.5) }; XCTAssertEqual(changed(s.picture, before), 0) }

    /// A full fight against the same street in peace, by turns so the Mac's other work falls on both, and then a fight ten times as large. CGC_GORE_COST asks for it;
    /// it may name a folder for the last pictures, to hold two versions of the shaders against each other. CGC_GORE_SCALES picks other zooms.
    func testCost() throws { let env = ProcessInfo.processInfo.environment; guard let folder = env["CGC_GORE_COST"] else { throw XCTSkip("a measurement") }
        let clock = try XCTUnwrap(GoreTests.shared.flatMap { PassClock($0.0) }); PassClock.shared = clock; defer { PassClock.shared = nil }
        for scale in (env["CGC_GORE_SCALES"] ?? "1.6,2.6").split(separator: ",").compactMap({ Double($0) }).map({ CGFloat($0) }) { for size in [1, 10] {
            let peace = try Street(scale: scale, width: 1280, height: 800), war = try Street(scale: scale, width: 1280, height: 800); peace.settle(); war.settle(); (peace.time, war.time) = (1000, 1000); _ = clock.take()
            func fight(_ i: Int) -> [Burst] { (0..<size).flatMap { n -> [Burst] in func p(_ k: Int) -> SIMD3<Float> { SIMD3(Float((i * 7 + k * 13 + n * 37) % 160) / 10 - 8, Float((i * 11 + k * 5 + n * 29) % 120) / 10 - 2, 0.6) }
                return (0..<4).map { Burst(.shot, at: p($0), along: SIMD3(4, 1, 0)) } + (4..<8).map { Burst(.spray, at: p($0), along: SIMD3(1, 0, 0), dark: $0 & 1 == 0) } + [Burst(.stone, at: p(8)), Burst(.casing, at: p(9), along: SIMD3(0, 1, 1)), Burst(.pool, at: p(10))] + (i % 60 == 0 ? [Burst(.blast, at: p(11), force: 2)] : []) } }
            for i in 0..<900 { war.engine.gore.add(fight(i), at: war.time, over: 1.0 / 30); war.frame(1.0 / 30); if i % 100 == 0 { usleep(1000) } }; _ = clock.take(); var gpu: [[(name: String, ms: Double)]] = [[], []], cpu: [[Double]] = [[], []]
            for i in 900..<1050 { peace.frame(1.0 / 30); gpu[0] += clock.take(); cpu[0].append(peace.frame(0).cpuMilliseconds); _ = clock.take(); war.engine.gore.add(fight(i), at: war.time, over: 1.0 / 30); let r = war.frame(1.0 / 30); gpu[1] += clock.take(); cpu[1].append(r.cpuMilliseconds) }
            func middle(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
            for (k, side) in ["peace", "war"].enumerated() { let names = Set(gpu[k].map(\.name)).sorted(); print("GORE COST \(scale) x\(size) \(side): main thread \(String(format: "%.3f", middle(cpu[k]))) ms; GPU " + names.map { n in "\(n) \(String(format: "%.3f", middle(gpu[k].filter { $0.name == n }.map(\.ms))))" }.joined(separator: ", ")) }
            print("GORE COST \(scale) x\(size) holds \(war.engine.gore.counts), \(war.engine.gore.keptBytes >> 20) MB kept")
            if folder.hasPrefix("/") { try war.picture.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "\(folder)/war-\(scale)-x\(size).bgra")) } } } } }

    /// The layer holds what was painted; it must show the same as painting everything afresh, whatever the camera did in between.
    /// Pools that overlap blend in a different order, so a scattered few tone levels may differ; the eye cannot tell.
    func testKeptBloodSurvivesPanningAndTime() throws { let s = try Street(); s.settle(); let gore = s.engine.gore, home = s.camera, empty = s.picture
        for i in 0..<30 { gore.add([Burst(.spray, at: SIMD3(Float(i % 6) - 3, 5, 0.6), along: SIMD3(1, 0.3, 0)), Burst(.pool, at: SIMD3(Float(i % 5) - 2, 6, 0.4))], at: s.time, over: 0.03); s.frame(1.0 / 30) }
        for _ in 0..<600 { s.frame(1.0 / 30) }; let kept = s.picture, marked = changed(kept, empty); XCTAssertGreaterThan(marked, 300); XCTAssertGreaterThan(gore.counts.stains, 60)
        for i in 1...40 { s.camera.translation.width = home.translation.width + CGFloat(i * 9); s.camera.translation.height = home.translation.height - CGFloat(i * 5); s.frame(1.0 / 60) }
        // Blood stays where it fell as the view slides over more than a layer width: at every stop what is kept must match a fresh paint there.
        var stops: [(CGFloat, CGFloat, [UInt32])] = []
        for i in 1...30 { let w = home.translation.width + CGFloat(i * 10), h = home.translation.height - CGFloat(i * 4); s.camera.translation.width = w; s.camera.translation.height = h; s.frame(1.0 / 60)
            if i % 5 == 0 { s.settle(); stops.append((w, h, s.picture)) } }
        for (w, h, seen) in stops { s.camera.translation.width = w; s.camera.translation.height = h; gore.sleep(); s.frame(0); XCTAssertLessThan(far(seen, s.picture) / max(1, marked), 6, "slid to \(Int(w - home.translation.width)) points") }
        s.camera = home; s.settle(); let back = s.picture
        gore.sleep(); s.frame(0); let anew = s.picture, fresh = changed(anew, empty); XCTAssertGreaterThan(fresh, 300)
        XCTAssertLessThan(far(kept, anew) / max(1, marked), 6, "painted once and painted afresh")
        XCTAssertLessThan(far(back, anew) / max(1, marked), 6, "after a pan") }

    /// A pool at the foot of a kerb runs on over the step with the same shape instead of being cut off along its edge.
    func testBloodRunsOverAKerb() throws { func redness(_ ledge: Bool) throws -> Int { let s = try Street(); if ledge { s.engine.apply([.define("ledge", [GoreTests.box(0, 0, 0, 36, 36, 11, 0xC5B99F, .hardscape)]), .put(3, Instance(model: "ledge", position: SIMD3(2.6, 5, 0)))]) }
            s.settle(); let before = s.picture; s.engine.gore.add([Burst(.pool, at: SIMD3(3.0, 5.05, 0.4), force: 1.4), Burst(.spray, at: SIMD3(3.0, 5.05, 0.6), along: SIMD3(0.5, 1, 0))], at: s.time, over: 0)
            for _ in 0..<50 { s.frame(0.2) }; let after = s.picture
            return (0..<s.width * s.height).filter { let a = before[$0], b = after[$0]; func red(_ p: UInt32) -> Bool { p >> 16 & 255 > 60 && p >> 8 & 255 * 2 < p >> 16 & 255 }; return !red(a) && red(b) }.count }
        let flat = try redness(false), kerb = try redness(true); print("GORE blood over a kerb: \(flat) pixels on flat ground, \(kerb) with the ledge"); XCTAssertGreaterThan(flat, 300); XCTAssertGreaterThan(kerb, flat * 7 / 10) }

    /// Blood ends where its own ragged shape ends, never along the edge of a tile or of the quad it is painted with. Pools grow and spatters land all over the street, also well out of sight,
    /// while bodies that come and go have tiles traced anew and the camera creeps along. Then the picture is searched for straight steps in the blood.
    func testBloodHasNoStraightEdges() throws { let s = try Street(); s.settle(); let gore = s.engine.gore, home = s.camera; var seed: UInt64 = 7
        func luck(_ a: Float, _ b: Float) -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return a + (b - a) * Float(seed >> 40) / Float(1 << 24) }
        for i in 0..<420 { if i < 300, i % 5 == 0 { gore.add([Burst(.pool, at: SIMD3(luck(-11, 12), luck(-11, 12), 0.4), force: luck(0.6, 1.6)), Burst(.spray, at: SIMD3(luck(-11, 12), luck(-11, 12), 0.7), along: SIMD3(luck(-1, 1), luck(-1, 1), 0), force: luck(0.6, 1.6))], at: s.time, over: 0.03) }
            // A post that stands on the street for a moment is a reason to trace its tiles, and those of its shadow, once more.
            if i % 12 == 0 { s.engine.apply([.put(9, Instance(model: "post", position: SIMD3(luck(-6, 6), luck(4, 9), 0)))]) } else if i % 12 == 6 { s.engine.apply([.remove(9)]) }
            s.camera.translation.width = home.translation.width + CGFloat(i % 60) / 2; s.frame(1.0 / 30) }
        s.engine.apply([.remove(9)]); for _ in 0..<700 { s.frame(1.0 / 30) }
        func dump(_ p: [UInt32], _ name: String) throws { if let folder = ProcessInfo.processInfo.environment["CGC_GORE_PICTURES"] { try p.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: "\(folder)/edges-\(name).bgra")) } } }
        try dump(s.picture, "end"); var kept: [[UInt32]] = []
        for afresh in [false, true] { for stop in 0..<4 { s.camera.translation.width = home.translation.width - CGFloat(stop * 37); s.camera.translation.height = home.translation.height - CGFloat(stop * 11); s.settle(); if afresh { gore.sleep(); s.frame(0) }; let bloody = s.picture, w = s.width, h = s.height; try dump(bloody, "\(afresh ? "afresh" : "kept")-\(stop)"); if !afresh { kept.append(bloody); continue }
            // The same street without blood, to leave out every step the street has itself.
            let peace = try Street(); peace.camera = s.camera; peace.settle(); let clean = peace.picture
            func light(_ p: [UInt32], _ k: Int) -> Int { Int(p[k] >> 8 & 255) + Int(p[k] >> 16 & 255) + Int(p[k] & 255) }
            func longest(_ p: [UInt32]) -> (length: Int, place: String) { var worst = (0, "")
                func step(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> Int { let k = y * w + x, j = dx + dy * w
                    for off in -2...2 where abs(light(clean, k + off * j) - light(clean, k + off * j - j)) > 12 { return 0 }
                    let d = light(p, k) - light(p, k - j); return abs(d) > 24 ? d.signum() : 0 }
                for x in 4..<(w - 4) { var run = 0, was = 0; for y in 4..<(h - 4) { let d = step(x, y, 1, 0); run = d == 0 ? 0 : d == was ? run + 1 : 1; was = d; if run > worst.0 { worst = (run, "down column \(x) to row \(y)") } } }
                for y in 4..<(h - 4) { var run = 0, was = 0; for x in 4..<(w - 4) { let d = step(x, y, 0, 1); run = d == 0 ? 0 : d == was ? run + 1 : 1; was = d; if run > worst.0 { worst = (run, "along row \(y) to column \(x)") } } }
                return worst }
            // Blood where none was shed, or none where some was; and how much the tone is off where there is blood.
            let old = kept[stop], ghosts = (0..<w * h).filter { (light(old, $0) < light(clean, $0) - 60) != (light(bloody, $0) < light(clean, $0) - 60) }.count, there = changed(bloody, clean), off = Double(far(old, bloody)) / Double(max(1, there)), a = longest(old), b = longest(bloody)
            print("GORE stop \(stop): \(there) pixels of blood, \(ghosts) in the wrong place, tone off by \(off); longest straight step \(a.length) \(a.place), painted afresh \(b.length) \(b.place)")
            XCTAssertGreaterThan(there, 1500); XCTAssertLessThan(Double(ghosts) / Double(there), 0.02, "blood in the wrong place"); XCTAssertLessThan(off, 30, "tone, in all three channels over every pixel of blood"); XCTAssertLessThan(a.length, b.length + 3, a.place); XCTAssertLessThan(b.length, 24, b.place) } } }
}

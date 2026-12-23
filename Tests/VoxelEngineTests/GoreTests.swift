import ImageIO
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
                .define("tower", [GoreTests.box(0, 0, 0, 90, 80, 400, 0xB47B4D, .stone)]), .define("slab", [GoreTests.box(0, 0, 0, 900, 900, 6, 0xC5B99F, .hardscape)]), .put(1, slab), .put(2, Instance(model: "tower", position: SIMD3(1, 1, 0)))]) }
        @discardableResult func frame(_ dt: Double = 1.0 / 60) -> FrameReport { time += dt; let c = queue.makeCommandBuffer()!; let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); XCTAssertNil(c.error); return r }
        func settle() { for _ in 0..<600 { if !frame(0.02).refining && engine.isSettled { return }; usleep(1000) }; XCTFail("never settled") }
        var picture: [UInt32] { var p = [UInt32](repeating: 0, count: width * height); target.getBytes(&p, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0); return p } }
    private func changed(_ a: [UInt32], _ b: [UInt32]) -> Int { zip(a, b).filter { $0 != $1 }.count }
    /// How far a picture is from another in all, so half a stain counts half.
    private func far(_ a: [UInt32], _ b: [UInt32]) -> Int { zip(a, b).reduce(0) { s, p in [UInt32(0), 8, 16].reduce(s) { $0 + abs(Int(p.0 >> $1 & 255) - Int(p.1 >> $1 & 255)) } } }

    func testStructsMatchTheShader() { XCTAssertEqual(MemoryLayout<GoreThrow>.stride, 112); XCTAssertEqual(MemoryLayout<Gore.View>.stride, 64) }

    func testAQuietStreetDrawsNothing() throws { let s = try Street(); s.settle(); let before = s.picture
        s.engine.gore.add([], at: s.time, over: 0.03); XCTAssertFalse(s.frame().moving); XCTAssertFalse(s.engine.gore.isLive); XCTAssertEqual(s.engine.gore.bytes, 0); XCTAssertEqual(s.picture, before) }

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
        s.frame(fought + 101 - s.time); XCTAssertFalse(gore.isLive); XCTAssertEqual(gore.bytes, 0); XCTAssertEqual(s.picture, before); XCTAssertFalse(s.frame().moving) }

    /// Fresh stains are laid again and again by a battle that lasts; the first must not be gone before the last is over.
    func testStainsCountFromTheEndOfTheFight() throws { let s = try Street(); s.settle(); let gore = s.engine.gore; gore.add([Burst(.pool, at: SIMD3(-1, 4, 0.4))], at: s.time, over: 0); s.frame()
        s.frame(80); gore.add([Burst(.shot, at: SIMD3(-1, 4, 0.6), along: SIMD3(2, 0, 0))], at: s.time, over: 0); s.frame(); s.frame(60); XCTAssertEqual(gore.strength, 1); s.frame(45); XCTAssertFalse(gore.isLive) }

    func testRainWashesBloodAway() throws { func left(_ rain: Float) throws -> Int { let s = try Street(); s.sky.rain = rain; s.engine.apply([.sky(s.sky)]); s.settle(); s.engine.passes = [s.engine.passes[0]]; s.frame()
            s.engine.gore.add([Burst(.pool, at: SIMD3(-1, 4, 0.4)), Burst(.spray, at: SIMD3(-1, 4, 0.6), along: SIMD3(1, 0, 0))], at: s.time, over: 0); for _ in 0..<200 { s.frame(0.25) }; let stained = s.picture; s.engine.gore.sleep(); s.frame(0)
            for _ in 0..<240 { s.frame(0.25) }; XCTAssertFalse(s.engine.gore.isLive); return far(stained, s.picture) }
        let dry = try left(0), wet = try left(1); XCTAssertGreaterThan(dry, 0); XCTAssertLessThan(wet, dry * 6 / 10) }

    func testAPoolBehindTheTowerStaysHidden() throws { let s = try Street(); s.settle(); let before = s.picture; s.engine.gore.add([Burst(.pool, at: SIMD3(0.4, 0.4, 0.4), force: 0.5)], at: s.time, over: 0); for _ in 0..<30 { s.frame(0.5) }; XCTAssertEqual(changed(s.picture, before), 0) }

    /// A full fight at street zoom against the same street in peace, by turns so the Mac's other work falls on both. CGC_GORE_COST asks for it.
    func testCost() throws { guard ProcessInfo.processInfo.environment["CGC_GORE_COST"] != nil else { throw XCTSkip("a measurement") }
        let clock = try XCTUnwrap(GoreTests.shared.flatMap { PassClock($0.0) }); PassClock.shared = clock; defer { PassClock.shared = nil }
        for scale in [1.6, 2.6] as [CGFloat] { let peace = try Street(scale: scale, width: 1280, height: 800), war = try Street(scale: scale, width: 1280, height: 800); peace.settle(); war.settle(); _ = clock.take()
            func fight(_ i: Int) -> [Burst] { func p(_ k: Int) -> SIMD3<Float> { SIMD3(Float((i * 7 + k * 13) % 160) / 10 - 8, Float((i * 11 + k * 5) % 120) / 10 - 2, 0.6) }
                return (0..<4).map { Burst(.shot, at: p($0), along: SIMD3(4, 1, 0)) } + (4..<8).map { Burst(.spray, at: p($0), along: SIMD3(1, 0, 0), dark: $0 & 1 == 0) } + [Burst(.stone, at: p(8)), Burst(.casing, at: p(9), along: SIMD3(0, 1, 1)), Burst(.pool, at: p(10))] + (i % 60 == 0 ? [Burst(.blast, at: p(11), force: 2)] : []) }
            for i in 0..<900 { war.engine.gore.add(fight(i), at: war.time, over: 1.0 / 30); war.frame(1.0 / 30); if i % 100 == 0 { usleep(1000) } }; _ = clock.take(); var gpu: [[(name: String, ms: Double)]] = [[], []], cpu: [[Double]] = [[], []]
            for i in 0..<240 { peace.frame(1.0 / 30); gpu[0] += clock.take(); cpu[0].append(peace.frame(0).cpuMilliseconds); _ = clock.take(); war.engine.gore.add(fight(i), at: war.time, over: 1.0 / 30); let r = war.frame(1.0 / 30); gpu[1] += clock.take(); cpu[1].append(r.cpuMilliseconds) }
            func middle(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
            for (k, side) in ["peace", "war"].enumerated() { let names = Set(gpu[k].map(\.name)).sorted(); print("GORE COST \(scale) \(side): main thread \(String(format: "%.3f", middle(cpu[k]))) ms; GPU " + names.map { n in "\(n) \(String(format: "%.3f", middle(gpu[k].filter { $0.name == n }.map(\.ms))))" }.joined(separator: ", ")) }
            print("GORE COST \(scale) holds \(war.engine.gore.counts)") } }

    /// Only for looking: every burst on its own piece of street. CGC_GORE_OUT names a folder.
    func testSheet() throws { guard let out = ProcessInfo.processInfo.environment["CGC_GORE_OUT"] else { throw XCTSkip("for looking") }
        for (name, kinds) in [("blood", [.spray, .stump, .pool, .smear, .drip]), ("impacts", [.stone, .wood, .metal, .glass, .soil, .water]), ("fire", [.shot, .casing, .dust]), ("blast", [.blast])] as [(String, [Burst.Kind])] {
            for night in [false, true] { let s = try Street(scale: 3.4, width: 1280, height: 800); if night { s.sky.night = 1; s.engine.apply([.sky(s.sky)]) }; s.settle()
                for (i, k) in kinds.enumerated() { let f = Float(i) - Float(kinds.count - 1) / 2; for n in 0..<(k == .spray ? 3 : 1) { s.engine.gore.add([Burst(k, at: SIMD3(1.2 + f * 1.8, 5.2 - f * 1.8 + 0.01 * Float(n), k == .pool || k == .smear ? 0.3 : 0.75), along: k == .casing ? SIMD3(0.5, 0.5, 1.5) : SIMD3(1.6, -0.4, 0), normal: k.rawValue >= Burst.Kind.stone.rawValue && k.rawValue <= Burst.Kind.glass.rawValue ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1), force: k == .blast ? 3 : 1, dark: false)], at: s.time, over: 0) } }
                var t = 0.0; for at in [0.03, 0.12, 0.3, 0.8, 2.0, 12.0] { while t < at - 0.001 { let d = min(at - t, 0.1); s.frame(d); t += d }; try save(s, "\(out)/\(name)-\(night ? "night" : "day")-\(at).png") } } } }
    private func save(_ s: Street, _ path: String) throws { var p = s.picture; let c = CGContext(data: &p, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let d = try XCTUnwrap(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)); CGImageDestinationAddImage(d, c.makeImage()!, nil); XCTAssertTrue(CGImageDestinationFinalize(d)) }
}

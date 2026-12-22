import Metal
import XCTest
import simd
@testable import VoxelEngine

/// The kept picture must always equal one drawn from nothing. Every test here compares the two.
final class CoreTests: XCTestCase {
    nonisolated(unsafe) static var shared: (MTLDevice, MTLCommandQueue, MTLLibrary)?
    private func gear() throws -> (MTLDevice, MTLCommandQueue, MTLLibrary) {
        if let s = Self.shared { return s }
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw XCTSkip("no Metal device") }
        Self.shared = (d, q, try EngineRenderer.library(on: d)); return Self.shared! }

    /// A small town: ground, a tall tower that shades a podium, a row of posts and a tree.
    private func town() -> [SceneChange] {
        func b(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: Material) -> Box { Box(low: SIMD3(x, y, z), high: SIMD3(x + w, y + d, z + h), color: c, material: m) }
        var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1
        var list: [SceneChange] = [.sky(sky), .terrain(origin: SIMD2(-20, -20), cell: 1, columns: 40, heights: .init(repeating: 0, count: 1600), paint: .init(repeating: 7 << 24 | 0xB4BB95, count: 1600), water: .init(repeating: -9999, count: 1600)),
            .define("tower", [b(0, 0, 0, 90, 80, 400, 0xB47B4D, .stone), b(20, 80, 60, 30, 2, 40, 0xFFD78E, .glass)]), .define("slab", [b(0, 0, 0, 300, 300, 6, 0xC5B99F, .hardscape)]), .define("post", [b(-3, -3, 0, 6, 6, 60, 0x34363D, .metal)]),
            .define("tree", [b(-4, -4, 0, 8, 8, 60, 0x79513D, .wood), b(-30, -30, 60, 60, 60, 50, 0x4C714C, .foliage)]), .lights([Light(position: SIMD3(6, 6, 2), color: 0xFFC779, radius: 5, intensity: 1)])]
        var slab = Instance(model: "slab", position: SIMD3(-2, -2, 0)); slab.flat = true; list.append(.put(1, slab)); var tower = Instance(model: "tower", position: SIMD3(1, 1, 0)); tower.tag = 77; list.append(.put(2, tower))
        for i in 0..<6 { list.append(.put(UInt64(10 + i), Instance(model: "post", position: SIMD3(Float(i) * 1.5 - 3, 7, 0)))) }; list.append(.put(20, Instance(model: "tree", position: SIMD3(-5, 2, 0), yaw: 3))); return list }

    private final class Rig { let engine: EngineRenderer, queue: MTLCommandQueue, target: MTLTexture; var camera: Camera, time = 0.0
        init(_ g: (MTLDevice, MTLCommandQueue, MTLLibrary), _ changes: [SceneChange], scale: CGFloat) throws { engine = try EngineRenderer(device: g.0, store: XCTUnwrap(BrickPool(device: g.0, bake: nil, cache: nil, megabytes: 24)), library: g.2); queue = g.1
            let size = CGSize(width: 160, height: 140); camera = Camera(scale: scale, translation: CGSize(width: 80 - 260 * scale, height: 90 - 30 * scale), viewport: size, displayScale: 2)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 280, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared; target = g.0.makeTexture(descriptor: d)!; engine.apply(changes) }
        @discardableResult func frame(_ dt: Double = 1.0 / 60) -> FrameReport { time += dt; let c = queue.makeCommandBuffer()!, p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); return r }
        func settle(file: StaticString = #filePath, line: UInt = #line) { for _ in 0..<600 { if !frame(0.1).refining && engine.isSettled && !engine.world.bodies.contains(where: \.moving) { return }; usleep(1000) }; XCTFail("never settled: \(engine.unsettled)", file: file, line: line) }
        var picture: [UInt32] { var p = [UInt32](repeating: 0, count: 320 * 280); target.getBytes(&p, bytesPerRow: 1280, from: MTLRegionMake2D(0, 0, 320, 280), mipmapLevel: 0); return p } }

    private func assertFresh(_ r: Rig, _ g: (MTLDevice, MTLCommandQueue, MTLLibrary), _ now: [SceneChange], _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        r.settle(file: file, line: line); let fresh = try Rig(g, now, scale: r.camera.scale); fresh.camera = r.camera; fresh.engine.world.finishEdits(); fresh.settle(file: file, line: line)
        XCTAssertEqual(zip(r.picture, fresh.picture).filter { $0 != $1 }.count, 0, "\(what): pixels differ from a fresh redraw", file: file, line: line) }

    func testMovingPanningAndRemovingEqualAFreshRedraw() throws { let g = try gear()
        for scale in [0.6, 2.55] as [CGFloat] { let r = try Rig(g, town(), scale: scale); r.settle(); let before = r.picture; XCTAssertGreaterThan(Set(before).count, 8, "the town is on screen")
            for i in 0..<6 { r.engine.apply([.move(UInt64(10 + i), to: SIMD3(Float(i) * 1.5 - 2, 5.5, 0), yaw: 4, duration: 0.2)]) }; for _ in 0..<20 { r.frame() }
            r.engine.apply([.remove(20)]); for _ in 0..<12 { r.camera.translation.width -= 3; r.camera.translation.height += 2; r.frame() }
            var now = town().filter { if case .put(20, _) = $0 { return false }; return true }; for i in 0..<6 { now.append(.put(UInt64(10 + i), Instance(model: "post", position: SIMD3(Float(i) * 1.5 - 2, 5.5, 0), yaw: 4))) }
            try assertFresh(r, g, now, "move, remove and pan at \(scale)"); XCTAssertNotEqual(r.picture, before) } }

    func testDamageChangesPictureAndSolidityTogether() throws { let g = try gear(), r = try Rig(g, town(), scale: 2.55); r.settle(); let before = r.picture, hole = SIMD3<Float>(3.4, 3.1, 4)
        XCTAssertTrue(r.engine.query.isSolid(hole)); let blow = SceneChange.edit(2, .sphere(center: hole, radius: 0.6, char: false)); r.engine.apply([blow]); r.engine.world.finishEdits(); r.settle()
        XCTAssertFalse(r.engine.query.isSolid(hole)); XCTAssertTrue(r.engine.query.isSolid(hole - SIMD3(0, 0, 0.7))); XCTAssertNotEqual(r.picture, before); try assertFresh(r, g, town() + [blow], "damage") }

    func testZoomLeavesNoTrace() throws { let g = try gear(), r = try Rig(g, town(), scale: 0.6); r.settle(); let home = r.camera
        for i in 1...12 { r.camera.scale = home.scale * pow(1.12, CGFloat(i)); r.frame() }; try assertFresh(r, g, town(), "zoom") }

    /// A caster far taller than its neighbours must be found from every point of its shadow, not only near its foot.
    func testTallTowersShadeDistantGround() throws { let g = try gear(), r = try Rig(g, town(), scale: 0.6); r.settle(); let rays = r.engine.keptRays(), v = View(r.camera)
        for reach in [2, 5, 7] as [Float] { let y = 2.1 + 0.7 * reach, p = SIMD3<Float>(2.2 - 0.6 * reach, y, y < -2 + 300 / 36 ? 6 / 36 : 0), at = Extent(low: p * texels, high: p * texels).projected.low, q = SIMD2<Int>(((at - View.base) / v.sample).rounded(.down)), ray = rays(q.x, q.y)
            XCTAssertEqual(ray.s * RISE, p.z * texels, accuracy: 3, "the point \(reach) units down the shadow is hidden"); XCTAssertEqual(ray.info >> 31, 0, "ground \(reach) units down the shadow is lit") } }
    private let RISE: Float = 2 * 3.4 / 5.5

    func testPickAnswersWithWhatThePixelShows() throws { let g = try gear(), r = try Rig(g, town(), scale: 2.55), top = Extent(low: SIMD3(80, 80, 400), high: SIMD3(80, 80, 400)).projected.low
        r.camera.translation = CGSize(width: 80 - CGFloat(top.x) * 2.55, height: 50 - CGFloat(top.y) * 2.55); r.settle()
        let point = CGPoint(x: CGFloat(top.x) * r.camera.scale + r.camera.translation.width, y: CGFloat(top.y) * r.camera.scale + r.camera.translation.height)
        XCTAssertEqual(r.engine.query.pick(point, camera: r.camera)?.tag, 77); XCTAssertEqual(r.engine.query.support(SIMD3(-1, -1, 3)).instance, 1) }

    func testNothingChangedDrawsNothingNew() throws { let g = try gear(), r = try Rig(g, town(), scale: 0.6); r.settle(); let p = r.picture, f = r.frame(); XCTAssertEqual(f.tracedPixels, 0); XCTAssertFalse(f.refining); XCTAssertEqual(r.picture, p) }

    /// Road paint must land where the app projected it, on terrain only.
    func testGroundInkLandsWhereItWasProjected() throws { let g = try gear(), r = try Rig(g, town(), scale: 2.55); r.settle(); let before = r.picture, side = 8, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false); d.usage = .shaderRead; let t = g.0.makeTexture(descriptor: d)!, red = [UInt32](repeating: 0xFFFF0000, count: side * side); t.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: red, bytesPerRow: side * 4)
        let spot = Extent(low: SIMD3(2, -4, 0) * texels, high: SIMD3(2, -4, 0) * texels).projected.low; r.engine.ground = GroundInk(texture: t, origin: CGPoint(x: CGFloat(spot.x) - 2, y: CGFloat(spot.y) - 2), texelsPerUnit: 2); r.settle(); let after = r.picture
        let changed = before.indices.filter { before[$0] != after[$0] }; XCTAssertFalse(changed.isEmpty, "the ink is on screen"); let k = r.camera.scale * 2, x = CGFloat(spot.x) * k + r.camera.translation.width * 2, y = CGFloat(spot.y) * k + r.camera.translation.height * 2
        for i in changed { XCTAssertEqual(CGFloat(i % 320), x, accuracy: 2 * k + 3); XCTAssertEqual(CGFloat(i / 320), y, accuracy: 2 * k + 3) } }

    /// Bodies that walk off while lists naming them are being built must not leave themselves behind in the kept picture.
    func testStoppingAndStartingLeavesNoTrace() throws { let g = try gear(), r = try Rig(g, town(), scale: 2.55); r.settle(); var at = (0..<6).map { SIMD3<Float>(Float($0) * 1.5 - 3, 7, 0) }
        for step in 0..<60 { for i in 0..<6 where (step + i * 3) % 10 < 4 { at[i].y -= 0.05; r.engine.apply([.move(UInt64(10 + i), to: at[i], yaw: 0, duration: 0.05)]) }; r.frame(0.1); r.frame(0.05) }
        let now = town() + at.enumerated().map { .put(UInt64(10 + $0), Instance(model: "post", position: $1)) }; try assertFresh(r, g, now, "stop and go") }

    /// A picture is final while people walk through it; only waiting tiles, levels or damage make it unfinished.
    func testWalkingIsMovingButNotRefining() throws { let g = try gear(), r = try Rig(g, town(), scale: 2.55); r.settle(); r.engine.apply([.move(12, to: SIMD3(1, 5, 0), yaw: 0, duration: 4)]); for _ in 0..<10 { r.frame(0.1) }
        let f = r.frame(0.1); XCTAssertTrue(f.moving); XCTAssertFalse(f.refining) }

    /// Ink that names its changed area must look the same as ink set as a whole, however many updates arrive between two frames.
    func testChangedInkEqualsWholeInk() throws { let g = try gear(), side = 32, spot = Extent(low: SIMD3(2, -4, 0) * texels, high: SIMD3(2, -4, 0) * texels).projected.low, origin = CGPoint(x: CGFloat(spot.x) - 8, y: CGFloat(spot.y) - 8)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false); d.usage = .shaderRead; let t = try XCTUnwrap(g.0.makeTexture(descriptor: d))
        func fill(_ x: Int, _ y: Int, _ n: Int, _ c: UInt32) { t.replace(region: MTLRegionMake2D(x, y, n, n), mipmapLevel: 0, withBytes: [UInt32](repeating: c, count: n * n), bytesPerRow: n * 4) }
        fill(0, 0, side, 0); let r = try Rig(g, town(), scale: 2.55); r.engine.ground = GroundInk(texture: t, origin: origin, texelsPerUnit: 2); r.settle(); let blank = r.picture
        for (x, c) in [(6, 0xFF2040C0 as UInt32), (18, 0xFF40C020)] { fill(x, 12, 8, c); r.engine.ground = GroundInk(texture: t, origin: origin, texelsPerUnit: 2, changed: CGRect(x: origin.x + CGFloat(x) / 2, y: origin.y + 6, width: 4, height: 4)) }
        r.settle(); let part = r.picture; XCTAssertNotEqual(part, blank); r.engine.ground = GroundInk(texture: t, origin: origin, texelsPerUnit: 2); r.settle(); XCTAssertEqual(zip(part, r.picture).filter { $0 != $1 }.count, 0) }

    /// The day drifts on every step. Drifts nobody can see cost nothing, and they must not add up to a picture that is behind.
    func testSlowSkyIsFollowedInVisibleSteps() throws { let g = try gear(), r = try Rig(g, town(), scale: 0.6); r.settle(); var sky = r.engine.world.sky; let before = r.engine.tally.lit
        sky.ambient += 1e-4; sky.shadow *= 1.0001; r.engine.apply([.sky(sky)]); let f = r.frame(); XCTAssertEqual(r.engine.tally.lit, before); XCTAssertFalse(f.refining)
        for _ in 0..<400 { sky.ambient -= 5e-4; sky.shadow *= 1.001; r.engine.apply([.sky(sky)]) }; r.settle(); let fresh = try Rig(g, town().map { if case .sky = $0 { return .sky(sky) }; return $0 }, scale: 0.6); fresh.settle()
        XCTAssertLessThanOrEqual(abs(r.engine.world.drawn.ambient - sky.ambient), 1 / 256); XCTAssertLessThanOrEqual(simd_reduce_max(simd_abs(r.engine.world.drawn.shadow - sky.shadow)), 0.004)
        func light(_ p: [UInt32]) -> Double { Double(p.reduce(0) { $0 + Int($1 & 255) + Int($1 >> 8 & 255) + Int($1 >> 16 & 255) }) / Double(p.count * 3) }; XCTAssertEqual(light(r.picture), light(fresh.picture), accuracy: 1) }

    /// The popover may close and open again while lists are being built.
    func testSleepingDuringAListBuildWakesToTheSamePicture() throws { let g = try gear(), r = try Rig(g, town(), scale: 0.6); r.settle(); let p = r.picture
        for _ in 0..<5 { r.camera.translation.width += 90; r.frame(); r.engine.sleep(); r.camera.translation.width -= 90; r.frame() }; r.settle(); XCTAssertEqual(zip(p, r.picture).filter { $0 != $1 }.count, 0) }

    /// What stands by the water must not leave its reflection behind when it goes.
    func testReflectionsFollowWhatStandsByTheWater() throws { let g = try gear(); func bay(_ x: Float) -> [SceneChange] { town().map { c in if case .terrain = c { return .terrain(origin: SIMD2(-20, -20), cell: 1, columns: 40, heights: .init(repeating: -1, count: 1600), paint: .init(repeating: 7 << 24 | 0xB4BB95, count: 1600), water: .init(repeating: -0.2, count: 1600)) }
            if case .put(2, var i) = c { i.position.x = x; return .put(2, i) }; return c }.filter { if case .put(1, _) = $0 { return false }; return true } }
        for scale in [0.6, 2.55] as [CGFloat] { let r = try Rig(g, bay(1), scale: scale); r.settle(); let before = r.picture; r.engine.apply([.put(2, { var i = Instance(model: "tower", position: SIMD3(-3, 1, 0)); i.tag = 77; return i }())]); r.settle(); XCTAssertNotEqual(r.picture, before)
            let fresh = try Rig(g, bay(-3), scale: scale); fresh.settle(); let moment = max(r.time, fresh.time) + 1; for x in [r, fresh] { x.time = moment; x.frame(0) } // ripples follow the clock
            XCTAssertEqual(zip(r.picture, fresh.picture).filter { $0 != $1 }.count, 0, "at \(scale)") } }

    func testSwiftAndMetalAgreeOnLayout() throws { let g = try gear(), source = try ShaderSource.world() + "\nkernel void sizes(device uint* o [[buffer(0)]]) { o[0] = sizeof(Ray); o[1] = sizeof(Frame); o[2] = sizeof(Slot); o[3] = sizeof(Model); o[4] = sizeof(Brick); o[5] = sizeof(Lamp); o[6] = sizeof(Scene); o[7] = sizeof(SkyTable); }"
        let p = try g.0.makeComputePipelineState(function: XCTUnwrap(g.0.makeLibrary(source: source, options: nil).makeFunction(name: "sizes"))), out = g.0.makeBuffer(length: 32)!, c = g.1.makeCommandBuffer()!, e = c.makeComputeCommandEncoder()!; e.setComputePipelineState(p); e.setBuffer(out, offset: 0, index: 0); e.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)); e.endEncoding(); c.commit(); c.waitUntilCompleted()
        let s = out.contents().assumingMemoryBound(to: UInt32.self); XCTAssertEqual((0..<8).map { Int(s[$0]) }, [MemoryLayout<Ray>.stride, MemoryLayout<FrameConstants>.stride, MemoryLayout<Slot>.stride, MemoryLayout<ModelRecord>.stride, 136, MemoryLayout<Lamp>.stride, MemoryLayout<SceneTable>.stride, SkyTable(Sky()).values.count * 16]) }
}

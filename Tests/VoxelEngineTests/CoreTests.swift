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

    private final class Rig { let engine: EngineRenderer, queue: MTLCommandQueue; var target: MTLTexture, camera: Camera, time = 0.0, budget = 100.0
        init(_ g: (MTLDevice, MTLCommandQueue, MTLLibrary), _ changes: [SceneChange], scale: CGFloat, size: CGSize = CGSize(width: 160, height: 140)) throws { engine = try EngineRenderer(device: g.0, store: XCTUnwrap(BrickPool(device: g.0, bake: nil, cache: nil, megabytes: 24)), library: g.2); queue = g.1
            camera = Camera(scale: scale, translation: CGSize(width: size.width / 2 - 260 * scale, height: size.height / 2 + 20 - 30 * scale), viewport: size, displayScale: 2)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width) * 2, height: Int(size.height) * 2, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared; target = g.0.makeTexture(descriptor: d)!; engine.apply(changes) }
        @discardableResult func frame(_ dt: Double = 1.0 / 60) -> FrameReport { time += dt; let c = queue.makeCommandBuffer()!, p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            let r = engine.render(into: target, camera: camera, time: time, budget: budget, commands: c); c.commit(); c.waitUntilCompleted(); return r }
        func settle(file: StaticString = #filePath, line: UInt = #line) { for _ in 0..<600 { if !frame(0.1).refining && engine.isSettled && !engine.world.bodies.contains(where: \.moving) { return }; usleep(1000) }; XCTFail("never settled: \(engine.unsettled)", file: file, line: line) }
        var picture: [UInt32] { var p = [UInt32](repeating: 0, count: target.width * target.height); target.getBytes(&p, bytesPerRow: target.width * 4, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0); return p } }

    private func assertFresh(_ r: Rig, _ g: (MTLDevice, MTLCommandQueue, MTLLibrary), _ now: [SceneChange], _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        r.settle(file: file, line: line); let fresh = try Rig(g, now, scale: r.camera.scale, size: r.camera.viewport); fresh.camera = r.camera; fresh.engine.world.finishEdits(); fresh.settle(file: file, line: line)
        XCTAssertEqual(zip(r.picture, fresh.picture).filter { $0 != $1 }.count, 0, "\(what): pixels differ from a fresh redraw", file: file, line: line) }

    /// The host city is snowed in. The valley has its own weather: only the frosted meadow should turn white.
    func testValleyKeepsItsOwnSnowAtEveryZoom() throws {
        let g = try gear(), n = 128 * 128
        var sky = Sky(); sky.snow = 1; sky.season.y = 1
        let heights = [Float](repeating: 0, count: n), water = [Float](repeating: -9999, count: n)
        let paint = [UInt32](repeating: 0x7DBB58, count: n)
        for frost in [0, 15] {
            var grass = GroundSkin(.turf, accent: 0x9CD064, second: 0xFFF0F4); grass[.frost] = frost
            let r = try Rig(g, [.sky(sky), .terrain(origin: [-32, -32], cell: 0.5, columns: 128, heights: heights, paint: paint, water: water),
                .patch(low: .zero, size: [128, 128], heights: heights, paint: paint, water: water, skin: .init(repeating: grass, count: n))], scale: 1)
            var means = [SIMD3<Float>]()
            for scale: CGFloat in [0.5, 1, 2, 4, 8, 16] {
                r.camera.scale = scale; r.camera.translation = CGSize(width: 80 - 250 * scale, height: 70 - 30 * scale)
                r.settle()
                let pixels = r.picture, radius = Int(8 * scale)
                var sum = SIMD3<Float>.zero
                for y in (140 - radius)..<(140 + radius) { for x in (160 - radius)..<(160 + radius) {
                    let c = pixels[y * r.target.width + x]
                    sum += SIMD3(Float(c >> 16 & 255), Float(c >> 8 & 255), Float(c & 255))
                } }
                let mean = sum / Float(4 * radius * radius)
                if frost == 0 { XCTAssertGreaterThan(mean.y - mean.z, 45, "Grass at \(scale): \(mean)") }
                else { XCTAssertGreaterThan(mean.z, 160, "Snow at \(scale): \(mean)") }
                means.append(mean)
            }
            for mean in means { XCTAssertLessThan(simd_reduce_max(simd_abs(mean - means[0])), 18, "\(means)") }
        }
    }
    func testMovingPanningAndRemovingEqualAFreshRedraw() throws { let g = try gear()
        for scale in [0.6, 2.55] as [CGFloat] { let r = try Rig(g, town(), scale: scale); r.settle(); let before = r.picture; XCTAssertGreaterThan(Set(before).count, 8, "the town is on screen")
            for i in 0..<6 { r.engine.apply([.move(UInt64(10 + i), to: SIMD3(Float(i) * 1.5 - 2, 5.5, 0), yaw: 4, duration: 0.2)]) }; for _ in 0..<20 { r.frame() }
            r.engine.apply([.remove(20)]); for _ in 0..<12 { r.camera.translation.width -= 3; r.camera.translation.height += 2; r.frame() }
            var now = town().filter { if case .put(20, _) = $0 { return false }; return true }; for i in 0..<6 { now.append(.put(UInt64(10 + i), Instance(model: "post", position: SIMD3(Float(i) * 1.5 - 2, 5.5, 0), yaw: 4))) }
            try assertFresh(r, g, now, "move, remove and pan at \(scale)"); XCTAssertNotEqual(r.picture, before) } }

    /// Chores spread over many frames end in the same picture, and no frame on the way misses a body that stands still.
    func testChoresSpreadOverFramesLeaveNoHoleAndNoTrace() throws { let g = try gear()
        func post(_ i: Int, _ off: Float) -> Instance { Instance(model: "post", position: SIMD3(Float(i % 30) * 0.7 - 10 + off, Float(i / 30) * 0.7 - 10, 0)) }
        let posts = (0..<900).map { SceneChange.put(UInt64(1000 + $0), post($0, 0)) }
        // As few tiles a frame as it ever draws, so that whatever may wait does wait. Few bodies change place at a time, or as many as ever do.
        for (scale, chore) in [(0.6, 0), (2.55, 0), (0.6, 50), (2.55, 50)] as [(CGFloat, Double)] { let r = try Rig(g, town() + posts, scale: scale, size: CGSize(width: 480, height: 400)); r.settle(); let before = r.picture; r.engine.blocks = false; r.engine.chore = chore; r.budget = 0
            var spread = 0, worst = 0
            func unlike(_ a: [UInt32], _ b: [UInt32]) -> Int { zip(a, b).filter { p, q in (0..<3).contains { abs(Int(p >> ($0 * 8) & 255) - Int(q >> ($0 * 8) & 255)) > 48 } }.count }
            func step() { r.frame(0.1); if r.engine.world.due > 0 || r.engine.unsettled.contains("unmarked 0") == false { spread += 1 } }
            // A hair's breadth: they all leave the kept picture and join it again, and it must look the same all along.
            r.engine.apply((0..<900).map { .move(UInt64(1000 + $0), to: post($0, 0.0005).position, yaw: 0, duration: 0.05) })
            var frames = 0; repeat { step(); worst = max(worst, unlike(before, r.picture)); frames += 1; usleep(500) } while frames < 2000 && (frames < 5 || !r.engine.isSettled || r.engine.world.bodies.contains(where: \.moving))
            print("spread at \(scale), share \(chore): \(spread) of \(frames) frames had work left, at most \(worst) pixels unlike the still picture"); if chore == 0 { XCTAssertGreaterThan(spread, 5) }; XCTAssertLessThan(worst, 450)
            // Then real changes, on the way while the view pans.
            r.engine.apply((0..<300).map { .move(UInt64(1000 + $0), to: post($0, 0.3).position, yaw: 0, duration: 0) } + (300..<600).map { .remove(UInt64(1000 + $0)) }); for _ in 0..<12 { r.camera.translation.width -= 3; r.camera.translation.height += 2; step() }
            let now = town() + (0..<300).map { .put(UInt64(1000 + $0), post($0, 0.3)) } + (600..<900).map { .put(UInt64(1000 + $0), post($0, 0.0005)) }
            try assertFresh(r, g, now, "spread chores at \(scale)") } }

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

    // MARK: The crowd

    /// One person of 40 texels, coat and trousers in the key colours, on the town's slab.
    private func crowded(_ g: (MTLDevice, MTLCommandQueue, MTLLibrary), scale: CGFloat) throws -> Rig {
        let man = [Box(low: SIMD3(-4, -3, 0), high: SIMD3(4, 3, 18), color: CrowdCostume.trousers, material: .matte), Box(low: SIMD3(-5, -4, 18), high: SIMD3(5, 4, 40), color: CrowdCostume.coat, material: .matte)]
        let r = try Rig(g, town() + [.define("man", man)], scale: scale); r.engine.costumes = [CrowdCostume(kind: 1, posture: 0, frames: [["man"]], cloth: [SIMD2(0xD02020, 0x2020D0)])]; r.settle(); r.time = 100; return r }
    private func stand(_ r: Rig, _ x: Float, _ y: Float, generation: UInt8 = 1, duration: Double = 0, file: StaticString = #filePath, line: UInt = #line) {
        let body = CrowdBody(x: Int16(x * 64), y: Int16(y * 64), z: 11, kind: 1, generation: generation)
        XCTAssertTrue(r.engine.crowd.step(capacity: 4, at: r.time, duration: duration) { $0[0] = body; return 1 }, "no buffer was free", file: file, line: line) }
    /// Draw until every pose on screen is traced.
    private func finish(_ r: Rig, file: StaticString = #filePath, line: UInt = #line) { for _ in 0..<300 { if !r.frame(0).moving { return }; usleep(1000) }; XCTFail("the crowd never came to rest", file: file, line: line) }

    func testRemovedPartsLeaveNeitherPictureNorShadow() throws {
        let r = try crowded(gear(), scale: 2.55)
        var sky = r.engine.world.sky; sky.contactShadows = true
        r.engine.apply([.sky(sky)]); r.settle()
        let empty = r.picture
        stand(r, 4.5, 0.5); finish(r)
        XCTAssertTrue(r.picture != empty)
        var row = CrowdBody(x: 288, y: 32, z: 11, kind: 1, generation: 1)
        row.flags = 32 | 8 | 16 // above the belt and both legs
        XCTAssertTrue(r.engine.crowd.step(capacity: 4, at: r.time, duration: 0) { $0[0] = row; return 1 })
        finish(r)
        XCTAssertEqual(zip(r.picture, empty).filter { $0 != $1 }.count, 0)
    }

    /// A body shows on open ground, near its feet and nowhere else, and not at all behind a tower. Neither traces a tile.
    func testCrowdShowsOnOpenGroundAndHidesBehindATower() throws { let g = try gear()
        for scale in [0.3, 0.6, 2.55] as [CGFloat] { let r = try crowded(g, scale: scale), empty = r.picture, traced = r.engine.tally.traced
            stand(r, 4.5, 0.5); finish(r); let k = scale * 2, foot = Extent(low: SIMD3(4.5, 0.5, 11 / 64) * texels, high: SIMD3(4.5, 0.5, 11 / 64) * texels).projected.low, x = CGFloat(foot.x) * k + r.camera.translation.width * 2, y = CGFloat(foot.y) * k + r.camera.translation.height * 2
            let shown = r.picture, seen = shown.indices.filter { shown[$0] != empty[$0] }; XCTAssertFalse(seen.isEmpty, "nobody on open ground at \(scale)")
            let red = seen.filter { let c = shown[$0], (cr, cg) = (Int(c >> 16 & 255), Int(c >> 8 & 255)); return cr > cg * 2 }; XCTAssertFalse(red.isEmpty, "no red coat at \(scale)")
            for i in seen { XCTAssertEqual(CGFloat(i % 320), x, accuracy: 9 * k + 3); XCTAssertEqual(CGFloat(i / 320), y - 2 * k, accuracy: 7 * k + 3) }
            stand(r, 0.5, 0.5); finish(r); XCTAssertEqual(zip(r.picture, empty).filter { $0 != $1 }.count, 0, "drawn through the tower at \(scale)")
            XCTAssertEqual(r.engine.tally.traced, traced, "the crowd traced tiles at \(scale)") } }

    /// Halfway between two steps a body stands in the middle. A row that changed hands does not travel from its previous owner.
    func testCrowdBlendsOnlyWithinOneGeneration() throws { let g = try gear(), scale: CGFloat = 2.55
        func still(_ y: Float) throws -> [UInt32] { let r = try crowded(g, scale: scale); stand(r, 4.5, y); finish(r); return r.picture }
        let middle = try still(-0.5), end = try still(-1.5); XCTAssertNotEqual(middle, end)
        for (next, wanted, what) in [(1 as UInt8, middle, "the same body stands halfway"), (2, end, "a new body is where it is")] { let r = try crowded(g, scale: scale); stand(r, 4.5, 0.5); finish(r)
            stand(r, 4.5, -1.5, generation: next, duration: 1); r.frame(0.5); XCTAssertEqual(zip(r.picture, wanted).filter { $0 != $1 }.count, 0, what) } }

    /// Somebody with a face, 24 texels tall like the city's people.
    private static let neighbour = [Box(low: SIMD3(-2, -3, 0), high: SIMD3(2, -1, 9), color: CrowdCostume.trousers, material: .matte), Box(low: SIMD3(-2, 1, 0), high: SIMD3(2, 3, 9), color: CrowdCostume.trousers, material: .matte),
        Box(low: SIMD3(-2, -3, 9), high: SIMD3(2, 3, 17), color: CrowdCostume.coat, material: .matte), Box(low: SIMD3(-3, -3, 17), high: SIMD3(3, 3, 23), color: 0xFFCE9B, material: .matte)]
    private func meet(_ g: (MTLDevice, MTLCommandQueue, MTLLibrary), scale: CGFloat, close: Bool) throws -> (seen: Set<Int>, picture: [UInt32], figures: Int) {
        let r = try Rig(g, town() + [.define("neighbour", Self.neighbour)], scale: scale); var c = CrowdCostume(kind: 1, posture: 0, frames: [["neighbour"]], cloth: [SIMD2(0xD02020, 0x2020D0)])
        c.joints["neighbour"] = SIMD3(9, 17, 0); if close { c.close["neighbour"] = .init(coarse: Self.neighbour) }
        let foot = Extent(low: SIMD3(4.5, 0.5, 11 / 64) * texels, high: SIMD3(4.5, 0.5, 11 / 64) * texels).projected.low; r.camera.translation = CGSize(width: 80 - CGFloat(foot.x) * scale, height: 70 - CGFloat(foot.y) * scale)
        r.engine.costumes = [c]; r.settle(); r.time = 100; r.frame(0); let empty = r.picture; stand(r, 4.5, 0.5); finish(r)
        return (Set(r.picture.indices.filter { r.picture[$0] != empty[$0] }), r.picture, r.engine.closeFigures) }
    /// Below the switch nothing is made and no pixel differs. Just above it the finer figure covers what the coarse one did, and shows more.
    func testTheFinerFigureTakesOverWithoutAJump() throws { let g = try gear()
        for scale in [0.6, 2.55, 4.4] as [CGFloat] { let plain = try meet(g, scale: scale, close: false), fine = try meet(g, scale: scale, close: true); XCTAssertFalse(plain.seen.isEmpty); XCTAssertEqual(fine.figures, 0, "made at \(scale)")
            XCTAssertEqual(zip(plain.picture, fine.picture).filter { $0 != $1 }.count, 0, "changed at \(scale)") }
        for scale in [4.6, 14] as [CGFloat] { let plain = try meet(g, scale: scale, close: false), fine = try meet(g, scale: scale, close: true); XCTAssertEqual(fine.figures, 1); XCTAssertNotEqual(plain.picture, fine.picture, "no finer figure at \(scale)")
            let share = Double(plain.seen.symmetricDifference(fine.seen).count) / Double(max(1, plain.seen.count)); print("outline at \(scale): \(share * 100)% of \(plain.seen.count) pixels differ"); XCTAssertLessThanOrEqual(share, 0.05, "outline at \(scale)") } }

    /// The crowd is actually drawn: a person changes pixels at street and close zooms, coarse and finer alike.
    func testFiguresChangePixelsAtStreetAndCloseZooms() throws { let g = try gear()
        for scale in [2.6, 5, 14] as [CGFloat] { let plain = try meet(g, scale: scale, close: false); XCTAssertFalse(plain.seen.isEmpty, "no pixels of the person at \(scale)")
            if scale > 4.5 { let fine = try meet(g, scale: scale, close: true); XCTAssertEqual(fine.figures, 1, "no finer figure at \(scale)"); XCTAssertFalse(fine.seen.isEmpty, "no pixels of the finer person at \(scale)")
                XCTAssertGreaterThan(fine.seen.symmetricDifference(plain.seen).count, 0, "the finer person drew nothing new at \(scale)") } } }

    /// Where many coats are worn, each is muted from afar and exactly itself from 1.8 up. A kind with one suit keeps it at every zoom.
    func testManyCoatsAreQuietFromAfarOnly() throws { let g = try gear(), coat = SIMD2<UInt32>(0xD02020, 0x2020D0)
        func worn(_ cloth: [SIMD2<UInt32>], _ scale: CGFloat) throws -> (picture: [UInt32], colour: Int) { let r = try crowded(g, scale: scale); r.engine.costumes[0].cloth = cloth; r.frame(0); let empty = r.picture; stand(r, 4.5, 0.5); finish(r)
            let seen = r.picture.indices.filter { r.picture[$0] != empty[$0] }; XCTAssertFalse(seen.isEmpty, "nobody at \(scale)")
            // The loudest pixel: an average would count the shadow on the ground as well, which stays as it is.
            return (r.picture, seen.map { let c = r.picture[$0], v = [Int(c & 255), Int(c >> 8 & 255), Int(c >> 16 & 255)]; return v.max()! - v.min()! }.max() ?? 0) }
        for (scale, most) in [(0.3, 0.7), (0.6, 0.7), (1.2, 0.85)] as [(CGFloat, Double)] { let one = try worn([coat], scale), many = try worn([coat, coat], scale); XCTAssertLessThan(Double(many.colour), Double(one.colour) * most, "still loud at \(scale)") }
        for scale in [1.8, 2.6, 4.2] as [CGFloat] { let one = try worn([coat], scale), many = try worn([coat, coat], scale); XCTAssertEqual(zip(one.picture, many.picture).filter { $0 != $1 }.count, 0, "changed at \(scale)") } }

    /// A measurement, not a check: 40 different bodies at the closest zoom, coarse and with the finer ones traced to sheets, alternating in one run. Set CGC_FINE_COST to run it.
    func testCostOfFortyFinerFigures() throws { guard ProcessInfo.processInfo.environment["CGC_FINE_COST"] != nil else { throw XCTSkip("a measurement; set CGC_FINE_COST") }; let g = try gear(), scale: CGFloat = 14, wide = 1800, tall = 1200
        func make(_ close: Bool, flags: UInt16 = 0) throws -> (rig: Rig, peakGPU: Double, peakCPU: Double, metal: Int, store: Int) { let ids = (0..<40).map { "person\($0)" }, joints = SIMD3<Float>(9, 17, 0)
            var recipes: [FineFigure.Recipe] = [], changes = town()
            for k in 0..<40 { var r = FineFigure.Recipe(coarse: Self.neighbour); if k % 2 == 1 { r.wreck = { boxes, size in Mangle.sick(boxes, joints: joints, sway: 0, look: k / 2 % 8, scale: size) } }
                let coarse: [Box] = r.wreck?(r.coarse, 1) ?? r.coarse; changes.append(.define(ids[k], coarse)); recipes.append(r) }
            let r = try Rig(g, changes, scale: scale)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: wide, height: tall, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private; r.target = try XCTUnwrap(g.0.makeTexture(descriptor: d))
            let middle = Extent(low: SIMD3(6, -4, 0) * texels, high: SIMD3(6, -4, 0) * texels).projected.low; r.camera = Camera(scale: scale, translation: CGSize(width: 450 - CGFloat(middle.x) * scale, height: 300 - CGFloat(middle.y) * scale), viewport: CGSize(width: 900, height: 600), displayScale: 2)
            r.engine.costumes = [CrowdCostume(kind: 1, posture: 0, frames: ids.map { [$0] }, cloth: [SIMD2(0xD02020, 0x2020D0)])]; r.engine.costumes[0].joints = Dictionary(uniqueKeysWithValues: ids.map { ($0, joints) })
            if close { r.engine.costumes[0].close = Dictionary(uniqueKeysWithValues: zip(ids, recipes)) }; r.settle(); let metal0 = r.engine.residentBytes, store0 = r.engine.store.residentBytes; r.time = 100
            let people: [CrowdBody] = (0..<40).map { i in let x: Int = 192 + i % 8 * 58, y: Int = -384 + i / 8 * 58; return CrowdBody(x: Int16(x), y: Int16(y), z: 11, kind: 1, look: UInt16(i) << 8, generation: 1, flags: flags) }
            XCTAssertTrue(r.engine.crowd.step(capacity: 40, at: r.time, duration: 0) { rows in for i in 0..<40 { rows[i] = people[i] }; return 40 })
            var peakGPU = 0.0, peakCPU = 0.0; for _ in 0..<2400 { let f = r.frame(0); peakGPU = max(peakGPU, f.gpuMilliseconds); peakCPU = max(peakCPU, f.cpuMilliseconds); if !f.moving && (!close || (!f.dressing && r.engine.closeFigures == 40)) { break }; usleep(1000) }
            r.frame(0); r.frame(0)
            return (r, peakGPU, peakCPU, r.engine.residentBytes - metal0, r.engine.store.residentBytes - store0) }
        func median(_ a: [Double]) -> Double { let s = a.sorted(); return s[s.count / 2] }
        let coarse = try make(false), fine = try make(true); XCTAssertEqual(coarse.rig.engine.closeFigures, 0); XCTAssertEqual(fine.rig.engine.closeFigures, 40)
        print(String(format: "cost while they appear: coarse %.1f ms gpu / %.1f ms cpu, finer %.1f ms gpu / %.1f ms cpu; metal %.1f vs %.1f MB (+%.1f), store %.1f vs %.1f MB", coarse.peakGPU, coarse.peakCPU, fine.peakGPU, fine.peakCPU, Double(coarse.metal) / 1_048_576, Double(fine.metal) / 1_048_576, Double(fine.metal - coarse.metal) / 1_048_576, Double(coarse.store) / 1_048_576, Double(fine.store) / 1_048_576))
        // With an arm lost a body is cut out of the finer model ray by ray instead of read from its sheet: that is what drawing them directly costs.
        let direct = try make(true, flags: 2); XCTAssertEqual(direct.rig.engine.closeFigures, 40)
        let rigs: [(name: String, rig: Rig)] = [("coarse", coarse.rig), ("finer", fine.rig), ("finer drawn directly", direct.rig)]; var best = [SIMD2<Double>](repeating: SIMD2(repeating: .infinity), count: 3)
        for round in 1...8 { var gpu = [[Double]](repeating: [], count: 3), cpu = gpu
            // Each goes first a third of the time: the graphics card clocks up during the first pictures of a round.
            for n in 0..<60 { for k in 0..<3 { let i = (n + k) % 3, f = rigs[i].rig.frame(0); gpu[i].append(f.gpuMilliseconds); cpu[i].append(f.cpuMilliseconds) } }
            var load = [0.0, 0, 0]; getloadavg(&load, 3); var line = "cost \(round):"
            for i in 0..<3 { let m = SIMD2(median(gpu[i]), median(cpu[i])); best[i] = simd_min(best[i], m); line += " " + rigs[i].name + String(format: " %.3f gpu / %.3f cpu ms;", m.x, m.y) }
            print(line + String(format: " load %.0f", load[0])) }
        for i in 0..<3 { print("cost best of 8: " + rigs[i].name + String(format: " %.3f gpu / %.3f cpu ms, extra %+.3f gpu / %+.3f cpu ms", best[i].x, best[i].y, best[i].x - best[0].x, best[i].y - best[0].y)) } }
}

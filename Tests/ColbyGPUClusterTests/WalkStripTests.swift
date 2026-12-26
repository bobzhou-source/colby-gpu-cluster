import Metal
import XCTest
import simd
@testable import ColbyGPUCluster
@testable import VoxelEngine
@testable import WorldSim

/// People as the city draws them, moved by their own feet.
@MainActor final class WalkStripTests: XCTestCase {
    private struct Walker { var kind: BodyKind, p: SIMD2<Float>, posture = Posture.walking, shove: (at: Int, by: SIMD2<Float>)? = nil, gait = Gait(), v = SIMD2<Float>.zero, want: (Float) -> SIMD2<Float>
        func body(_ look: UInt16) -> CrowdBody {
            func fixed(_ v: Float) -> Int16 { Int16(v * 64) }
            func off(_ v: Float, _ from: Int16) -> Int8 { Int8(clamping: Int(fixed(v)) - Int(from)) }
            var b = CrowdBody(x: fixed(p.x), y: fixed(p.y), z: 0, yaw: 0, phase: UInt8(gait.phase * 255), kind: kind.rawValue, posture: (gait.walking ? posture : .standing).rawValue, look: look, generation: 1)
            func high(_ k: Int) -> Int8 { Int8(clamping: Int(((gait.walking && k == 1 - Int(gait.stance) ? gait.swing : gait.z[k]) - gait.raise) * 64)) }
            (b.leftX, b.leftY, b.rightX, b.rightY, b.stands) = (off(gait.left.x, b.x), off(gait.left.y, b.y), off(gait.right.x, b.x), off(gait.right.y, b.y), gait.walking ? 1 | 2 << gait.stance : 7)
            (b.leftLift, b.rightLift) = (high(0), high(1)); return b } }

    private final class Stage { let engine: EngineRenderer, queue: any MTLCommandQueue, target: any MTLTexture, camera: Camera; var time = 0.0
        init(scale: CGFloat, size: CGSize) throws {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }; self.queue = queue
            engine = try EngineRenderer(device: device, store: XCTUnwrap(BrickPool(device: device, bake: nil, cache: nil, megabytes: 48)), library: EngineRenderer.library(on: device))
            var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1
            let heights = [Float](repeating: 0, count: 1600), dry = [Float](repeating: -9999, count: 1600), grass = [UInt32](repeating: 7 << 24 | 0xB4BB95, count: 1600)
            engine.apply([.sky(sky), .terrain(origin: SIMD2(-20, -20), cell: 1, columns: 40, heights: heights, paint: grass, water: dry)]); engine.apply(CityWardrobe.shared.models); engine.costumes = CityWardrobe.shared.costumes
            let middle = Extent(low: SIMD3(1.5, 0, 0) * texels, high: SIMD3(1.5, 0, 0) * texels).projected.low
            camera = Camera(scale: scale, translation: CGSize(width: size.width / 2 - CGFloat(middle.x) * scale, height: size.height / 2 - CGFloat(middle.y) * scale), viewport: size, displayScale: 2)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width) * 2, height: Int(size.height) * 2, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
            target = try XCTUnwrap(device.makeTexture(descriptor: d)) }
        func frame() -> FrameReport { time += 1.0 / 60; let c = queue.makeCommandBuffer()!, p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); return r }
        @MainActor func save(_ file: URL) throws {
            var raw = [UInt8](repeating: 0, count: target.width * target.height * 4); target.getBytes(&raw, bytesPerRow: target.width * 4, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
            let image = raw.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: target.width, height: target.height, bitsPerComponent: 8, bytesPerRow: target.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage() }
            try CityRenderHarness.save(image, to: file) } }

    /// A measurement, not a check: a full street from the sheets and on live legs, by turns. Set CGC_WALK_COST to run it.
    func testCostOfAWalkingCrowd() throws { guard ProcessInfo.processInfo.environment["CGC_WALK_COST"] != nil else { throw XCTSkip("a measurement; set CGC_WALK_COST") }
        for (scale, spread) in [(2.5, 0.32), (4.5, 0.32), (9, 0.4)] as [(CGFloat, Float)] { let r = try Stage(scale: scale, size: CGSize(width: 460, height: 600)), side = 40
            func rows(_ live: Bool) -> [CrowdBody] { (0..<side * side).map { k in var w = Walker(kind: k % 5 == 0 ? .zombie : .civilian, p: [1.5 + Float(k % side - side / 2) * spread, Float(k / side - side / 2) * spread]) { _ in [0.8, 0] }
                w.gait.stand(at: w.p, facing: [1, 0]); var g = w.gait, p = w.p, v = w.v; for _ in 0..<(10 + k % 23) { g.step(&p, &v, want: [0.8, 0], facing: [1, 0]) }; (w.gait, w.p) = (g, p); var b = w.body(UInt16(k % 6) << 8 | UInt16(k % 40)); if !live { b.stands = 0 }; return b } }
            let kinds = [rows(false), rows(true)]; var gpu: [[Double]] = [[], []]
            for round in 0..<60 { for k in 0..<2 { let b = kinds[k]; XCTAssertTrue(r.engine.crowd.step(capacity: b.count, at: r.time, duration: 0) { o in for i in b.indices { o[i] = b[i] }; return b.count })
                for _ in 0..<(round == 0 ? 400 : 1) { let f = r.frame(); if round > 0 || !f.refining && !f.dressing && r.engine.isSettled { break }; usleep(2000) }; let f = r.frame(); if round > 4 { gpu[k].append(f.gpuMilliseconds) } } }
            let m = gpu.map { $0.sorted()[$0.count / 2] }; print(String(format: "WALKCOST scale %.1f: sheets %.2f ms, live legs %.2f ms gpu a frame, %d bodies", Double(scale), m[0], m[1], side * side)) } }

    func testLegsFollowTheFeet() throws {
        let r = try Stage(scale: 9, size: CGSize(width: 700, height: 460)), engine = r.engine, target = r.target
        var people: [Walker] = []
        people.append(Walker(kind: .civilian, p: [-1, -2.4]) { _ in [0.8, 0] })
        people.append(Walker(kind: .civilian, p: [-1.5, -1.2], posture: .running) { _ in [2.2, 0] })
        people.append(Walker(kind: .zombie, p: [-1, 0]) { _ in [0.75, 0] })
        people.append(Walker(kind: .rifle, p: [-0.5, 1.2]) { $0 < 1.5 ? [0.9, 0] : .zero })
        people.append(Walker(kind: .civilian, p: [0.5, 2.4], shove: (28, [1.8, 0])) { _ in .zero })
        for i in people.indices { people[i].gait.stand(at: people[i].p, facing: [1, 0]) }
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CGC_STRIP"] ?? NSTemporaryDirectory()).appendingPathComponent("walk-strip"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var worst = 0
        for n in 0..<60 {
            for i in people.indices {
                if let s = people[i].shove, s.at == n { people[i].v += s.by }
                let was = people[i].body(UInt16(i) << 8), foot = people[i].gait.stance
                var one = people[i], p = one.p, v = one.v; one.gait.step(&p, &v, want: one.want(Float(n) / 30), facing: [1, 0]); (one.p, one.v) = (p, v); people[i] = one
                let now = people[i].body(UInt16(i) << 8)
                // The sole that carries is on the same spot in what the picture is given, to the last digit.
                if people[i].gait.stance == foot, was.posture != Posture.standing.rawValue, n > 0 {
                    let a = Int(was.x) + Int(foot == 0 ? was.leftX : was.rightX), b = Int(now.x) + Int(foot == 0 ? now.leftX : now.rightX); worst = max(worst, abs(a - b)) } }
            guard n >= 24, n % 3 == 0 else { continue }
            let rows = people.enumerated().map { $0.element.body(UInt16($0.offset) << 8 | UInt16($0.offset * 3)) }
            XCTAssertTrue(engine.crowd.step(capacity: rows.count, at: r.time, duration: 0) { b in for i in rows.indices { b[i] = rows[i] }; return rows.count })
            for _ in 0..<400 { let f = r.frame(); if !f.refining, !f.dressing, engine.isSettled { break }; usleep(2000) }; _ = r.frame()
            try r.save(out.appendingPathComponent(String(format: "%02d.png", n))) }
        XCTAssertEqual(worst, 0); print("STRIP \(out.path)")
    }

    /// A roof, a slope or somebody's back: legs and body go up together.
    func testTheSameFigureOneUnitUp() throws { let r = try Stage(scale: 9, size: CGSize(width: 300, height: 300)); var masks: [[Bool]] = []; let w = r.target.width, h = r.target.height
        var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadowOpacity = 0; sky.local = 1; r.engine.apply([.sky(sky)])
        for z in [0, 64] as [Int16] { var one = Walker(kind: .civilian, p: [1.5, 0]) { _ in [0.8, 0] }; one.gait.stand(at: one.p, facing: [1, 0]); var g = one.gait, p = one.p, v = one.v
            for _ in 0..<16 { g.step(&p, &v, want: [0.8, 0], facing: [1, 0]) }; (one.gait, one.p) = (g, p); var b = one.body(0); b.z = z
            XCTAssertTrue(r.engine.crowd.step(capacity: 1, at: r.time, duration: 0) { $0[0] = b; return 1 })
            for _ in 0..<400 { let f = r.frame(); if !f.refining, !f.dressing, r.engine.isSettled { break }; usleep(2000) }; _ = r.frame()
            var raw = [UInt32](repeating: 0, count: w * h); r.target.getBytes(&raw, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0); masks.append(raw.map { $0 != raw[0] }) }
        // One unit up is 5.5 projected units, 99 pixels here; the figure may sit a cell off.
        let whole = masks[0].filter { $0 }.count; XCTAssertGreaterThan(whole, 1000); var best = Int.max
        for dy in 93...105 { for dx in -4...4 { var off = 0; for y in 110..<(h - 1) { for x in 5..<(w - 5) where masks[0][y * w + x] != masks[1][(y - dy) * w + x + dx] { off += 1 } }; best = min(best, off) } }
        print("RAISED \(best) of \(whole) pixels differ"); XCTAssertLessThan(best, whole / 20)
    }

    /// Level ground and one wall.
    private struct Yard: Solids { let wall: Float; var revision: UInt64 { 0 }
        func isSolid(_ p: SIMD3<Float>) -> Bool { p.z <= 0 || p.x > wall && p.x < wall + 1 && p.z < 4 }
        func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) { p.x > wall && p.x < wall + 1 && p.z >= 4 ? (4, nil) : (0, nil) }
        func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { nil }
        func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)? { nil }
        func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? { let gap = wall - radius; return foot.x > gap && foot.x < wall + 1 ? SIMD3(gap, foot.y, foot.z) : nil }
        func water(at p: SIMD2<Float>) -> Float? { nil }
        func dirty(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { [] }
        func struck(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { [] } }

    /// The simulation itself, drawn: one who walks over the fallen, and a horde that is stuck.
    func testOverEachOther() throws {
        let home = SIMD2<Float>(50, 50), folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CGC_STRIP"] ?? NSTemporaryDirectory()).appendingPathComponent("over-strip"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for horde in [false, true] { let r = try Stage(scale: 9, size: CGSize(width: 700, height: 460))
            let w = CrowdWorld(solids: Yard(wall: horde ? 52 : 90), low: [0, 0], high: [100, 100], streets: [[4, 4, 0]], seed: 41, capacity: 800, threads: 1), c = w.store.columns; var on: [Int] = [], most = 0
            func put(_ kind: BodyKind, _ x: Float, _ y: Float) -> Int { Int(w.store.spawn(kind, at: home + [x, y], height: 0)!.index) }
            if horde { on = (0..<45).map { put(.zombie, 1.6 - Float($0 / 5) * 0.35, -0.7 + Float($0 % 5) * 0.35) }; for i in on { w.life.greet(w.frame, i); w.life.minds[i].marks = 0 } }
            else { for k in 0..<5 { w.life.fell(w.frame, w, put(.civilian, 0.9 + Float(k) * 0.5, Float(k % 3 - 1) * 0.12), push: .zero) }; on = [put(.civilian, -0.6, 0)]; w.frame.turn(on[0], [1, 0], 1) }
            let rows = UnsafeMutableBufferPointer<CrowdBody>.allocate(capacity: 800); defer { rows.deallocate() }
            for n in 0..<(horde ? 420 : 180) {
                for i in on where c.posture[i] != .dead { c.flags[i].insert(.ordered); c.wish[i] = SIMD2(horde ? 3072 : 3277, 0); c.posture[i] = .walking }
                if !horde, n < 30 { c.wish[on[0]] = .zero }
                w.step(SimInput(truth: Truth(), cues: [])); most = max(most, on.filter { c.gait[$0].raise > (horde ? 0.4 : 0.1) }.count)
                guard horde ? n >= 60 && n % 30 == 0 : n >= 60 && n % 5 == 0 else { continue }
                let count = w.writeCrowd(into: rows); FightMarks.dress(rows, count)
                XCTAssertTrue(r.engine.crowd.step(capacity: count, at: r.time, duration: 0) { b in for i in 0..<count { var o = rows[i]; if o.generation != 0 { if horde, c.gait[i].raise > 0.2 { o.kind = BodyKind.worker.rawValue; o.look = 0 }      // In other clothes, to tell who is up there.
                    o.x -= Int16(home.x * 64); o.y -= Int16(home.y * 64) }; b[i] = o }; return count })
                for _ in 0..<400 { let f = r.frame(); if !f.refining, !f.dressing, r.engine.isSettled { break }; usleep(2000) }; _ = r.frame()
                try r.save(folder.appendingPathComponent(String(format: "%@-%03d.png", horde ? "horde" : "fallen", n))) }
            XCTAssertGreaterThan(most, horde ? 3 : 0) }
        print("STRIP \(folder.path)")
    }
}

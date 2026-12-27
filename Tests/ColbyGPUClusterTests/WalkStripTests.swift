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

    /// A mob bound for one spot of a wall: where they stand and which way each of them pushes.
    private func mob(_ w: CrowdWorld, _ n: Int) -> [Int] { let on = (0..<n).map { Int(w.store.spawn(.zombie, at: [51.4 - Float($0 / 14) * 0.45, 47 + Float($0 % 14) * 0.45], height: 0)!.index) }; for i in on { w.life.greet(w.frame, i); w.life.minds[i].marks = 0 }; return on }
    private func push(_ w: CrowdWorld, _ on: [Int]) { let c = w.store.columns
        for i in on where c.posture[i] != .dead { let d = SIMD2<Float>(52.5, 50) - c.place[i], u = simd_normalize(SIMD2(max(d.x, 0.6), d.y)); c.flags[i].insert(.ordered); c.wish[i] = SIMD2(Int16(u.x * 3686), Int16(u.y * 3686)); w.frame.turn(i, u, 0.2)
            if c.posture[i] != .down, c.posture[i] != .rising { c.posture[i] = .walking } } }
    /// A body about `home`; a mob from the side it comes from, or the wall would hide it: half a turn about (1.5, 0).
    private func seen(_ body: CrowdBody, from home: SIMD2<Float>, turned: Bool) -> CrowdBody { var o = body; guard o.generation != 0 else { return o }; o.x -= Int16(home.x * 64); o.y -= Int16(home.y * 64)
        if turned { o.x = 192 - o.x; o.y = -o.y; o.yaw &+= 128; (o.leftX, o.leftY, o.rightX, o.rightY) = (0 &- o.leftX, 0 &- o.leftY, 0 &- o.rightX, 0 &- o.rightY) }; return o }
    /// The wall itself.
    private func wall(_ r: Stage, _ x: Float) { r.engine.apply([.define("strip.wall", [Box(low: SIMD3(0, -5, 0) * texels, high: SIMD3(1, 5, 4) * texels, color: 0xB9AFA4, material: .stone)]), .put(1, Instance(model: "strip.wall", position: SIMD3(x, 0, 0)))]) }

    /// The simulation itself, drawn: one who walks over the fallen, and a horde that is stuck.
    func testOverEachOther() throws {
        let home = SIMD2<Float>(50, 50), folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CGC_STRIP"] ?? NSTemporaryDirectory()).appendingPathComponent("over-strip"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for horde in [false, true] { let r = try Stage(scale: horde ? 6 : 9, size: CGSize(width: 700, height: 460)); if horde { wall(r, 0) }
            let w = CrowdWorld(solids: Yard(wall: horde ? 52 : 90), low: [0, 0], high: [100, 100], streets: [[4, 4, 0]], seed: 41, capacity: 800, threads: 1), c = w.store.columns; var on: [Int] = [], most = 0
            func put(_ kind: BodyKind, _ x: Float, _ y: Float) -> Int { Int(w.store.spawn(kind, at: home + [x, y], height: 0)!.index) }
            if horde { on = mob(w, 260) }
            else { for k in 0..<5 { w.life.fell(w.frame, w, put(.civilian, 0.9 + Float(k) * 0.5, Float(k % 3 - 1) * 0.12), push: .zero) }; on = [put(.civilian, -0.6, 0)]; w.frame.turn(on[0], [1, 0], 1) }
            let rows = UnsafeMutableBufferPointer<CrowdBody>.allocate(capacity: 800); defer { rows.deallocate() }
            for n in 0..<(horde ? 600 : 180) {
                if horde { push(w, on) } else { c.flags[on[0]].insert(.ordered); c.wish[on[0]] = SIMD2(3277, 0); c.posture[on[0]] = .walking }
                if !horde, n < 30 { c.wish[on[0]] = .zero }
                w.step(SimInput(truth: Truth(), cues: [])); most = max(most, on.filter { c.gait[$0].raise > (horde ? 0.8 : 0.1) }.count)
                guard horde ? n % 60 == 59 : n >= 60 && n % 5 == 0 else { continue }
                let count = w.writeCrowd(into: rows); FightMarks.dress(rows, count)
                XCTAssertTrue(r.engine.crowd.step(capacity: count, at: r.time, duration: 0) { b in for i in 0..<count { b[i] = seen(rows[i], from: home, turned: horde) }; return count })
                for _ in 0..<400 { let f = r.frame(); if !f.refining, !f.dressing, r.engine.isSettled { break }; usleep(2000) }; _ = r.frame()
                try r.save(folder.appendingPathComponent(String(format: "%@-%03d.png", horde ? "horde" : "fallen", n))) }
            XCTAssertGreaterThan(most, horde ? 10 : 0) }
        print("STRIP \(folder.path)")
    }

    /// One of a stuck horde from before he goes up, close by, every other step.
    func testOneClimberUpClose() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CGC_STRIP"] ?? NSTemporaryDirectory()).appendingPathComponent("climb-strip"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var subject = -1, start = 0
        for draw in [false, true] { let r = try Stage(scale: 13, size: CGSize(width: 330, height: 300))
            let w = CrowdWorld(solids: Yard(wall: 52), low: [0, 0], high: [100, 100], streets: [[4, 4, 0]], seed: 41, capacity: 800, threads: 1), c = w.store.columns
            let on = mob(w, 260)
            let rows = UnsafeMutableBufferPointer<CrowdBody>.allocate(capacity: 800); defer { rows.deallocate() }; var home = SIMD2<Float>.zero, up = [Int](repeating: 0, count: 800)
            for n in 0..<420 {
                push(w, on)
                w.step(SimInput(truth: Truth(), cues: []))
                if !draw { for i in on { up[i] = c.gait[i].raise > 0.7 ? up[i] + 1 : 0; if subject < 0, up[i] == 10 { subject = i; start = max(0, n - 90) } }; if subject >= 0 { break }; continue }
                guard subject >= 0, n >= start, n < start + 120, (n - start) % 2 == 0 else { continue }
                if n == start { home = c.place[subject] + [0.2, 0]; wall(r, home.x - 50) }
                let g = c.gait[subject], under = max(g.on.x, g.on.y); print(String(format: "CLIMB %d raise %.2f z %.2f %.2f swing %.2f speed %.2f on %d %d walking %d", n, g.raise, g.z.x, g.z.y, g.swing, simd_length(c.velocity[subject]), g.on.x, g.on.y, g.walking ? 1 : 0)); _ = under
                let count = w.writeCrowd(into: rows); FightMarks.dress(rows, count)
                XCTAssertTrue(r.engine.crowd.step(capacity: count, at: r.time, duration: 0) { b in for i in 0..<count { var o = rows[i]; if i == subject { o.look = 3 << 8; o.flags |= 12 << 8 }; b[i] = seen(o, from: home, turned: true) }; return count })
                for _ in 0..<400 { let f = r.frame(); if !f.refining, !f.dressing, r.engine.isSettled { break }; usleep(2000) }; _ = r.frame()
                try r.save(folder.appendingPathComponent(String(format: "%03d.png", n))) } }
        XCTAssertGreaterThanOrEqual(subject, 0)
    }
}

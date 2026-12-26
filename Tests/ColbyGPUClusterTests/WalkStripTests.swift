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
            let lift = UInt8(gait.lift * 64)
            (b.leftX, b.leftY, b.rightX, b.rightY, b.stands) = (off(gait.left.x, b.x), off(gait.left.y, b.y), off(gait.right.x, b.x), off(gait.right.y, b.y), 1)
            (b.leftLift, b.rightLift) = gait.stance == 0 ? (0, lift) : (lift, 0); return b } }

    func testLegsFollowTheFeet() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
        let engine = try EngineRenderer(device: device, store: XCTUnwrap(BrickPool(device: device, bake: nil, cache: nil, megabytes: 48)), library: EngineRenderer.library(on: device))
        var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1
        let heights = [Float](repeating: 0, count: 1600), dry = [Float](repeating: -9999, count: 1600), grass = [UInt32](repeating: 7 << 24 | 0xB4BB95, count: 1600)
        let land = SceneChange.terrain(origin: SIMD2(-20, -20), cell: 1, columns: 40, heights: heights, paint: grass, water: dry)
        engine.apply([.sky(sky), land]); engine.apply(CityWardrobe.shared.models)
        engine.costumes = CityWardrobe.shared.costumes
        let size = CGSize(width: 700, height: 460), scale: CGFloat = 9, middle = Extent(low: SIMD3(1.5, 0, 0) * texels, high: SIMD3(1.5, 0, 0) * texels).projected.low
        let camera = Camera(scale: scale, translation: CGSize(width: size.width / 2 - CGFloat(middle.x) * scale, height: size.height / 2 - CGFloat(middle.y) * scale), viewport: size, displayScale: 2)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width) * 2, height: Int(size.height) * 2, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: d)); var time = 0.0
        func frame() -> FrameReport { time += 1.0 / 60; let c = queue.makeCommandBuffer()!, p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); return r }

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
            XCTAssertTrue(engine.crowd.step(capacity: rows.count, at: time, duration: 0) { b in for i in rows.indices { b[i] = rows[i] }; return rows.count })
            for _ in 0..<400 { let f = frame(); if !f.refining, !f.dressing, engine.isSettled { break }; usleep(2000) }; _ = frame()
            var raw = [UInt8](repeating: 0, count: target.width * target.height * 4); target.getBytes(&raw, bytesPerRow: target.width * 4, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
            let image = raw.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: target.width, height: target.height, bitsPerComponent: 8, bytesPerRow: target.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage() }
            try CityRenderHarness.save(image, to: out.appendingPathComponent(String(format: "%02d.png", n))) }
        XCTAssertEqual(worst, 0); print("STRIP \(out.path)")
    }
}

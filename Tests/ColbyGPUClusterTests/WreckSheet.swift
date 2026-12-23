import AppKit
import Metal
import simd
import WorldSim
import XCTest
@testable import VoxelEngine
@testable import ColbyGPUCluster

/// The mangled and the eaten side by side, for judging shapes. Writes one picture when CGC_WRECKS names a file.
@MainActor final class WreckSheet: XCTestCase {
    func testSheet() throws { guard let out = ProcessInfo.processInfo.environment["CGC_WRECKS"] else { throw XCTSkip("for looking") }
        let d = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(d.makeCommandQueue()), engine = try EngineRenderer(device: d, store: XCTUnwrap(BrickPool(device: d, bake: nil, cache: nil, megabytes: 64)), library: EngineRenderer.library(on: d))
        let w = 1840, h = 330, zoom: CGFloat = 13, tex = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false); tex.usage = [.renderTarget, .shaderRead]; tex.storageMode = .shared; let target = try XCTUnwrap(d.makeTexture(descriptor: tex))
        let size = CGSize(width: w / 2, height: h / 2), camera = Camera(scale: zoom, translation: CGSize(width: size.width / 2 - 250 * zoom, height: size.height * 0.72 - 30 * zoom), viewport: size, displayScale: 2)
        var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1
        var slab = Instance(model: "slab", position: SIMD3(-12, -12, 0)); slab.flat = true
        engine.apply([.sky(sky), .terrain(origin: SIMD2(-20, -20), cell: 1, columns: 40, heights: .init(repeating: 0, count: 1600), paint: .init(repeating: 7 << 24 | 0xB4BB95, count: 1600), water: .init(repeating: -9999, count: 1600)),
            .define("slab", [VoxelEngine.Box(low: .zero, high: SIMD3(900, 900, 6), color: 0xC5B99F, material: .hardscape)]), .put(1, slab)] + CityWardrobe.shared.models)
        engine.costumes = CityWardrobe.shared.costumes; var clock = 0.0
        typealias Row = (String, [(String, CrowdBody)])
        func body(_ kind: BodyKind, _ posture: Posture, look: Int, yaw: Int, phase: Int = 0, eaten: Int = 0, flags: UInt16 = 0) -> CrowdBody { .init(yaw: UInt8(yaw & 255), phase: UInt8(phase), kind: kind.rawValue, posture: posture.rawValue, look: UInt16(look << 8 | look * 7), generation: 4, flags: UInt16(eaten) << 12 | flags) }
        let legs = Part.leftLeg.mark | Part.rightLeg.mark, front = [32, 12, 52, 32, 20, 44, 0, 60], levels = [0, 2, 4, 6, 7]
        let rows: [Row] = [("Zombies 1-8", (0..<8).map { ("\($0 + 1)", body(.zombie, .standing, look: $0, yaw: front[$0])) }), ("The same, walking, from other sides", (0..<8).map { ("\($0 + 1)", body(.zombie, .walking, look: $0, yaw: front[$0] + 100 + $0 * 16, phase: $0 * 64 % 256)) }),
            ("Crawling and feeding", (0..<4).map { ("crawls", body(.zombie, .crawling, look: $0, yaw: 20 + $0 * 12, phase: $0 * 64, flags: legs)) } + (0..<4).map { ("feeds", body(.zombie, .feeding, look: $0, yaw: 16 + $0 * 10, phase: $0 * 64)) }),
            ("Soldier, eaten", levels.enumerated().map { ("level \($1)", body(.rifle, .dead, look: 0, yaw: 70, eaten: $1)) } + [1, 2, 3].map { ("other body, 6", body(.rifle, .dead, look: $0, yaw: 70, eaten: 6)) }),
            ("Civilian, eaten", levels.enumerated().map { ("level \($1)", body(.civilian, .dead, look: 1, yaw: 70, eaten: $1)) } + [0, 2, 3].map { ("other body, 4", body(.civilian, .dead, look: $0, yaw: 70, eaten: 4)) })]
        let sheet = CGContext(data: nil, width: w, height: h * rows.count, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        for (r, row) in rows.enumerated() { let bodies = row.1.enumerated().map { i, b -> CrowdBody in var b = b.1; let k = (Float(i) - Float(row.1.count - 1) / 2) * 0.78; (b.x, b.y, b.z) = (Int16(k * 64), Int16(-k * 64), 11); return b }
            engine.crowd.step(capacity: 64, at: clock, duration: 0) { out in for i in bodies.indices { out[i] = bodies[i] }; FightMarks.dress(out, bodies.count); return bodies.count }
            var still = 0; for _ in 0..<900 where still < 12 { clock += 0.02; let c = queue.makeCommandBuffer()!, report = engine.render(into: target, camera: camera, time: clock, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); still = !report.refining && engine.isSettled ? still + 1 : 0; usleep(2000) }
            XCTAssertEqual(still, 12, "\(row.0) never settled"); var p = [UInt32](repeating: 0, count: w * h); target.getBytes(&p, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            let c = CGContext(data: &p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!, y = h * (rows.count - 1 - r); sheet.draw(c.makeImage()!, in: CGRect(x: 0, y: y, width: w, height: h))
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false); func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) { (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.black]) }
            text(row.0, 10, CGFloat(y + h - 30), 20); for i in row.1.indices { text(row.1[i].0, CGFloat(w) / 2 + (CGFloat(i) - CGFloat(row.1.count - 1) / 2) * 0.78 * 11 * zoom * 2 - 30, CGFloat(y + 8), 17) }; NSGraphicsContext.restoreGraphicsState() }
        try CityRenderHarness.save(XCTUnwrap(sheet.makeImage()), to: URL(fileURLWithPath: out)) }
}

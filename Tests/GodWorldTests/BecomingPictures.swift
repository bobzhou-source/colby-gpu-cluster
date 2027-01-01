import AppKit
import Metal
import XCTest
import simd
@testable import VoxelEngine
import WorldSim
@testable import GodWorld

/// Three instants of the presentation pass at normal zoom, beside a bystander.
final class BecomingPictures: XCTestCase {
    private func scene(_ sign: Change, _ frame: Int, _ frames: Int) -> [CrowdBody] {
        let t = Trial(), r = t.r, a = r.create("human", at: [8, 8])!, b = r.create("human", at: [7.6, 8.4])!
        let k = Int(a.index), o = Int(b.index), n = t.hamlet.rows
        var rows = [CrowdBody](repeating: CrowdBody(), count: n + 3)
        let actor: BodyKind = FiguresPeoples.byKind[.civilian] == nil ? .elf : .civilian
        rows[k] = CrowdBody(yaw: 32, kind: actor.rawValue, generation: 1)
        rows[o] = CrowdBody(x: -27, y: 27, yaw: 239, kind: actor.rawValue, look: 1, generation: 1)
        var was: BodyKind?
        switch sign {
        case .face:
            was = .shapeshifter
            rows[o].x = -43; rows[o].y = 43
        case .unmask: was = actor; rows[k].kind = BodyKind.shapeshifter.rawValue
        case .undead: was = actor; rows[k].kind = BodyKind.skeleton.rawValue
        case .wolf: was = actor; rows[k].kind = BodyKind.werewolf.rawValue
        case .monster: was = actor; rows[k].kind = BodyKind.mummy.rawValue
        case .vampire: was = actor; rows[k].kind = BodyKind.vampire.rawValue
        case .fold, .unfold: rows[k].kind = BodyKind.vampire.rawValue
        case .drink, .breath: rows[k].kind = BodyKind.vampire.rawValue; rows[k].posture = Posture.feeding.rawValue; rows[k].yaw = 96; r.setLaw("gore.off", sign == .breath)
        case .soul: rows[k].posture = Posture.dead.rawValue
        case .struggle: rows[o].kind = BodyKind.shapeshifter.rawValue; r.afflict(a, "held", for: 2)
        default: break
        }
        if sign == .smile || sign == .scrap {
            rows[n] = CrowdBody(x: sign == .scrap ? 12 : 0, y: sign == .scrap ? -5 : 0, z: -24, yaw: sign == .scrap ? 0 : 32, phase: UInt8([0, 131, 242][frame]), kind: ChangeArt.kind, look: UInt16(sign.rawValue) << 8, generation: 2)
            return Array(rows.prefix(n + 1))
        }
        r.changes.cancel(); r.changes.show(sign == .breath ? .drink : sign, a, r, other: b, before: was.map { ($0, 0) })
        if sign == .face {
            var lost = r.people.being(a)!; lost.place = .zero; lost.kind = actor; lost.look = 0
            r.changes.lost(lost, r)
        }
        if frames == 6 && sign == .fold { r.steps += [0, 2, 3, 4, 5, 6][frame] }
        else { r.steps += UInt64(frame) * ((sign.duration - 1) / 2) / UInt64(frames - 1) }
        let end = rows.withUnsafeMutableBufferPointer { r.changes.draw($0, n, r) }
        XCTAssertGreaterThan(end, n, "\(sign)"); return Array(rows.prefix(end))
    }

    @MainActor func testContactSheets() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["CGC_STRIP"], let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("needs Metal and CGC_STRIP") }
        let root = URL(fileURLWithPath: env["CGC_SOURCE"] ?? FileManager.default.currentDirectoryPath)
        let shaders = root.appendingPathComponent("Sources/VoxelEngine/Shaders")
        let pool = try XCTUnwrap(BrickPool(device: device, bake: nil, cache: nil, megabytes: 96))
        let engine = try EngineRenderer(device: device, store: pool, library: device.makeLibrary(source: ShaderSource.world(shaders), options: nil))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let hero: [Change] = [.face, .drink, .illness, .undead, .fold]
        let picks = env["CGC_FIRST"] == "1" ? hero : Change.allCases
        let frames = picks.count == hero.count ? 6 : 3, cols = frames == 6 ? 1 : 3
        let cw = 152, ch = 118, W = cw * frames * cols, H = ch * ((picks.count + cols - 1) / cols)
        let scale: CGFloat = 6, size = CGSize(width: CGFloat(W) / 2, height: CGFloat(H) / 2)
        let camera = Camera(scale: scale, translation: CGSize(width: size.width / 2, height: size.height / 2), viewport: size, displayScale: 2)
        var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1
        let side = 160, total = side * side, turf: [UInt32] = [0x98B86E, 0x97B567, 0x9AB971, 0x9EB974]
        let paint: [UInt32] = (0..<total).map { i in
            let shade = (i * 3 + (i / side) * 7) % turf.count
            return (7 << 24) | turf[shade]
        }
        engine.apply([.sky(sky), .terrain(origin: [-80, -80], cell: 1, columns: side, heights: .init(repeating: 0, count: total), paint: paint, water: .init(repeating: -9999, count: total))])
        let used: [UInt8] = [BodyKind.civilian, .elf, .shapeshifter, .skeleton, .vampire, .werewolf, .mummy].map(\.rawValue) + [ChangeArt.kind]
        let costumes = Figures.costumes.filter { used.contains($0.kind) }, models = Set(costumes.flatMap { $0.frames.flatMap { $0 } })
        engine.apply(Figures.models.filter { if case let .define(key, _) = $0 { return models.contains(key) }; return false })
        let wearer: BodyKind = FiguresPeoples.byKind[.civilian] == nil ? .elf : .civilian
        engine.apply(FiguresPeoples.define(wearer, look: 0)); engine.costumes = costumes
        func proj(_ x: Float, _ y: Float) -> SIMD2<Float> { let p = SIMD3(x, y, 0) * texels; return Extent(low: p, high: p).projected.low }
        let origin = proj(0, 0), ex = proj(1, 0) - origin, ey = proj(0, 1) - origin, det = ex.x * ey.y - ex.y * ey.x
        var bodies: [CrowdBody] = []
        for (i, sign) in picks.enumerated() { for frame in 0..<frames {
            let x = (i % cols * frames + frame) * cw + 94, y = (i / cols) * ch + 91
            let q = SIMD2(Float(x - W / 2), Float(y - H / 2)) / Float(scale * 2) - origin
            let u = Int16((q.x * ey.y - q.y * ey.x) / det * 64), v = Int16((ex.x * q.y - ex.y * q.x) / det * 64)
            for var body in scene(sign, frame, frames) { body.x += u; body.y += v; bodies.append(body) }
        } }
        _ = engine.crowd.step(capacity: bodies.count, at: 0, duration: 0) { r in for i in bodies.indices { r[i] = bodies[i] }; return bodies.count }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared; let target = try XCTUnwrap(device.makeTexture(descriptor: d))
        var still = 0
        for i in 0..<1200 where still < 3 {
            let c = queue.makeCommandBuffer()!, p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            let r = engine.render(into: target, camera: camera, time: Double(i) / 60, budget: 100, commands: c); c.commit(); c.waitUntilCompleted()
            if !r.refining, !r.dressing, engine.isSettled { still += 1 } else { still = 0; usleep(500) }
        }
        XCTAssertEqual(still, 3)
        var raw = [UInt32](repeating: 0, count: W * H)
        try raw.withUnsafeMutableBytes { m in
            target.getBytes(m.baseAddress!, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
            let g = CGContext(data: m.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let grid = g.makeImage()!
            for (i, sign) in picks.enumerated() {
                let rect = CGRect(x: i % cols * frames * cw, y: i / cols * ch, width: frames * cw, height: ch)
                let crop = try XCTUnwrap(grid.cropping(to: rect)), png = try XCTUnwrap(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(sign).png"))
            }
        }
    }
}

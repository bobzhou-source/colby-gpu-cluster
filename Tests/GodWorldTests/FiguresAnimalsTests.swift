import AppKit
import Metal
import XCTest
import simd
@testable import VoxelEngine
import WorldSim
@testable import GodWorld

final class FiguresAnimalsTests: XCTestCase {
    private let animals = BodyKind.allCases.filter { (32...69).contains($0.rawValue) }
    private let models = Dictionary(uniqueKeysWithValues: FiguresAnimals.models.compactMap { c -> (ModelID, [Box])? in if case let .define(id, b) = c { (id, b) } else { nil } })
    private func costume(_ k: BodyKind, _ p: Posture) -> CrowdCostume? { FiguresAnimals.costumes.first { $0.kind == k.rawValue && $0.posture == p.rawValue } }
    private func tall(_ b: [Box]) -> Float { b.map(\.high.z).max() ?? 0 }
    private func bulk(_ b: [Box]) -> Float { let low = b.reduce(SIMD3(repeating: 999)) { simd_min($0, $1.low) }, high = b.reduce(SIMD3(repeating: -999)) { simd_max($0, $1.high) }, s = high - low; return s.x * s.y * s.z }

    /// Without its own picture a body would stand there as a townsperson, or be drawn as nothing.
    func testEveryAnimalHasAPictureForWhateverItDoes() { XCTAssertEqual(animals.count, 38); XCTAssertEqual(models.count, FiguresAnimals.models.count, "a model is defined twice")
        for k in animals { for p in [Posture.standing, .walking, .running, .striking, .feeding, .sleeping, .grabbed, .wading, .down, .dead] {
            guard let c = costume(k, p) else { XCTFail("\(k) has nothing for \(p)"); continue }; XCTAssertFalse(c.cloth.isEmpty)
            for id in c.frames.joined() { guard let b = models[id], !b.isEmpty else { XCTFail("\(id) is empty"); continue }
                XCTAssertGreaterThanOrEqual(b.map(\.low.z).min()!, 0, "\(id) stands in the ground"); XCTAssertTrue(b.allSatisfy { all($0.high .> $0.low) }, "\(id) has a box without inside") } }
            XCTAssertGreaterThan(costume(k, .standing)!.cloth.count, 1, "every \(k) looks the same"); XCTAssertEqual(costume(k, .dead)?.fallen, true) } }

    func testTheyMoveTheirLimbs() { for k in animals { for p in [Posture.walking, .running] { let f = costume(k, p)!.frames; for build in f.prefix(f.count * 2 / 3) { XCTAssertGreaterThan(Set(build.map { "\(models[$0]!)" }).count, 1, "\(k) glides while \(p)") } }
        XCTAssertNotEqual("\(models[costume(k, .sleeping)!.frames[0][0]]!)", "\(models[costume(k, .standing)!.frames[0][0]]!)", "\(k) sleeps on its feet") } }

    func testYoungAreSmallAndEggsAreEggs() { for k in animals { let n = Figures.stages[k]!, f = costume(k, .standing)!.frames; XCTAssertEqual(f.count, 3 * n); XCTAssertTrue(Figures.hasYoung(k))
        for b in 0..<n { let grown = models[f[b][0]]!, young = models[f[n + b][0]]!
            if k == .butterfly { XCTAssertEqual(bulk(grown), 8); XCTAssertGreaterThan(bulk(young), bulk(grown), "a caterpillar, not a second spark") }
            else { XCTAssertLessThan(bulk(young), bulk(grown), "\(k)") }
            XCTAssertGreaterThan(tall(young), 2, "\(k) is too small to see"); XCTAssertTrue(f[2 * n + b][0].contains("egg")) } } }

    func testABodyKeepsItsCoatWhileItGrows() { for k in animals { let n = Figures.stages[k]!; for raw in stride(from: UInt16(0), through: 65_000, by: 517) { let born = Figures.look(raw, k); XCTAssertLessThan(Int(born >> 8), n, "a random \(k) must come out grown")
        let egg = Figures.look(born, k, .egg), young = Figures.look(egg, k, .young); XCTAssertEqual(Int(egg >> 8) / n, 2); XCTAssertEqual(Int(young >> 8) / n, 1); XCTAssertEqual(Figures.look(young, k), born); XCTAssertEqual(egg & 255, raw & 255) } }
        XCTAssertEqual(Figures.look(4711, .civilian), 4711) }

    func testAChildLooksLikeOneAndGrowsUp() { let t = Trial(), w = t.r.create("wolf", at: [20, 20]) { $0.isGrown = false }!, n = Figures.stages[.wolf]!; func stage() -> Int { Int(t.r.people.being(w)!.look >> 8) / n }
        let small = t.r.stats(w)[.size]; XCTAssertEqual(stage(), 1); t.r.souls[w]!.isGrown = true; t.r.renew(w); XCTAssertEqual(t.r.stats(w)[.size], small, "its young are drawn small already"); XCTAssertEqual(stage(), 0) }

    /// All of them through the real renderer. Nobody may come out blank; with `CGC_STRIP` the sheet is kept to be looked at.
    @MainActor func testTheEngineDrawsThemAll() throws { guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU") }
        let acts: [(Posture, UInt8, Figures.Stage)] = [(.standing, 0, .grown), (.walking, 32, .grown), (.running, 160, .grown), (.striking, 192, .grown), (.feeding, 0, .grown), (.seated, 0, .grown), (.sleeping, 0, .grown), (.dead, 0, .grown), (.standing, 0, .young), (.standing, 0, .egg)]
        let cols = 20, cw = 84, ch = 84, rows = (animals.count * acts.count + cols - 1) / cols, W = cols * cw, H = rows * ch, unit = CGFloat(5.5 / 36), scale = 1 / unit
        let shaders = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/VoxelEngine/Shaders").standardizedFileURL
        let engine = try EngineRenderer(device: device, store: BrickPool(device: device, bake: nil, cache: nil, megabytes: 96)!, library: device.makeLibrary(source: ShaderSource.world(shaders), options: nil)), queue = device.makeCommandQueue()!
        var sky = Sky(); sky.sun = simd_normalize(SIMD3(0.4, -0.5, 0.7)); sky.shadow = SIMD2(-0.6, 0.7); sky.shadowOpacity = 0.3; sky.local = 1; let side = 160, n = side * side
        engine.apply([.sky(sky), .terrain(origin: SIMD2(-80, -80), cell: 1, columns: side, heights: .init(repeating: 0, count: n), paint: .init(repeating: 7 << 24 | 0xB4BB95, count: n), water: .init(repeating: -9999, count: n))])
        engine.apply(FiguresAnimals.models); engine.costumes = FiguresAnimals.costumes
        func proj(_ x: Float, _ y: Float) -> SIMD2<Float> { let p = SIMD3(x, y, 0) * texels; return Extent(low: p, high: p).projected.low }
        let o = proj(0, 0), ex = proj(1, 0) - o, ey = proj(0, 1) - o, det = ex.x * ey.y - ex.y * ey.x, size = CGSize(width: CGFloat(W) / 2, height: CGFloat(H) / 2)
        let camera = Camera(scale: scale, translation: CGSize(width: size.width / 2 - CGFloat(o.x) * scale, height: size.height / 2 - CGFloat(o.y) * scale), viewport: size, displayScale: 2)
        var bodies: [CrowdBody] = []
        for (i, k) in animals.enumerated() { for (j, a) in acts.enumerated() { let at = i * acts.count + j; var b = CrowdBody(kind: k.rawValue, posture: a.0.rawValue, look: Figures.look(0, k, a.2), generation: 1); b.phase = a.1
            let q = SIMD2(Float(((CGFloat(at % cols) + 0.5) * CGFloat(cw) - CGFloat(W) / 2) / 2 / scale), Float(((CGFloat(at / cols) + 0.7) * CGFloat(ch) - CGFloat(H) / 2) / 2 / scale)); b.x = Int16((q.x * ey.y - q.y * ey.x) / det * 64); b.y = Int16((ex.x * q.y - ex.y * q.x) / det * 64); bodies.append(b) } }
        _ = engine.crowd.step(capacity: bodies.count, at: 0, duration: 0) { r in for i in bodies.indices { r[i] = bodies[i] }; return bodies.count }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared; let target = device.makeTexture(descriptor: d)!; var time = 0.0, still = 0
        for _ in 0..<3000 where still < 3 { time += 1.0 / 60; let c = queue.makeCommandBuffer()!, p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            let r = engine.render(into: target, camera: camera, time: time, budget: 100, commands: c); c.commit(); c.waitUntilCompleted(); if !r.refining, !r.dressing, engine.isSettled { still += 1 } else { still = 0; usleep(500) } }
        XCTAssertEqual(still, 3, "never settled"); var raw = [UInt32](repeating: 0, count: W * H); raw.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0) }
        for i in bodies.indices { let x = i % cols * cw, y = i / cols * ch; var seen = Set<UInt32>(); for v in stride(from: y + 20, to: y + ch - 14, by: 2) { for u in stride(from: x + 20, to: x + cw - 20, by: 2) { seen.insert(raw[v * W + u] & 0xF0F0F0) } }; XCTAssertGreaterThan(seen.count, 4, "\(animals[i / acts.count]) \(acts[i % acts.count].0) is blank") }
        if let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] { raw.withUnsafeMutableBytes { m in let g = CGContext(data: m.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            try? NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/animals.png")) } } }
}

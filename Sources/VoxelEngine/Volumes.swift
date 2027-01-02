import Foundation
import Metal
import simd

/// Constants of one frame for all three effect shaders. Mirrors FxAir in Volumes.metal.
struct EffectAir {
    var sun, sunColour, ambient, mist, weather, clock, view: SIMD4<Float>
    init(_ c: PassContext) { let s = c.sky, side = Float(max(1, c.frame.origin.z)), pixel = c.frame.cam.z * side, art = c.frame.cam.w > 0 ? c.frame.cam.w : pixel
        let (shade, sunny) = Self.light(s), lit = simd_length(s.sun) > 0 ? simd_normalize(s.sun) : SIMD3(0, 0, 1)
        sun = SIMD4(lit, s.night); sunColour = SIMD4(sunny - shade, s.overcast); ambient = SIMD4(shade, s.wet); mist = SIMD4(s.mist / 255, s.snow)
        weather = SIMD4(s.wind.x, s.wind.y, s.rain, s.snowfall)
        // Shaders count in Float, which loses a sixtieth of a second after a day and a half; the clock starts over long before.
        clock = SIMD4(Float(c.time.truncatingRemainder(dividingBy: 16384)), s.flash, s.ash, 0); view = SIMD4(Float(c.viewport.x), Float(c.viewport.y), art, art / pixel) }
    /// What a white surface facing up shows in shade, and what one facing the sun shows, 0...1: the same table that lights the models.
    static func light(_ s: Sky) -> (SIMD3<Float>, SIMD3<Float>) { let table = SkyTable(s).values, direct = table[Material.allCases.count * SkyTable.bands * 2 + 3]
        func at(_ angle: Float) -> SIMD3<Float> { let rank = min(6, max(0, (s.ambient + angle * s.direct) * 6 + 0.5)), i = min(5, Int(rank)), f = rank - Float(i)
            func band(_ k: Int) -> SIMD3<Float> { let a = table[k * 2], b = table[k * 2 + 1]; return SIMD3(a.x, a.y, a.z) + SIMD3(b.x, b.y, b.z) / 255 }
            let c = band(i) + (band(i + 1) - band(i)) * f; return c + c * SIMD3(direct.x, direct.y, direct.z) * angle * s.direct }
        return (at(0), at(1)) }
}

enum EffectError: Error { case missing(String) }
enum EffectPipes {
    static func function(_ name: String, _ library: MTLLibrary) throws -> MTLFunction { guard let f = library.makeFunction(name: name) else { throw EffectError.missing(name) }; return f }
    static func buffer(_ device: MTLDevice, _ length: Int) throws -> MTLBuffer { guard let b = device.makeBuffer(length: max(16, length), options: .storageModeShared) else { throw EffectError.missing("memory") }; return b }
    /// Premultiplied colour laid over the picture, in encoded sRGB like everything else.
    static func over(_ device: MTLDevice, _ library: MTLLibrary, _ format: MTLPixelFormat, _ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor(); d.vertexFunction = try function(vertex, library); d.fragmentFunction = try function(fragment, library)
        let a = d.colorAttachments[0]!; a.pixelFormat = format; a.isBlendingEnabled = true; a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one; a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: d) }
    /// Buffers 0...5, the same for every effect and both stages.
    static func bind(_ c: PassContext, _ e: MTLRenderCommandEncoder) {
        c.use(e); var frame = c.frame, air = EffectAir(c)
        e.setVertexBytes(&frame, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setFragmentBytes(&frame, length: MemoryLayout<FrameConstants>.stride, index: 0)
        for (i, b) in [(c.scene, c.sceneOffset), (c.rays, 0), (c.layer, 0), (c.tiles, c.tilesOffset)].enumerated() { e.setVertexBuffer(b.0, offset: b.1, index: i + 1); e.setFragmentBuffer(b.0, offset: b.1, index: i + 1) }
        e.setVertexBytes(&air, length: MemoryLayout<EffectAir>.stride, index: 5); e.setFragmentBytes(&air, length: MemoryLayout<EffectAir>.stride, index: 5) }
}

/// One round puff, or the two ends of a flowing plume. Mirrors FxPuff in Volumes.metal.
struct Puff { var at, heat: SIMD4<Float> }

/// A weather bank is one stamp. Painter's order, from the high crown to the little
/// curls in front. Every coordinate, including the offsets, scales with its lifetime.
enum WeatherBank {
    // Right, up, radius in bank widths. Neighbours overlap even at opposite jitter limits.
    private static let curls: [SIMD3<Float>] = [
        [-0.46, 0.23, 0.32], [0.32, 0.30, 0.36], [-0.10, 0.43, 0.41],
        [-0.77, 0.08, 0.24], [0.71, 0.11, 0.28], [0.92, -0.03, 0.16],
        [-0.90, -0.08, 0.17], [-0.59, -0.03, 0.29], [0.51, -0.01, 0.32],
        [0.04, 0.08, 0.37], [0.77, -0.14, 0.19], [-0.31, -0.11, 0.26],
        [0.29, -0.16, 0.23], [-0.02, -0.20, 0.22]
    ]
    static func each(_ p: Plume, _ visit: (SIMD3<Float>) -> Void) {
        var seed = VolumesPass.seed(p)
        let mirror: Float = seed & 1 == 0 ? 1 : -1
        let rise: Float = p.style == .thunder ? 1.32 : p.style == .rain || p.style == .soot ? 0.72 : 1
        for c in curls {
            seed = seed &* 1664525 &+ 1013904223
            let dx = Float(seed >> 24) / 4096 - 0.03125, dy = Float(seed >> 16 & 255) / 4096 - 0.03125
            let r = c.z * (0.92 + Float(seed >> 8 & 255) / 1600)
            visit(SIMD3((c.x + dx) * mirror, c.y * rise + dy, r))
        }
    }
    /// Centre and inverse axes on the land. Spread the shallower crown in depth
    /// so the shadow covers the places where the drops actually land.
    static func shadow(_ p: Plume) -> SIMD4<Float> {
        let offset = 0.14 * p.radius.x
        return SIMD4(p.base.x + offset, p.base.y + offset, 5.5 / (7.5 * p.radius.x), 0.5 / p.radius.x)
    }
    /// Camera points, not device pixels: go below the cloud between scales 5 and 6.
    static func cover(_ zoom: Float) -> Float {
        let u = min(1, max(0, 6 - zoom))
        return u * u * (3 - 2 * u)
    }
}

/// Steam, smoke, fire, spray, dust and magic, one quad each, from the list the app sends. Puffs are a function of the clock, so nothing is stored between frames.
///
/// What the fields of a `Plume` mean here: `reach` is where a puff ends up relative to `base`, `radius` its size at birth and at the end, `rate` lives per second.
/// Spray with a downward reach is a waterfall: `radius.x` is half its width at the lip, `radius.y` the size of the splash.
/// Glow with `radius.y` = 0 is loose motes of size `radius.x` spread over `reach`; otherwise it is a jet of energy along `reach`.
/// Light is no puffs at all: its one entry holds the cone itself.
final class VolumesPass: EnginePass {
    /// For comparing renders of the same city without changing any of its emitters.
    private static let preview = ProcessInfo.processInfo.environment["CGC_FLOWING_PLUMES"] == "1"
    static func flowing(_ p: Plume) -> Bool { p.style != .classic || preview }
    static func seed(_ p: Plume) -> UInt32 { UInt32(truncatingIfNeeded: p.id ^ (p.id >> 32)) }
    var plumes: [Plume] = []
    var hasClouds = false, zoom: Float = 1
    var isMoving: Bool { !plumes.isEmpty }
    private let device: MTLDevice, pipe, shower: MTLRenderPipelineState
    private var rings: [(plumes: MTLBuffer, puffs: MTLBuffer)] = [], turn = 0

    typealias Ramp = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    /// Mirrors FxPlume in Volumes.metal.
    struct Quad { var box = SIMD4<Float>(repeating: .infinity), run = SIMD4<UInt32>.zero, body = SIMD4<Float>.zero; var ramp: Ramp }

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
        self.device = device; pipe = try EffectPipes.over(device, library, format, "fxPlumeVertex", "fxPlumeFragment")
        shower = try EffectPipes.over(device, library, format, "fxShowerVertex", "fxMarkFragment")
        for _ in 0..<3 { rings.append((try EffectPipes.buffer(device, 64 * MemoryLayout<Quad>.stride), try EffectPipes.buffer(device, 2048 * MemoryLayout<Puff>.stride))) } }

    func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder) {
        guard !plumes.isEmpty else { return }
        let pixel = c.frame.cam.z * Float(max(1, c.frame.origin.z)), low = SIMD2(c.frame.cam.x, c.frame.cam.y) + SIMD2(Float(c.frame.origin.x), Float(c.frame.origin.y)) * c.frame.cam.z, high = low + SIMD2(Float(c.viewport.x), Float(c.viewport.y)) * pixel
        // Local weather falls behind the bank. Its column may still be in view when
        // the crown is above the screen or the camera has passed underneath it.
        var bound = false
        if hasClouds {
            for p in plumes where p.kind == .cloud && p.strength > 0.02 && p.age < 1 {
                switch p.style { case .rain, .thunder, .snow, .ember: break; default: continue }
                let a = Self.project(p.base), r = p.radius.x, pad = r * 8 + 4
                guard a.x + pad > low.x, a.x - pad < high.x, a.y - pad < high.y, a.y + pad + (p.base.z + 1) * 5.5 > low.y else { continue }
                if !bound { EffectPipes.bind(c, encoder); encoder.setRenderPipelineState(shower); bound = true }
                var source = Shower(place: SIMD4(p.base, r), seed: Self.seed(p), style: UInt32(p.style.rawValue), strength: min(1, p.strength))
                encoder.setVertexBytes(&source, length: MemoryLayout<Shower>.stride, index: 6)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(min(4096, 12 + 3 * r * r)))
            }
        }
        let (quads, puffs) = Self.build(plumes, time: c.time, wind: c.sky.wind, low: low, high: high, pixel: hasClouds ? pixel : 1, zoom: zoom)
        guard !quads.isEmpty else { return }
        turn = (turn + 1) % 3; let q = quads.count * MemoryLayout<Quad>.stride, p = puffs.count * MemoryLayout<Puff>.stride
        if rings[turn].plumes.length < q { guard let b = try? EffectPipes.buffer(device, q * 2) else { return }; rings[turn].plumes = b }
        if rings[turn].puffs.length < p { guard let b = try? EffectPipes.buffer(device, p * 2) else { return }; rings[turn].puffs = b }
        quads.withUnsafeBytes { rings[turn].plumes.contents().copyMemory(from: $0.baseAddress!, byteCount: q) }; puffs.withUnsafeBytes { rings[turn].puffs.contents().copyMemory(from: $0.baseAddress!, byteCount: p) }
        if !bound { EffectPipes.bind(c, encoder) }
        encoder.setRenderPipelineState(pipe)
        encoder.setVertexBuffer(rings[turn].plumes, offset: 0, index: 6); encoder.setFragmentBuffer(rings[turn].plumes, offset: 0, index: 6); encoder.setFragmentBuffer(rings[turn].puffs, offset: 0, index: 7)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quads.count) }

    private struct Shower { var place: SIMD4<Float>, seed, style: UInt32, strength: Float }

    /// Plumes inside the projected window, farthest first, with their puffs.
    static func build(_ plumes: [Plume], time: Double, wind: SIMD2<Float>, low: SIMD2<Float>, high: SIMD2<Float>, pixel: Float = 1, zoom: Float = 1) -> ([Quad], [Puff]) {
        let cover = WeatherBank.cover(zoom)
        let shown = plumes.filter { p in guard p.strength > 0.015 else { return false }
            if p.kind == .cloud && flowing(p) && (cover == 0 || p.age >= 1 || p.radius.x <= 0) { return false }
            let far = simd_length(p.reach) + 3 * max(p.radius.x, p.radius.y) + simd_length(wind) * 2 + 1, at = project(p.base), r = far * 8
            return at.x + r > low.x && at.x - r < high.x && at.y + r > low.y && at.y - r < high.y }
        var quads: [Quad] = [], puffs: [Puff] = []; puffs.reserveCapacity(shown.count * 24)
        for p in shown.sorted(by: { ($0.base.x + $0.base.y + $0.base.z, $0.id) < ($1.base.x + $1.base.y + $1.base.z, $1.id) }) {
            var quad = Quad(ramp: ramp(p)); quad.run = SIMD4(UInt32(puffs.count), 0, 0, 0); quad.body = SIMD4(min(1, p.strength), 1, 0.25, 0)
            if p.kind == .cloud {
                if flowing(p) {
                    let a = project(p.base), r = p.radius.x * 7.5, z = p.base.z * 36 / (2 * 3.4 / 5.5)
                    quad.box = SIMD4(a.x - 1.2 * r, a.y - 1.12 * r, a.x + 1.2 * r, a.y + 0.56 * r)
                    guard quad.box.z > low.x, quad.box.w > low.y, quad.box.x < high.x, quad.box.y < high.y else { continue }
                    WeatherBank.each(p) { c in
                        let at = SIMD4(a.x + c.x * r, a.y - c.y * r, z, c.z * r)
                        puffs.append(Puff(at: at, heat: SIMD4(c.y, 0, 0, 0)))
                    }
                    quad.run.y = UInt32(puffs.count) - quad.run.x; quad.run.z = 3 + UInt32(p.kind.rawValue)
                    quad.body.x = cover * quad.body.x.squareRoot(); quad.body.w = Float(p.style.rawValue)
                    quads.append(quad); continue
                }
                if pixel < 0.3 { quad.body.x = min(1, p.strength * max(0.35, pixel / 0.3)) }
            }
            if p.kind == .light { let a = project(p.base), b = project(p.base + p.reach), wide = SIMD2<Float>(repeating: max(p.radius.x, p.radius.y) * 7.8), low = simd_min(a, b) - wide, high = simd_max(a, b) + wide
                quad.box = SIMD4(low.x, low.y, high.x, high.y); quad.run.y = 1; quad.run.z = 2; quad.body.w = p.stop; quads.append(quad)
                puffs.append(Puff(at: SIMD4(p.base, p.radius.x) * 36, heat: SIMD4(p.reach, p.radius.y) * 36)); continue }
            if flowing(p) {
                guard p.age < 1 else { continue }
                let a = project(p.base), b = project(p.base + p.reach)
                // A whole field occupies one puff slot. Its axis is projected once, including the depth at both ends.
                let r = max(0.1, p.radius.x, p.radius.y) * 7.5, depth = Float(36 / (2 * 3.4 / 5.5))
                var margin = SIMD2<Float>(repeating: r * 1.65 + 1)
                if p.kind == .fire { margin.y += abs(b.y - a.y) * 0.42 }
                else if p.kind == .glow && p.age >= 0 { margin += SIMD2<Float>(repeating: simd_length(p.reach) * 7.5) }
                else if p.kind == .spray || p.kind == .dust { margin.x += 7.5 * max(abs(p.reach.x), abs(p.reach.y)) }
                let lo = simd_min(a, b) - margin, hi = simd_max(a, b) + margin
                guard hi.x > low.x, hi.y > low.y, lo.x < high.x, lo.y < high.y else { continue }
                quad.box = SIMD4(lo.x, lo.y, hi.x, hi.y)
                quad.run = SIMD4(quad.run.x, 1, 3 + UInt32(p.kind.rawValue), seed(p))
                quad.body = SIMD4(quad.body.x, p.rate, p.age, Float(p.style.rawValue))
                puffs.append(Puff(at: SIMD4(a.x, a.y, p.base.z * depth, max(0.01, p.radius.x) * 7.5),
                                  heat: SIMD4(b.x, b.y, (p.base.z + p.reach.z) * depth, p.radius.y * 7.5)))
                quads.append(quad); continue }
            emit(p, time, wind, &quad, &puffs); quad.run.y = UInt32(puffs.count) - quad.run.x
            guard quad.run.y > 0 else { continue }
            for f in puffs[Int(quad.run.x)...] { quad.box = SIMD4(min(quad.box.x, f.at.x - f.at.w), min(quad.box.y, f.at.y - f.at.w), max(quad.box.z == .infinity ? -.infinity : quad.box.z, f.at.x + f.at.w), max(quad.box.w == .infinity ? -.infinity : quad.box.w, f.at.y + f.at.w)) }
            quads.append(quad) }
        return (quads, puffs) }

    static func project(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2((p.x - p.y) * 5.5 + 250, (p.x + p.y) * 3.4 - p.z * 5.5 + 30) }

    private static func emit(_ p: Plume, _ time: Double, _ wind: SIMD2<Float>, _ quad: inout Quad, _ out: inout [Puff]) {
        let seed = Float(p.id % 97) * 0.731, t = Float((time * Double(p.rate)).truncatingRemainder(dividingBy: 4096)) + seed, clock = Float(time.truncatingRemainder(dividingBy: 4096)), burst = p.age >= 0
        func age(_ i: Int) -> Float { if burst { return min(1, p.age) }; let a = t + Float(i) * 0.61803399; return a - a.rounded(.down) }
        func ease(_ u: Float) -> Float { u * u * (3 - 2 * u) }
        func add(_ q: SIMD3<Float>, _ r: Float, _ density: Float, _ tone: Float) { guard r > 0.01, density > 0.02 else { return }
            let s = project(q); out.append(Puff(at: SIMD4(s.x, s.y, q.z * 36 / (2 * 3.4 / 5.5), r * 7.5), heat: SIMD4(density, tone, 0, 0))) }
        func gust(_ u: Float) -> SIMD3<Float> { SIMD3(wind.x, wind.y, 0) * (u * u) }
        switch p.kind {
        case .light: break
        case .cloud: quad.run.z = 1; quad.body.y = 5; quad.body.z = 0.1
            for l in GroundPass.lumps(p.id) { let sway = 0.03 * sin(clock * 0.4 + l.x * 9 + seed); add(p.base + SIMD3(l.x + sway, l.y, l.z) * p.radius.x, l.w * p.radius.x * 0.72, 1.7, 0.2 + l.z * 1.3) }
        case .steam, .smoke:
            let smoke = p.kind == .smoke, count = smoke ? 24 : 12, rise = max(0.5, abs(p.reach.z))
            quad.run.z = 1; quad.body.y = smoke ? 5 : 4; quad.body.z = 0.22
            for i in 0..<count { let u = age(i), phi = Float(i) * 2.39996 + seed, swirl = 8 * u + phi, r = (p.radius.x + (p.radius.y - p.radius.x) * ease(u)) * (smoke ? 0.68 + 0.42 * abs(sin(phi * 3.1)) : 0.85 + 0.25 * abs(sin(phi * 3.1)))
                let c = p.base + p.reach * u + SIMD3(sin(swirl), -cos(swirl * 1.37), 0) * (rise * 0.06 * u + p.radius.x * 0.35) + gust(u) * (smoke ? 2.2 : 1.6), full = min(1, u * 9) * min(1, (1 - u) * 3)
                add(c, r * (0.55 + 0.45 * full), (smoke ? 1.5 - 0.9 * u : 1.05 - 0.6 * u) * full, smoke ? -0.9 + 0.6 * u : 0)
                if smoke { add(c + SIMD3(cos(phi), sin(phi * 1.4), 0.5) * (r * 0.7), r * 0.62 * full, (1.1 - 0.7 * u) * full, -0.5 + 0.6 * u) } }
        case .fire:
            let size = max(0.05, p.radius.x), high = max(0.1, p.reach.z); quad.body.z = 0.3
            let tongues: [SIMD4<Float>] = [.init(-0.6, 0.55, 0.38, 0.44), .init(-0.75, -0.3, 0.52, 0.78), .init(0.25, -0.65, 0.45, 0.6), .init(0.7, -0.33, 0.33, 0.36), .init(-0.1, 0.08, 0.68, 1), .init(0.15, 0.65, 0.43, 0.5), .init(0.65, 0.25, 0.35, 0.32)]
            for (i, v) in tongues.enumerated() { let phase = clock * 6 + Float(i) * 2.4 + seed, tall = high * v.w * (1 + 0.21 * sin(phase) + 0.08 * cos(phase * 1.83))
                for j in 0..<12 { let u = Float(j) / 12, curl = sin(phase - 8 * u), sway = u * size * (0.28 * curl + 0.12 * cos(phase * 2 - 19 * u))
                    add(p.base + SIMD3(v.x * size + sway, v.y * size - sway * 0.63, tall * u + size * 0.3) + gust(u) * 0.6, size * v.z * (1 + 0.18 * curl) * (1 - u) + 0.03 * size, 1, 5.4 - 4.9 * u + 0.35 * sin(phase - 12 * u)) } }
            for i in 0..<9 { let a = t * 1.3 + Float(i) * 0.61803399, u = a - a.rounded(.down), phi = Float(i) * 2.4 + seed; add(p.base + SIMD3(cos(phi), sin(phi), 0) * size * (0.4 + 0.9 * u) + SIMD3(0, 0, high * (0.4 + 1.5 * u)) + gust(u) * 1.4, 0.07 * (1 - u) + 0.05, 1, 4 - 3 * u) }
        case .spray where p.reach.z < 0:
            let out2 = SIMD2(p.reach.x, p.reach.y), side = simd_length(out2) > 0.01 ? SIMD3(-out2.y, out2.x, 0) / simd_length(out2) : SIMD3(1, 0, 0), strands = 5, steps = max(8, min(22, Int(-p.reach.z / max(0.2, p.radius.x) * 1.6)))
            quad.body.y = 4; quad.body.z = 0.12
            for k in 0..<strands { let across = (Float(k) / Float(strands - 1) * 2 - 1) * p.radius.x * 0.8, lag = Float(k * k % 5) * 0.37 + seed
                for j in 0...steps { let u = Float(j) / Float(steps), fall = u * u * 0.45 + u * 0.55, knot = 2.4 * u.squareRoot() - t * 1.7 + lag, wave = knot - knot.rounded(.down)
                    add(p.base + SIMD3(p.reach.x * u.squareRoot(), p.reach.y * u.squareRoot(), p.reach.z * fall) + side * across * (1 + 0.25 * u), p.radius.x * (0.34 + 0.16 * u), 0.8, 0.9 + 2.4 * max(0, 1 - 2.5 * wave) + 0.8 * u) } }
            let foot = p.base + p.reach
            for i in 0..<14 { let a = t * 0.5 + Float(i) * 0.61803399, u = a - a.rounded(.down), phi = Float(i) * 2.39996, d = p.radius.y * (0.5 + 1.5 * u); add(foot + SIMD3(cos(phi) * d, sin(phi) * d, 0), p.radius.y * 0.2, 0.55 * (1 - u) * min(1, u * 6), 3) }
            for i in 0..<16 { let a = t * 1.1 + Float(i) * 0.61803399, u = a - a.rounded(.down), phi = Float(i) * 2.39996, d = p.radius.y * (0.2 + 1.3 * u) * (0.6 + 0.13 * Float(i % 4))
                add(foot + SIMD3(cos(phi) * d, sin(phi) * d, p.radius.y * 2.6 * u * (1 - u)), p.radius.y * (0.16 + 0.26 * u), 1.0 * (1 - u), 4.2 - 2 * u) }
        case .spray:
            quad.body.y = 4; quad.body.z = 0.2
            for i in 0..<26 { let u = age(i), phi = Float(i) * 2.39996 + seed, d = (0.45 + 0.18 * Float(i % 4)) * u, high = 4 * u * (1 - u) * (0.55 + 0.11 * Float(i % 5)), spread = max(abs(p.reach.x), abs(p.reach.y))
                add(p.base + SIMD3(cos(phi) * d * spread, sin(phi) * d * spread, p.reach.z * high) + gust(u) * 0.4, (p.radius.x + (p.radius.y - p.radius.x) * u) * 1.25, 1.3 * min(1, (1 - u) * 3), 5 - 2 * u) }
        case .dust:
            quad.run.z = 1; quad.body.y = 4; quad.body.z = 0.3; let spread = max(abs(p.reach.x), abs(p.reach.y))
            for i in 0..<22 { let u = age(i), phi = Float(i) / 22 * 2 * .pi + seed, grit = sin(phi * 6.8), d = (0.16 + 0.84 * u.squareRoot()) * spread * (0.88 + 0.12 * grit), fade = min(1, u * 14) * pow(1 - u, 0.78)
                add(p.base + SIMD3(cos(phi) * d, sin(phi) * d, max(0.4, p.reach.z) * u * (0.65 + 0.44 * grit)) + gust(u) * 0.8, (p.radius.x + (p.radius.y - p.radius.x) * ease(u)) * (1 + 0.2 * grit), 1.3 * fade, 0) }
        case .glow where p.radius.y <= 0:
            quad.body.z = 0.1
            for i in 0..<26 { let u = age(i), phi = Float(i) * 2.39996 + seed, swirl = 8 * u + phi; add(p.base + SIMD3(cos(phi) * p.reach.x, sin(phi * 3) * p.reach.y, p.reach.z * u) + SIMD3(sin(swirl), cos(swirl * 1.37), 0) * 0.35 + gust(u) * 0.3, max(0.05, p.radius.x) * (i % 3 == 0 ? 1.5 : 0.9) * sin(.pi * u), 1, i % 3 == 0 ? 5 : 3 - u) }
        case .glow where burst:
            let u = p.age; quad.body.y = 4
            for i in 0..<22 { let phi = Float(i) * 2.39996 + seed, d = (0.2 + 0.8 * u.squareRoot()) * max(0.3, simd_length(p.reach)); add(p.base + SIMD3(cos(phi) * d, sin(phi) * d, 0.6 * d * (1 - u) * Float(i % 3)), p.radius.x + (p.radius.y - p.radius.x) * u, 1.3 * (1 - u), 5 - 3.5 * u) }
        case .glow:
            let long = max(0.01, simd_length(p.reach)), way = p.reach / long, side = simd_length(SIMD2(way.x, way.y)) > 0.01 ? simd_normalize(SIMD3(-way.y, way.x, 0)) : SIMD3(1, 0, 0), up = simd_cross(way, side), steps = min(48, max(6, Int(long / max(0.12, (p.radius.x + p.radius.y) * 0.3))))
            quad.body.z = 0.2; let beat = t * 6
            for i in 0...steps { let u = Float(i) / Float(steps), swell = 0.96 + 0.16 * sin(19 * u - beat * 2) + 0.1 * sin(37 * u - beat * 3), r = (p.radius.x + (p.radius.y - p.radius.x) * u) * swell, q = p.base + p.reach * u + side * (u * (1 - u) * p.radius.y * 0.7 * sin(10 * u - beat))
                add(q, r, 1, 2.8 + 0.6 * swell); add(q, r * 0.58, 1, 5.3)
                if i % 2 == 0 { let a = u * long * 5 + beat * 1.3; add(q + (side * sin(a) + up * cos(a)) * (r * 1.05), r * 0.34, 1, 4) } } } }

    /// Six flat tones, dark to bright: the app's own palettes, or one made from the plume's colour.
    static func ramp(_ p: Plume) -> Ramp {
        func rgb(_ c: UInt32) -> SIMD4<Float> { SIMD4(Float(c >> 16 & 255), Float(c >> 8 & 255), Float(c & 255), 255) / 255 }
        func six(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32, _ e: UInt32, _ f: UInt32) -> Ramp { (rgb(a), rgb(b), rgb(c), rgb(d), rgb(e), rgb(f)) }
        switch p.style {
        case .whirlwind: return six(0x382F40, 0x594955, 0x88716A, 0xB09378, 0xD6B996, 0xFFE1AD)
        case .waterspout: return six(0x103851, 0x206680, 0x4293A3, 0x6DC7CE, 0xB3E7E7, 0xF3FFFF)
        case .molten: return six(0x4A2331, 0x813131, 0xBB4529, 0xF77420, 0xFFC345, 0xFFF7B3)
        case .rain: return six(0x414964, 0x576683, 0x748BAA, 0x96AFC6, 0xBFD1DD, 0xE2EAED)
        case .thunder: return six(0x221D39, 0x393452, 0x504F74, 0x6A6F92, 0x969FB9, 0xD5DEEC)
        case .snow: return six(0x869BC6, 0xABC1DE, 0xC6DCEC, 0xDBEDF5, 0xF4FAFF, 0xFFFFFF)
        case .soot: return six(0x201E2B, 0x302F3F, 0x484755, 0x66636C, 0x827E81, 0xA69E99)
        case .seed: return six(0x325957, 0x497A64, 0x78A970, 0xA2CF7E, 0xCAE893, 0xF9F9C5)
        case .stray: return six(0x543979, 0x7A51A5, 0xAC79C8, 0xDDA3F0, 0xFAC8F4, 0xFFF2E2)
        case .temper: return six(0x5F273F, 0x90354A, 0xBD4451, 0xE65B4B, 0xFC8769, 0xFFC395)
        case .ember: return six(0x642B3B, 0x9E3931, 0xD35427, 0xF78934, 0xFFCA56, 0xFFEF9A)
        case .etch: return six(0x354028, 0x5A732F, 0x849D28, 0xBBD32B, 0xE4F148, 0xFBFFA8)
        case .solder: return six(0x503948, 0x73515B, 0xA77859, 0xD99855, 0xFFD575, 0xFFF6BF)
        default: break }
        if p.color != 0 { let c = rgb(p.color), white = SIMD4<Float>(repeating: 1); func dim(_ k: Float) -> SIMD4<Float> { SIMD4(c.x * k, c.y * k, c.z * k, 1) }; func pale(_ k: Float) -> SIMD4<Float> { c + (white - c) * k }; return (dim(0.45), dim(0.72), c, pale(0.35), pale(0.7), pale(0.95)) }
        switch p.kind {
        case .steam: return six(0xA5B7BB, 0xB9C8CC, 0xCDD7DA, 0xDDE9EC, 0xEEF8FD, 0xFFFFFF)
        case .cloud: return six(0xB4C2DC, 0xC9D5EA, 0xDDE6F4, 0xEDF3FB, 0xF9FBFF, 0xFFFFFF)
        case .smoke: return six(0x32303B, 0x414250, 0x555967, 0x697281, 0x86909D, 0xA3ABB5)
        case .fire: return six(0xB71D18, 0xE33B10, 0xFF6B12, 0xFFAD28, 0xFFDD58, 0xFFFBD0)
        case .spray: return six(0x759AB5, 0x92B5CE, 0xACCCE3, 0xD4EBFA, 0xF3FBFF, 0xFFFFFF)
        case .dust: return six(0x57493E, 0x786552, 0x978168, 0xB39B79, 0xD5BE9A, 0xE8D8BC)
        case .glow, .light: return six(0x194F49, 0x29AF84, 0x39D9AB, 0x65F3CC, 0x98FFD6, 0xFFFDD7) } }
}

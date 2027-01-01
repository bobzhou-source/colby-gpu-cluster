import Foundation
import Metal
import simd

/// One thing that bleeds, splinters, flashes or burns. World units and seconds; the app says what happened, `Gore` decides how it looks.
public struct Burst: Sendable, Equatable {
    public enum Kind: UInt8, Sendable, CaseIterable {
        /// A body hit: blood flies on along the blow and a little comes back. `stump` is where a part was torn off.
        case spray, stump
        /// A pool that grows under a body, a smear as long as `along`, a drop lost while walking.
        case pool, smear, drip
        /// A shot: `at` is the muzzle and `along` reaches all the way to what it met. `casing` flies with the velocity `along`.
        case shot, casing
        /// What a round knocks out of a surface facing `normal`.
        case stone, wood, metal, glass, soil, water
        case blast, dust }
    public var kind: Kind, at: SIMD3<Float>, along: SIMD3<Float>, normal: SIMD3<Float>, force: Float
    /// The thick, almost black blood of the sick.
    public var dark: Bool
    public init(_ kind: Kind, at: SIMD3<Float>, along: SIMD3<Float> = .zero, normal: SIMD3<Float> = .init(0, 0, 1), force: Float = 1, dark: Bool = false) { (self.kind, self.at, self.along, self.normal, self.force, self.dark) = (kind, at, along, normal, force, dark) }
    /// Fresh and older, people's and the sick's.
    public static let red: (UInt32, UInt32) = (0xB0121A, 0x7E0A12), black: (UInt32, UInt32) = (0x5E0E1E, 0x3C0914)
}

/// Many bits that start together. The GPU works out where each flies and lands, once. Mirrors GoreThrow in TraceGore.metal.
struct GoreThrow: Equatable {
    enum Bit: UInt32 { case drop, chip, spark, puff, fire, tracer, flash, lay
        var ring: Int { switch self { case .drop: 0; case .chip, .spark: 1; default: 2 } } }
    enum Mark: UInt32 { case none, drop, spatter, pool, smear, scorch, pock }
    /// Chips take the colour of the surface they came from; a flat ring instead of a ball.
    static let borrows: UInt32 = 1 << 16, flat: UInt32 = 1 << 17
    var at = SIMD4<Float>.zero, along = SIMD4<Float>.zero, normal = SIMD4<Float>(0, 0, 1, 0) // birth | speed | spread
    var looks = SIMD4<Float>.zero                                // size from, to, life, and gravity, the last size or the reach of its light
    var ring = SIMD4<UInt32>.zero, what = SIMD4<UInt32>.zero     // first bit, bits, first stain, stains | bit, mark << 8, flags | two colours | seed
    var mark = SIMD4<Float>.zero                                 // radius from, to, stretch, seconds to grow; a puff's rise and drag
    var bit: Bit { Bit(rawValue: what.x & 255)! }
}

/// World units to the projected plane, as projectWorld in the shaders.
private func projected(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2((p.x - p.y) * 5.5 + 250, (p.x + p.y) * 3.4 - p.z * 5.5 + 30) }

/// Blood, shots, splinters, smoke and fire, and the marks they leave. Bits and stains live in rings on the GPU and the oldest are replaced, so a battle never costs more
/// than a full ring. The simulation's thread says what happened; drawing copies the newest throws and nothing else. When a fight is long over all of it is given back.
public final class Gore: @unchecked Sendable {
    /// Drops, things that lie about, things made of air.
    static let bits = [6000, 6000, 4000], stains = 8000, perThrow = 64
    /// Bits one step may start, by ring, and stains. A busier step starts fewer of each.
    static let perStep = [300, 60, 140], stainsPerStep = 14
    static let lasting = 90.0, fading = 10.0
    static let bitBytes = 96, stainBytes = 80, patchBytes = 4096 * 4 + 16
    struct View { var time = SIMD4<Float>.zero, target = SIMD4<Float>.zero, ring = SIMD4<UInt32>.zero, air = SIMD4<Float>.zero, span = SIMD4<Float>.zero }

    private let device: MTLDevice, landing: MTLComputePipelineState, staining, wiping, showing, glowing, solid, airy: MTLRenderPipelineState, nearer, over: MTLDepthStencilState
    private let lock = NSLock()
    private var waiting: [(GoreThrow, Double)] = [], seed: UInt32 = 1, fresh: [(at: SIMD3<Float>, born: Double, life: Double, reach: Float, colour: UInt32)] = []
    /// Lights of shots and blasts not yet taken by the draw thread, and those it keeps while they last. A light is at most as wide as `wide` and no more than `most` are drawn.
    static let most = 12, wide: Float = 64
    // The rest belongs to the thread that draws.
    private var flying: MTLBuffer?, lying: MTLBuffer?, epoch = 0.0, last = -1e9, until = 0.0, wash: Float = 0, drawnAt: Double?, fade: Float = 0
    private var heads = [0, 0, 0], tails = [0, 0, 0], stainHead = 0, ends: [[(head: Int, at: Double)]] = [[], [], []], view = View()
    // Stains as they lie under the view, each painted once: colour, and when it fell. Rows of the ring that may still land, and until when; when each eighth of the growing ones was last served.
    private var pending: [(at: SIMD3<Float>, born: Double, life: Double, reach: Float, colour: UInt32)] = [], lights: [(at: SIMD3<Float>, born: Double, life: Double, reach: Float, colour: SIMD4<Float>, strength: Float)] = [], shown: [GoreL] = []
    private struct GoreL { var from, colour: SIMD4<Float>; var r: Float; var pad = SIMD3<Float>.zero }
    private var kept: (colour: MTLTexture, birth: MTLTexture)?, paintedAt = 0.0, served = [Double](repeating: 0, count: 8), turn = 0.0, growing = 0.0, base = SIMD2<Float>.zero, soaked = -1, viewWas: (origin: [SIMD2<Int>], from: SIMD2<Int>, span: SIMD2<Int>)?
    /// Where the last picture looked, in projected units: what flies elsewhere is not worth a bit. Guarded by `lock`.
    private var eye: (low: SIMD2<Float>, high: SIMD2<Float>)?
    /// Something to draw, now or soon.
    private(set) var isLive = false
    /// For tests and logs.
    var counts: (bits: [Int], stains: Int) { ((0..<3).map { min(heads[$0] - tails[$0], Self.bits[$0]) }, min(stainHead, Self.stains)) }
    /// Stains in the layer as far as the last finished frame knows, and how many have been painted; guarded by `lock`.
    private var laidDone = 0, paintedTotal = 0, paintedWhole = 0
    var strength: Float { fade }
    var bytes: Int { (flying?.length ?? 0) + (lying?.length ?? 0) }
    var keptBytes: Int { (kept?.colour.allocatedSize ?? 0) + (kept?.birth.allocatedSize ?? 0) }

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws { self.device = device
        landing = try device.makeComputePipelineState(function: EffectPipes.function("goreLand", library)); showing = try EffectPipes.over(device, library, format, "pictureCorner", "goreBlood")
        func layer(_ v: String, _ f: String, blends: Bool) throws -> MTLRenderPipelineState { let d = MTLRenderPipelineDescriptor(); d.vertexFunction = try EffectPipes.function(v, library); d.fragmentFunction = try EffectPipes.function(f, library); let a = d.colorAttachments[0]!, b = d.colorAttachments[1]!; (a.pixelFormat, b.pixelFormat) = (.rgba8Unorm, .rg16Float); (a.isBlendingEnabled, b.isBlendingEnabled) = (blends, blends)
            a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one; a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha; b.rgbBlendOperation = .max; b.alphaBlendOperation = .max; return try device.makeRenderPipelineState(descriptor: d) }
        staining = try layer("goreStainCorner", "goreStain", blends: true); wiping = try layer("goreWipeCorner", "goreWipe", blends: false)
        func pipe(_ v: String, _ f: String, depth: Bool, adds: Bool = false) throws -> MTLRenderPipelineState { let d = MTLRenderPipelineDescriptor(); d.vertexFunction = try EffectPipes.function(v, library); d.fragmentFunction = try EffectPipes.function(f, library)
            let a = d.colorAttachments[0]!; a.pixelFormat = format; a.isBlendingEnabled = true; a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one; a.destinationRGBBlendFactor = adds ? .one : .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = adds ? .one : .oneMinusSourceAlpha
            if depth { d.depthAttachmentPixelFormat = .depth32Float }; return try device.makeRenderPipelineState(descriptor: d) }
        glowing = try pipe("goreGlowCorner", "goreGlow", depth: false, adds: true); solid = try pipe("goreCorner", "goreSolid", depth: true); airy = try pipe("goreCorner", "goreAir", depth: true)
        func state(_ writes: Bool) -> MTLDepthStencilState { let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = .lessEqual; d.isDepthWriteEnabled = writes; return device.makeDepthStencilState(descriptor: d)! }
        (nearer, over) = (state(true), state(false)) }

    /// What happened in one step, drawn from `time` on, spread over `duration`. From any thread.
    public func add(_ bursts: [Burst], at time: Double, over duration: Double, stains: Bool = true, blood: Bool = true) { guard !bursts.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        // Pools that touch in one step become one bigger pool, so a burst of them reads as a soaked patch and not as copies of one blot.
        var merged: [Burst] = []; for b in bursts {
            if !stains || !blood, b.kind == .pool || b.kind == .smear { continue }
            if !blood, b.kind == .spray || b.kind == .stump || b.kind == .drip { continue }
            if b.kind == .pool, let k = merged.firstIndex(where: { $0.kind == .pool && $0.dark == b.dark && abs($0.at.z - b.at.z) < 0.6 && simd_length(SIMD2(($0.at.x - b.at.x) * 5.5, ($0.at.y - b.at.y) * 3.4)) < 15 * ($0.force + b.force) * 0.8 }) {
                let w1 = merged[k].force * merged[k].force, w2 = b.force * b.force, d = simd_length(SIMD2((merged[k].at.x - b.at.x) * 5.5, (merged[k].at.y - b.at.y) * 3.4)) / 5.5; merged[k].at = (merged[k].at * w1 + b.at * w2) / (w1 + w2); merged[k].force = min(4, max(merged[k].force, b.force) + 0.45 * d / 15) } else { merged.append(b) } }
        var made: [(GoreThrow, Double)] = []; for b in merged { seed &+= 0x9E37_79B9; let start = time + duration * Double(seed >> 8 & 0xFFFF) / 65536
            for (var t, delay) in Self.throws(b, seed) {
                if !stains { if t.bit == .lay { continue }; t.ring.w = 0 }
                made.append((t, start + Double(delay)))
            }
        }
        // A siege throws more than anyone can see: every throw of a crowded step gives up the same share.
        // What starts out of sight throws nothing but its stains, and the middle of the picture goes first.
        var want = [0, 0, 0], marks = 0; for i in made.indices { let t = made[i].0; if let eye, t.bit != .tracer { let p = projected(SIMD3(t.at.x, t.at.y, t.at.z) / 36), half = (eye.high - eye.low) / 2, off = simd_abs(p - eye.low - half); if off.x > half.x + 25 || off.y > half.y + 25 { made[i].0.ring.y = 0 } else if made.count > 60, t.bit.ring < 2 { made[i].0.ring.y = min(t.ring.y, max(1, UInt32(Float(t.ring.y) * (1 - 0.6 * min(1, simd_length(off / half)))))) } }
            want[t.bit.ring] += Int(made[i].0.ring.y); marks += Int(t.ring.w) }
        let share = (0..<3).map { min(1, Float(Self.perStep[$0]) / Float(max(1, want[$0]))) }, stain = min(1, Float(Self.stainsPerStep) / Float(max(1, marks)))
        for i in made.indices { let r = made[i].0.bit.ring; seed = seed &* 1_664_525 &+ 1_013_904_223; let luck = Float(seed >> 8) / Float(1 << 24)
            func less(_ n: UInt32, _ s: Float) -> UInt32 { s >= 1 ? n : UInt32(Float(n) * s + luck) }
            made[i].0.ring.y = less(made[i].0.ring.y, share[r]); made[i].0.ring.w = less(made[i].0.ring.w, stain) }
        waiting += made.filter { $0.0.ring.y > 0 || $0.0.ring.w > 0 }; if waiting.count > 1500 { waiting.removeFirst(waiting.count - 1500) }
        // Each burst that lights its surroundings says so once, however many bits it throws.
        for b in bursts { let unit: Float = 36; switch b.kind { case .shot: fresh.append((b.at, time, 0.16, 1.7 * unit, 0xFFD27A))
            case .metal: fresh.append((b.at, time, 0.08, 1.1 * unit, 0xFFD890)); case .blast: let k = 0.8 + 0.3 * min(8, max(0.5, b.force)); fresh.append((b.at, time, 0.176, (3 + 2.4 * k) * unit, 0xFFE2A8)); default: break } }
        if fresh.count > 2000 { fresh.removeFirst(fresh.count - 2000) } }

    func isMoving(_ time: Double) -> Bool { if lock.withLock({ !waiting.isEmpty }) { return true }; return isLive && (time < until || time > last + Self.lasting) }
    /// Bits are gone in seconds anyway. Stains stay: nobody could make them again.
    func sleep() { lock.withLock { waiting = []; fresh = []; eye = nil }; pending = []; lights = []; kept = nil; if stainHead == 0 { forget() } else { flying = nil; tails = heads; ends = [[], [], []]; drawnAt = nil } }
    private func forget() { (flying, lying, heads, tails, stainHead, ends, isLive, wash, fade, drawnAt) = (nil, nil, [0, 0, 0], [0, 0, 0], 0, [[], [], []], false, 0, 0, nil); (kept, laidDone, paintedTotal, paintedWhole, growing) = (nil, 0, 0, 0, 0) }

    /// Lets the newest throws fly and land. Before anything of this frame is drawn. `pixel`: projected units.
    func land(_ c: PassContext, pixel: Float, _ block: FrameArena.Block) {
        let low = SIMD2(c.frame.cam.x, c.frame.cam.y) + SIMD2<Float>(SIMD2(c.frame.origin.x, c.frame.origin.y)) * c.frame.cam.z, eye = (low: low, high: low + SIMD2<Float>(c.viewport) * pixel); let (new, lit) = lock.withLock { defer { waiting = []; fresh = [] }; self.eye = eye; return (waiting, fresh) }; pending += lit; guard isLive || !new.isEmpty else { return }
        if !isLive { epoch = c.time; last = c.time; isLive = true; until = 0 }
        for (t, at) in new { last = max(last, at); let life = Double(t.looks.z); until = max(until, at + (t.bit == .chip ? min(3.2, life) : t.bit == .drop ? 1.9 : life), t.ring.w > 0 ? at + 2.4 + max(Double(t.mark.w), 6) : 0) }
        let x = Float(min(1, max(0, (c.time - last - Self.lasting) / Self.fading))); fade = 1 - x * x * (3 - 2 * x); if fade <= 0 { forget(); return }
        wash += Float(min(0.25, max(0, c.time - (drawnAt ?? c.time)))) * (c.sky.rain + 0.3 * c.sky.snowfall); drawnAt = c.time
        view = View(time: SIMD4(Float(c.time - epoch), wash, fade, c.sky.night), target: SIMD4(Float(c.viewport.x), Float(c.viewport.y), pixel, max(pixel, c.frame.cam.w)), air: SIMD4(c.sky.snow, c.sky.wind.x, c.sky.wind.y, c.sky.wet))
        for r in 0..<3 { while let e = ends[r].first, e.at < c.time { tails[r] = e.head; ends[r].removeFirst() } }
        guard !new.isEmpty else { return }
        if flying == nil { flying = device.makeBuffer(length: Self.bits.reduce(0, +) * Self.bitBytes, options: .storageModePrivate); tails = heads }; if lying == nil { lying = device.makeBuffer(length: Self.stains * Self.stainBytes + Self.patchBytes, options: .storageModeShared)
            if let lying, let b = c.commands.makeBlitCommandEncoder() { b.fill(buffer: lying, range: 0..<lying.length, value: 0); b.endEncoding() } }
        guard let flying, let lying else { return }
        var list: [GoreThrow] = []; list.reserveCapacity(new.count); var room = Self.bits, bed = Self.stains
        for (t, at) in new { var t = t; let r = t.bit.ring, n = t.bit == .lay ? 0 : min(Int(t.ring.y), room[r], Self.perThrow), m = min(Int(t.ring.w), bed, Self.perThrow); guard n + m > 0 else { continue }
            if m > 0 { growing = max(growing, at + 18) }
            room[r] -= n; bed -= m; t.at.w = Float(at - epoch); t.ring = SIMD4(UInt32(heads[r] % Self.bits[r]), UInt32(n), UInt32(stainHead % Self.stains), UInt32(m)); heads[r] += n; stainHead += m
            if n > 0 { ends[r].append((heads[r], at + Double(max(t.looks.z, t.bit == .drop ? 1.9 : 0)))); tails[r] = max(tails[r], heads[r] - Self.bits[r]) }; list.append(t) }
        guard !list.isEmpty, let e = c.commands.compute("gore land") else { return }
        var F = c.frame; let l = block.put(list); e.setComputePipelineState(landing); c.use(e); e.setBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setBuffer(c.scene, offset: c.sceneOffset, index: 1); e.setBuffer(flying, offset: 0, index: 2); e.setBuffer(lying, offset: 0, index: 3)
        e.setBuffer(l.0, offset: l.1, index: 4); e.setBuffer(lying, offset: Self.stains * Self.stainBytes, index: 6); e.setBytes(&view, length: MemoryLayout<View>.stride, index: 5); e.dispatchThreads(MTLSize(width: Self.perThrow, height: list.count, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1)); e.endEncoding()
        let at = Self.stains * Self.stainBytes + 4096 * 4, done = lying
        c.commands.addCompletedHandler { [weak self] _ in let p = done.contents().advanced(by: at).assumingMemoryBound(to: UInt32.self).pointee; self?.lock.withLock { self?.laidDone = max(self?.laidDone ?? 0, Int(p)) } } }

    private func bind(_ c: PassContext, _ e: MTLRenderCommandEncoder, _ table: SkyTable) { c.use(e); var F = c.frame
        e.setVertexBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setFragmentBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setVertexBuffer(c.scene, offset: c.sceneOffset, index: 1); e.setFragmentBuffer(c.scene, offset: c.sceneOffset, index: 1)
        for (i, b) in [(c.rays, 0), (c.layer, 0), (c.tiles, c.tilesOffset)].enumerated() { e.setVertexBuffer(b.0, offset: b.1, index: i + 5); e.setFragmentBuffer(b.0, offset: b.1, index: i + 5) }
        table.values.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 13); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 13) } }
    private func quads(_ e: MTLRenderCommandEncoder, _ pipe: MTLRenderPipelineState, base: Int, of size: Int, from: Int, count: Int) { guard count > 0 else { return }; view.ring = SIMD4(UInt32(base), UInt32(size), UInt32(from % size), UInt32(count))
        e.setRenderPipelineState(pipe); e.setVertexBytes(&view, length: MemoryLayout<View>.stride, index: 4); e.setFragmentBytes(&view, length: MemoryLayout<View>.stride, index: 4); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count) }
    /// With the whole town in view a drop is far less than a pixel: only flashes and smoke are worth drawing.
    private var isFar: Bool { view.target.z > 5.5 / 36 * 4 }
    private func quads(_ e: MTLRenderCommandEncoder, _ pipe: MTLRenderPipelineState, ring r: Int) { let n = counts.bits[r]; quads(e, pipe, base: Self.bits[..<r].reduce(0, +), of: Self.bits[r], from: heads[r] - n, count: n) }

    /// Paints what landed since the last frame into the kept layer, and everything that lies on tiles that were traced anew. `size`: samples of the torus the layer lies on, `from..<to` those under the view.
    func keep(_ c: PassContext, size: SIMD2<Int>, from: SIMD2<Int>, to: SIMD2<Int>, traced: [SIMD2<Int>], anew: Bool, _ block: FrameArena.Block) { guard isLive, let lying, stainHead > 0 else { return }
        let written = Int(lying.contents().advanced(by: Self.stains * Self.stainBytes + 4096 * 4).assumingMemoryBound(to: UInt32.self).pointee)
        let side = Int(c.frame.origin.z), w = size.x / side, h = size.y / side, now = Float(c.time - epoch), snow = Int(c.sky.snow * 8); let lapped = written > Self.stains && written - paintedWhole >= 200; var all = anew || lapped || kept == nil || kept!.colour.width != w || kept!.colour.height != h || snow != soaked || now - base.x > 1200 || wash - base.y > 1200
        if kept == nil || kept!.colour.width != w || kept!.colour.height != h { func made(_ f: MTLPixelFormat) -> MTLTexture? { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private; return device.makeTexture(descriptor: d) }
            guard let a = made(.rgba8Unorm), let b = made(.rg16Float) else { kept = nil; return }; kept = (a, b); all = true }
        // The counter is read directly: the GPU has written the marks this render pass will read, even if the handler has not run yet.
        // The view lies on the torus in pieces; all of them paint the same torus-sized layer. When the pieces or the view jump, everything is painted again.
        let a = SIMD2(from.x >> 4, from.y >> 4) &* 16, b = (SIMD2(to.x + 15, to.y + 15) / 16) &* 16
        var pieces: [(origin: SIMD2<Int>, lo: SIMD2<Int>, hi: SIMD2<Int>, frame: FrameConstants)] = []
        for y in a.y / size.y...(b.y - 1) / size.y { for x in a.x / size.x...(b.x - 1) / size.x { let origin = SIMD2(x, y) &* size, lo = pointwiseMax(a, origin) &- origin, hi = pointwiseMin(b, origin &+ size) &- origin; guard hi.x > lo.x, hi.y > lo.y else { continue }
            var F = c.frame; F.origin.x = Int32(origin.x); F.origin.y = Int32(origin.y); pieces.append((origin, lo, hi, F)) } }
        let origins = pieces.map(\.origin); if let was = viewWas, was.origin != origins || abs(from.x - was.from.x) > was.span.x / 2 || abs(from.y - was.from.y) > was.span.y / 2 { all = true }; viewWas = (origins, from, to &- from)
        let total = max(lock.withLock { laidDone }, written), coming = min(256, max(0, stainHead - total)), new = all ? 0 : min(Self.stains, max(0, total - paintedTotal)), before = paintedAt, stale = all ? [] : traced; paintedAt = c.time
        // What spreads is served in turns, eight in a quarter of a second.
        var turns: [(Int, Double)] = []; if !all, before < growing { turn += min(8, max(0, (c.time - before) * 32)); if c.time >= growing { turn = 8 }; while turn >= 1 { turn -= 1; let k = served.indices.min { served[$0] < served[$1] }!; turns.append((k, served[k])); served[k] = c.time } }
        guard all || !stale.isEmpty || new > 0 || !turns.isEmpty, let kept else { return }
        if all { paintedWhole = total; (base, soaked, served) = (SIMD2(now - 200, wash - 200), snow, .init(repeating: c.time, count: 8)) }; paintedTotal = total
        let d = MTLRenderPassDescriptor(); for (i, t) in [kept.colour, kept.birth].enumerated() { d.colorAttachments[i].texture = t; d.colorAttachments[i].loadAction = all ? .clear : .load; d.colorAttachments[i].storeAction = .store }
        guard let e = c.commands.render("gore keep", d) else { return }
        // The view lies on the torus in up to four pieces; all of them paint the same torus-sized layer.
        var see = view; see.target.x = Float(w); see.target.y = Float(h)
        func use(_ p: (origin: SIMD2<Int>, lo: SIMD2<Int>, hi: SIMD2<Int>, frame: FrameConstants)) { var F = p.frame; e.setVertexBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setFragmentBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setScissorRect(MTLScissorRect(x: p.lo.x / side, y: p.lo.y / side, width: (p.hi.x - p.lo.x) / side, height: (p.hi.y - p.lo.y) / side)) }
        func paint(_ mode: Float, since: Double, group: Int = 0, count: Int) { guard count > 0 else { return }; see.span = SIMD4(Float(since - epoch), base.x, base.y, mode); see.ring = SIMD4(UInt32(total) % 8000, UInt32(Self.stains), UInt32(group), UInt32(count)); e.setVertexBuffer(lying, offset: 0, index: 3)
            e.setVertexBytes(&see, length: MemoryLayout<View>.stride, index: 4); e.setFragmentBytes(&see, length: MemoryLayout<View>.stride, index: 4); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count) }
        let lain = min(total, Self.stains); func turnsNow() { let at = served.map { Float($0 - epoch) }; e.setVertexBytes(at, length: 32, index: 6) }; turnsNow()
        func everything() { paint(2, since: c.time, count: lain); paint(3, since: c.time, count: coming) }
        e.setFragmentBuffer(c.scene, offset: c.sceneOffset, index: 1); e.setFragmentBuffer(c.rays, offset: 0, index: 5); c.use(e); e.setRenderPipelineState(staining)
        for p in pieces { use(p); if all { everything(); continue }; paint(0, since: before, count: new); for (k, since) in turns { paint(1, since: since, group: k, count: Self.stains / 8) } }
        // A tile traced anew starts afresh: wiped and painted with everything that lies on it. Only as part of the piece it is in: in another piece the same tile stands for a place a whole torus away, and the blood shed there would fill it up to its four straight edges.
        let tiles = size / 16, tw = max(1, 16 / side)
        for t in stale { guard let p = pieces.first(where: { let at = t &* 16 &- $0.origin; return at.x >= $0.lo.x && at.y >= $0.lo.y && at.x < $0.hi.x && at.y < $0.hi.y }) else { continue }; let tx = ((t.x % tiles.x + tiles.x) % tiles.x) * tw, ty = ((t.y % tiles.y + tiles.y) % tiles.y) * tw
            e.setScissorRect(MTLScissorRect(x: tx, y: ty, width: tw, height: tw)); e.setRenderPipelineState(wiping); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4); e.setRenderPipelineState(staining)
            var F = p.frame; e.setVertexBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setFragmentBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); everything() }
        e.endEncoding() }
    /// The stains and the light of shots, on the lit picture and the water, under the people.
    func paint(_ c: PassContext, _ e: MTLRenderCommandEncoder, _ table: SkyTable) { guard isLive else { return }; bind(c, e, table)
        if let kept, stainHead > 0 { view.span = SIMD4(0, base.x, base.y, 0); e.setRenderPipelineState(showing); e.setFragmentBytes(&view, length: MemoryLayout<View>.stride, index: 4); e.setFragmentTexture(kept.colour, index: 0); e.setFragmentTexture(kept.birth, index: 1); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        // Lights: what started together near one another is one light; the nearest to the middle of the picture are drawn.
        if !pending.isEmpty { lights += pending.map { (at: $0.at, born: $0.born, life: $0.life, reach: $0.reach, colour: rgb($0.colour), strength: 1) }; pending = [] }
        lights.removeAll { c.time - $0.born >= $0.life * 1.6 || c.time < $0.born - 0.05 }; var groups: [(at: SIMD3<Float>, born: Double, life: Double, reach: Float, colour: SIMD4<Float>, strength: Float)] = []
        // Shots at about the same moment whose lights touch become one light: one read of the ground instead of several over the same pixels.
        for l in lights.sorted(by: { $0.born < $1.born }) { if let k = groups.firstIndex(where: { let gap = l.born - $0.born; return gap > -0.05 && gap < 0.12 && simd_distance($0.at, l.at) < ($0.reach + l.reach) * 0.75 / 36 }) { let s = groups[k].strength + 0.7, w = 0.7 / s, d = simd_distance(groups[k].at, l.at) * 36, r = max(groups[k].reach, l.reach); groups[k] = (groups[k].at * (1 - w) + l.at * w, min(groups[k].born, l.born), max(groups[k].life, l.life), min(Self.wide, max(r, d + r * 0.5)), groups[k].colour + l.colour * w, min(3, s)) } else { groups.append(l) } }
        let mid = SIMD2<Float>(Float(c.viewport.x) / 2, Float(c.viewport.y) / 2), reach = Float(c.viewport.x) / 2, px = Float(c.frame.cam.z) / max(Float(1), c.frame.look.z)
        var shownLights: [(score: Float, light: GoreL)] = []
        for g in groups { let age = c.time - g.born, left = Float(1 - age / (g.life * 1.6)); if left <= 0 { continue }
            let off = projected(g.at * 36) - mid, score = simd_length(off) - g.reach * px * 0.3; if score > reach + 400 { continue }
            let far = 1 + 1.4 * min(1, max(0, (view.target.z - 0.42) / 0.2))
            shownLights.append((score, GoreL(from: SIMD4(g.at * 36, 0), colour: g.colour * (left * min(2.2, g.strength) * (1 + 0.4 * (far - 1))), r: min(Self.wide, g.reach * far)))) }
        shownLights.sort { $0.score < $1.score }; shown = shownLights.prefix(Self.most).map(\.light)
        if !shown.isEmpty { e.setRenderPipelineState(glowing); e.setVertexBytes(&view, length: MemoryLayout<View>.stride, index: 4); shown.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }; e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: shown.count) } }
    private func rgb(_ c: UInt32) -> SIMD4<Float> { SIMD4(Float(c >> 16 & 255), Float(c >> 8 & 255), Float(c & 255), 1) }
    /// Everything in the air, among the people and tested against them.
    func fly(_ c: PassContext, _ e: MTLRenderCommandEncoder, _ table: SkyTable) { guard isLive, let flying, counts.bits.contains(where: { $0 > 0 }) else { return }; bind(c, e, table); e.setVertexBuffer(flying, offset: 0, index: 3)
        if !isFar { e.setDepthStencilState(nearer); quads(e, solid, ring: 0); quads(e, solid, ring: 1) }; e.setDepthStencilState(over); quads(e, airy, ring: 2) }
}

// MARK: - What a burst is made of
extension Gore {
    /// The throws of one burst and when each starts. Sizes in texels, 36 to a unit.
    static func `throws`(_ b: Burst, _ seed: UInt32) -> [(GoreThrow, Float)] {
        var out: [(GoreThrow, Float)] = []; let unit: Float = 36, up = SIMD3<Float>(0, 0, 1), length = simd_length(b.along), way = length > 1e-4 ? b.along / length : .zero, k = min(1.7, max(0.5, b.force)), blood = b.dark ? Burst.black : Burst.red
        typealias T = GoreThrow
        func put(_ bit: T.Bit, _ n: Float, _ dir: SIMD3<Float>, _ speed: Float, spread: Float, size: (Float, Float) = (1, 1), life: Float = 1.8, last: Float = 7, _ colours: (UInt32, UInt32), stains: Int = 0, _ mark: T.Mark = .none, _ m: SIMD4<Float> = .zero, flags: UInt32 = 0, lift: Float = 0, delay: Float = 0) {
            let s = seed &+ UInt32(out.count) &* 0x6C07_8965, count = UInt32(max(0, min(Float(perThrow), n.rounded())))
            // Gravity is given in units; sizes and the reach of light already count in texels.
            out.append((T(at: SIMD4((b.at + b.normal * lift) * unit, 0), along: SIMD4(dir, speed * unit), normal: SIMD4(b.normal, spread), looks: SIMD4(size.0, size.1, life, bit.ring < 2 ? last * unit : last),
                          ring: SIMD4(0, count, 0, UInt32(stains)), what: SIMD4(bit.rawValue | mark.rawValue << 8 | flags, colours.0, colours.1, s), mark: m), delay)) }
        func puff(_ n: Float, _ dir: SIMD3<Float>, _ speed: Float, spread: Float, _ from: Float, _ to: Float, life: Float, rise: Float = 0.2, drag: Float = 3, _ colours: (UInt32, UInt32), flags: UInt32 = 0, lift: Float = 0, delay: Float = 0, fire: Bool = false) {
            put(fire ? .fire : .puff, n, dir, speed, spread: spread, size: (from, from * 1.3), life: life, last: to, colours, .none, SIMD4(rise * unit, drag, 0, 0), flags: flags, lift: lift, delay: delay) }
        func lay(_ mark: T.Mark, _ low: Float, _ high: Float, stretch: Float = 0, grow: Float = 0, _ dir: SIMD3<Float>, _ colours: (UInt32, UInt32), lift: Float = 0.15, delay: Float = 0) { put(.lay, 0, dir, 1, spread: 0, life: 0, colours, stains: 1, mark, SIMD4(low, high, stretch, grow), lift: lift, delay: delay) }
        let chips: (UInt32, UInt32) = (0x9A9184, 0x6F6960), dust: (UInt32, UInt32) = (0xBDB3A2, 0x9C9284)
        switch b.kind {
        case .spray:
            put(.drop, 15 * k, way + up * 0.22, 3.6 * k, spread: 0.38, size: (1, 2.6), blood, stains: 1, .spatter, SIMD4(6 * k, 11 * k, 1, 0))
            put(.drop, 5 * k, -way + up * 0.5, 1.7, spread: 0.6, size: (1, 2), blood, stains: 1, .drop, SIMD4(1.4, 2.8, 0.3, 0))
            puff(2, way, 1.3 * k, spread: 0.3, 2.2, 6 * k, life: 0.3, rise: -0.3, blood)
        case .stump:
            for p in 0..<5 { let f = Float(p); put(.drop, 11 - f, way * 0.5 + up * (0.9 - 0.12 * f), (3.4 - 0.5 * f) * k, spread: 0.28, size: (1.2, 3), blood, stains: p < 3 ? 1 : 0, .spatter, SIMD4(6, 11, 1, 0), delay: 0.21 * f) }
            put(.chip, 3, way + up, 2.4 * k, spread: 0.6, size: (1.6, 3), life: 20, last: 8, (0x8C1018, b.dark ? 0x3A0A14 : 0xC9B49A), stains: 2, .drop, SIMD4(2, 4, 0.2, 0))
            puff(3, up, 1, spread: 0.7, 3, 8, life: 0.35, rise: -0.3, blood)
        case .pool: lay(.pool, 11 * k, 19 * k, grow: 12, -up, blood)
        case .smear: lay(.smear, 2.2, 3.6, stretch: length * unit, -up, blood); out[0].0.normal = SIMD4(way, 0)
        case .drip: put(.drop, 2, -up, 0.6, spread: 0.7, size: (1, 2), blood, stains: 1, .drop, SIMD4(1.2, 2.6, 0.2, 0))
        case .shot:
            put(.flash, 1, way, 0, spread: 0, size: (3.4, 4.8), life: 0.1, last: 2.7 * unit, (0xFFD27A, 0xFFD27A)); if length > 0.8 { put(.tracer, 1, way, 60, spread: 0, size: (1.4, 1.4), life: length / 60, (0xFFF0B4, 0xFFF0B4)) }
            puff(1, way + up * 0.2, 1.1, spread: 0.3, 1.8, 6, life: 1.1, rise: 0.35, (0xD6D2CA, 0xB4B0AA))
        case .casing: put(.chip, 1, way, length, spread: 0.12, size: (1.1, 1.5), life: 18, last: 8, (0xE2B34C, 0xB07F2C))
        case .stone: put(.chip, 5 * k, b.normal + up * 0.3, 2.6, spread: 0.75, size: (1, 2.4), life: 6, last: 8, chips, flags: T.borrows, lift: 0.05); puff(2, b.normal, 1.3, spread: 0.5, 2, 8, life: 0.75, rise: 0.15, dust, lift: 0.05); lay(.pock, 1.2, 3.4, -b.normal, (0x26221F, 0x26221F), lift: 0.12)
        case .wood: put(.chip, 6 * k, b.normal + up * 0.4, 2.8, spread: 0.8, size: (1, 2.6), life: 8, last: 7, (0xC79A5C, 0x8E6535), lift: 0.05); puff(1, b.normal, 0.9, spread: 0.4, 1.5, 5, life: 0.5, (0xC9A97C, 0xB08E60), lift: 0.05); lay(.pock, 1.0, 2.8, -b.normal, (0x2A1B10, 0x2A1B10), lift: 0.12)
        case .metal: let back = way - 2 * simd_dot(way, b.normal) * b.normal
            put(.spark, 8 * k, b.normal * 0.6 + back, 4.2, spread: 0.6, size: (1, 1.4), life: 0.45, last: 7, (0xFFE08A, 0xFFAE42), lift: 0.05); put(.flash, 1, .zero, 0, spread: 0, size: (1.6, 2.2), life: 0.05, last: 1.1 * unit, (0xFFD890, 0xFFD890), lift: 0.06)
            if seed & 3 == 0 { put(.tracer, 1, back + up * 0.2, 60, spread: 0.2, size: (1, 1), life: 0.09, (0xFFDD90, 0xFFDD90), lift: 0.05) }; lay(.pock, 1, 1.8, -b.normal, (0x1C2026, 0x1C2026), lift: 0.12)
        case .glass: put(.chip, 9 * k, b.normal + way * 0.4, 2.2, spread: 0.8, size: (0.8, 2), life: 12, last: 8, (0xD6EEF6, 0x8DB6C8), lift: 0.05); lay(.pock, 1.4, 2.4, -b.normal, (0x101820, 0x101820), lift: 0.12)
        case .soil: put(.drop, 9 * k, up + b.normal * 0.4 - way * 0.3, 2.9, spread: 0.45, size: (1, 2.4), (0x6A5236, 0x44351F), lift: 0.03); puff(1, up, 1.2, spread: 0.3, 2, 7, life: 0.7, (0x9A8566, 0x7C6A4C), lift: 0.05)
        case .water: put(.drop, 11 * k, up, 3, spread: 0.32, size: (1, 2.2), (0xE8F6FF, 0x9CC8DC), lift: 0.05); puff(1, up, 1.4, spread: 0.2, 1.6, 5, life: 0.4, rise: -0.5, (0xEAF6FC, 0xEAF6FC), lift: 0.05)
        case .dust: let n = 2 + 2 * k; puff(n, b.normal, 1.1, spread: 0.9, 3 * k, 10 * k, life: 1.1, rise: 0.25, dust, lift: 0.05); put(.chip, 5 * k, b.normal + up * 0.4, 2.4, spread: 0.9, size: (1, 3), life: 8, last: 8, chips, flags: T.borrows, lift: 0.06)
        case .blast: let r = 0.8 + 0.3 * min(8, max(0.5, b.force)), soot: (UInt32, UInt32) = (0x2B2826, 0x4C4743)
            put(.flash, 1, .zero, 0, spread: 0, size: (9 * r, 9 * r), life: 0.11, last: (3 + 2.4 * r) * unit, (0xFFE2A8, 0xFFE2A8), lift: 0.3)
            puff(9, up * 0.5, 2.3 * r, spread: 1, 5 * r, 13 * r, life: 0.6, rise: 1.4, drag: 5, soot, lift: 0.25, fire: true); puff(4, up, 2 * r, spread: 0.5, 4 * r, 10 * r, life: 0.85, rise: 1.6, drag: 4, soot, lift: 0.4, delay: 0.06, fire: true)
            puff(9, up, 1.3 * r, spread: 0.8, 6 * r, 17 * r, life: 3.6, rise: 1.0, drag: 2, soot, lift: 0.4, delay: 0.18); puff(14, .zero, 4.6 * r, spread: 1, 3 * r, 9 * r, life: 0.95, rise: 0.1, drag: 4.5, dust, flags: T.flat, lift: 0.12)
            put(.chip, 16, up * 0.9, 3.6 * r, spread: 0.9, size: (1.2, 3.6), life: 25, last: 8, chips, flags: T.borrows, lift: 0.15); put(.spark, 18, up * 0.6, 4.6 * r, spread: 1, size: (1, 1.6), life: 1, last: 6, (0xFFC04A, 0xFF7A26), lift: 0.2); lay(.scorch, 20 * r, 26 * r, -up, (0x17130F, 0x17130F), lift: 0.4) }
        return out }
}

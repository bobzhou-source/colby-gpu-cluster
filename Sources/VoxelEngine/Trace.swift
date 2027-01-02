import CoreGraphics
import Foundation
import Metal
import simd

/// Shaders ship as source: Layout.h first, then every world shader, compiled once per launch. Ink has its own library.
enum ShaderSource {
    static func world(_ folder: URL? = nil) throws -> String {
        guard let root = folder ?? EngineShaders.folder else { throw CocoaError(.fileNoSuchFile) }; let files = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".metal") && $0 != "Ink.metal" }.sorted()
        var text = try (["Layout.h"] + files).map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n").replacingOccurrences(of: "#include \"Layout.h\"", with: "")
        // Without the water pass, water shows its bed with a little haze.
        if !files.contains("Water.metal") { text += "\nfloat3 waterColour(Ray r, float3 bed, float3 mirrored, float3 light, uint2 P, constant Frame& F, device const Scene& S, float4 air, float winter) { return mix(bed, mirrored, 0.2); }\n" }
        return text }
}

/// Instances and lamps sorted by where they fall on the projected plane, for one window of it. Built off the drawing thread.
/// Levels of detail do not matter here, so a list serves every zoom that its window covers.
final class ViewBins { let low: SIMD2<Float>, high: SIMD2<Float>, size: Float, columns, rows: Int, start, list, near: MTLBuffer
    struct Entry { let slot: Int, box: Extent, casts: Bool }
    init(_ device: MTLDevice, _ entries: [Entry], low l: SIMD2<Float>, high h: SIMD2<Float>, size s: Float) { (low, high, size) = (l, h, s); columns = max(1, Int(((h.x - l.x) / s).rounded(.up))); rows = max(1, Int(((h.y - l.y) / s).rounded(.up)))
        var cells = [[(UInt32, Float)]](repeating: [], count: columns * rows); for e in entries { Self.span(e.box, l, s, columns, rows) { cells[$0].append((UInt32(e.slot), $1)) } }
        var a: [UInt32] = [0], b: [UInt32] = [], c: [Float] = []; a.reserveCapacity(cells.count + 1)
        for k in cells { for e in k.sorted(by: { $0.1 > $1.1 }) { b.append(e.0); c.append(e.1) }; a.append(UInt32(b.count)) }
        (start, list, near) = (device.buffer(a), device.buffer(b), device.buffer(c)) }
    /// Cells a box can be seen in, with the nearest place on the ray it can reach there.
    static func span(_ e: Extent, _ low: SIMD2<Float>, _ size: Float, _ columns: Int, _ rows: Int, _ visit: (Int, Float) -> Void) { let r = e.projected, rise: Float = 2 * 3.4 / 5.5
        let x0 = max(0, Int(((r.low.x - low.x) / size).rounded(.down))), x1 = min(columns - 1, Int(((r.high.x - low.x) / size).rounded(.down))), y0 = max(0, Int(((r.low.y - low.y) / size).rounded(.down))), y1 = min(rows - 1, Int(((r.high.y - low.y) / size).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 { for x in x0...x1 { let a0 = (low.x + Float(x) * size - 250) / 5.5 * 18, a1 = a0 + size / 5.5 * 18, b0 = (low.y + Float(y) * size - 30) / 3.4 * 18, b1 = b0 + size / 3.4 * 18
            let near = min(e.high.x - (a0 + b0), e.high.y - (b0 - a1), e.high.z / rise), far = max(e.low.x - (a1 + b1), e.low.y - (b1 - a0), e.low.z / rise); if near >= far { visit(y * columns + x, near) } } } }
    func covers(_ l: SIMD2<Float>, _ h: SIMD2<Float>) -> Bool { all(l .>= low) && all(h .<= high) }
}
/// Instances sorted by where they cross the ground along two fixed directions: toward the sun, and along a mirrored view ray.
final class DirectionCells { static let side = 128; let origin: SIMD2<Float>, cell: Float, lean: SIMD2<Float>, sunStart, sunList, mirrorStart, mirrorList: MTLBuffer
    init(_ device: MTLDevice, _ entries: [ViewBins.Entry], lean l: SIMD2<Float>) { var all = Extent(); for e in entries { all.add(e.box) }; if all.isEmpty { all = Extent(low: .zero, high: .one) }
        origin = all.low.xy - 720; cell = max(all.high.x - all.low.x, all.high.y - all.low.y, 1) / Float(Self.side) + 1440 / Float(Self.side); lean = l; let origin = origin, cell = cell
        func sort(_ s: SIMD2<Float>, _ keep: (ViewBins.Entry) -> Bool) -> (MTLBuffer, MTLBuffer) { var cells = [[ViewBins.Entry]](repeating: [], count: Self.side * Self.side)
            for e in entries where keep(e) { var a = SIMD2<Float>(repeating: .infinity), b = -a; for z in [e.box.low.z, e.box.high.z] { a = simd_min(a, e.box.low.xy - s * z); b = simd_max(b, e.box.high.xy - s * z) }
                func c(_ v: Float) -> Int { max(0, min(Self.side - 1, Int((v / cell).rounded(.down)))) }; for y in c(a.y - origin.y)...c(b.y - origin.y) { for x in c(a.x - origin.x)...c(b.x - origin.x) { cells[y * Self.side + x].append(e) } } }
            var start: [UInt32] = [0], list: [UInt32] = []; for c in cells { list += c.sorted { $0.box.high.z > $1.box.high.z }.map { UInt32($0.slot) }; start.append(UInt32(list.count)) }; return (device.buffer(start), device.buffer(list)) }
        (sunStart, sunList) = sort(-l) { $0.casts } // toward the sun is against the shadow's lean
        (mirrorStart, mirrorList) = sort(SIMD2(repeating: -5.5 / 6.8)) { _ in true } }
}
extension MTLDevice { func buffer<T>(_ a: [T]) -> MTLBuffer { a.withUnsafeBytes { $0.isEmpty ? makeBuffer(length: 256)! : makeBuffer(bytes: $0.baseAddress!, length: $0.count)! } } }

/// Per-frame data written by the CPU. A frame gets its own block, which returns when the GPU has finished with it.
final class FrameArena: @unchecked Sendable { let device: MTLDevice; private var idle: [MTLBuffer] = []; private let lock = NSLock()
    init(_ d: MTLDevice) { device = d }
    final class Block { var buffer: MTLBuffer, used = 0, extra: [MTLBuffer] = []; init(_ b: MTLBuffer) { buffer = b }
        func put<T>(_ a: [T]) -> (MTLBuffer, Int) { a.withUnsafeBytes { let n = max(16, $0.count); if used + n > buffer.length { let b = buffer.device.makeBuffer(length: max(n, 1 << 16))!; if !$0.isEmpty { memcpy(b.contents(), $0.baseAddress!, $0.count) }; extra.append(b); return (b, 0) }
            let at = used; if !$0.isEmpty { memcpy(buffer.contents() + at, $0.baseAddress!, $0.count) }; used = (at + n + 255) & ~255; return (buffer, at) } } }
    func block() -> Block { Block(lock.withLock { idle.popLast() } ?? device.makeBuffer(length: 1 << 20)!) }
    func give(_ b: Block) { lock.withLock { if idle.count < 3 { idle.append(b.buffer) } } }
    func empty() { lock.withLock { idle = [] } }
    var bytes: Int { lock.withLock { idle.reduce(0) { $0 + $1.length } } }
}

/// The view as a lattice of samples. The lattice is fixed to the projected plane, so a pan keeps every address.
struct View: Equatable { var sample: Float, lattice: Float, side: Int, zoom: Float, origin = SIMD2<Int>.zero, size = SIMD2<Int>.zero // size in samples
    static let base = SIMD2<Float>(-4096, -4096)
    /// Four rays per pixel where a pixel holds many texels, one ray on art-pixel centres where texels are visible.
    init(_ c: Camera) { let pixel = Float(1 / (c.scale * c.displayScale)), texel = Float(5.5 / 36) / pixel // device pixels per texel
        let smooth = texel < 0.5; side = smooth ? 2 : 1; zoom = Float(c.scale); sample = pixel / Float(side); lattice = smooth ? 0 : Float(5.5 / 36) * (texel >= 0.9 ? 1 : 2)
        let corner = SIMD2(Float(-c.translation.width / c.scale), Float(-c.translation.height / c.scale)), w = Int((c.viewport.width * c.displayScale).rounded()), h = Int((c.viewport.height * c.displayScale).rounded())
        origin = SIMD2(Int(((corner.x - Self.base.x) / pixel).rounded()), Int(((corner.y - Self.base.y) / pixel).rounded())) &* side; size = SIMD2(w, h) &* side }
    /// Traced samples: a little beyond the view. The sharpened picture reads one pixel past its edge, and the outline there looks up to eight samples further.
    static let rim = 12
    var from: SIMD2<Int> { origin &- Self.rim }
    var to: SIMD2<Int> { origin &+ size &+ Self.rim }
    var torus: SIMD2<Int> { SIMD2((size.x + 2 * Self.rim + 31) / 16 * 16, (size.y + 2 * Self.rim + 31) / 16 * 16) }
    var low: SIMD2<Float> { Self.base + SIMD2<Float>(origin) * sample }
    var high: SIMD2<Float> { low + SIMD2<Float>(size) * sample }
    var texelsPerSample: Float { sample * 36 / 5.5 }
    func samples(_ r: (low: SIMD2<Float>, high: SIMD2<Float>)) -> (SIMD2<Int>, SIMD2<Int>) { let pad = lattice > 0 ? Int((lattice / sample).rounded(.up)) + 1 : 2, a = (r.low - Self.base) / sample, b = (r.high - Self.base) / sample
        return (SIMD2(Int(a.x.rounded(.down)) - pad, Int(a.y.rounded(.down)) - pad), SIMD2(Int(b.x.rounded(.up)) + pad, Int(b.y.rounded(.up)) + pad)) }
}

public final class EngineRenderer: VoxelRenderer {
    private enum Need { static let trace: UInt8 = 1, sun: UInt8 = 2, light: UInt8 = 4, bare: UInt8 = 8, now: UInt8 = 16 } // bare: no picture at all yet; now: something would be missing if it had to wait
    let device: MTLDevice, world: World, store: BrickStore; public var query: any WorldQuery { answers }; public let crowd: CrowdSteps
    /// Blood, shots and blasts. Whoever steps the simulation tells it what happened.
    public let gore: Gore
    private let answers: EngineQuery, water: WaterPass, volumes: VolumesPass, crowdPass: CrowdPass; var passes: [EnginePass] = []
    private let pipes: [String: MTLComputePipelineState], over: MTLRenderPipelineState, arena: FrameArena, builder = DispatchQueue(label: "voxel.lists", qos: .userInitiated), lock = NSLock()
    // The kept surface and its lit picture.
    private var view: View?, rays, spare, layer: MTLBuffer?, picture, bolt: MTLTexture?, torus = SIMD2<Int>.zero, needs: [UInt8] = [], moverTiles: [SIMD2<Int>] = []
    // Lists: one for the whole world, one near the view. `settling` slots join the kept surface when lists that hold them arrive.
    private struct Lists { var wide, near: ViewBins?, cells: DirectionCells? }
    private var lists = Lists(), building = false, listedAt = -1.0; private nonisolated(unsafe) var arrived: (Lists, [Int: Double], Int)?
    private var lampRuns: (start: MTLBuffer, lamps: MTLBuffer, bins: ObjectIdentifier)?, land: GroundCopies, landStale = false
    private let veiling: GroundPass
    /// Coloured zones, borders and the brush over the land; nil draws nothing.
    public var veil: GroundVeil? {
        get { veiling.veil }
        set {
            // On the map, quiet the ground fire along with the ground, before drawing the figures.
            if (veiling.veil == nil) != (newValue == nil) { passes.swapAt(1, 2) }
            veiling.veil = newValue
        }
    }
    private nonisolated(unsafe) var lastGPU = 0.0, perTile = 0.004, fixed = 1.5
    private var levelsFor: (View, Int)?, again = false
    /// Changes whose tiles are still to be marked. Until then those tiles keep their last picture.
    private var marks: [(box: Extent, relit: Bool)] = []
    /// What each long chore may take of a frame, in milliseconds, when frames must not block.
    var chore = 4.0
    // The store is told what to keep on a thread of its own, because it may have to wait for a loader. `kept` counts the frames in which every body had its level.
    private let keeper = DispatchQueue(label: "voxel.keep", qos: .userInitiated); private nonisolated(unsafe) var keeping = false; private var kept = 0
    private var unsharp = false, stirred = false, described = false, roomy = 0
    /// Work done since launch, for tests and tools: list builds, and tiles traced, given sun, lit, and drawn over by movers.
    private(set) var tally = (lists: 0, traced: 0, sunned: 0, lit: 0, movers: 0)
    private lazy var blank: MTLTexture = { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: 1, height: 1, mipmapped: false); d.usage = .shaderRead; return device.makeTexture(descriptor: d)! }()
    public var ground: GroundInk? { didSet {
        if let g = ground, let o = oldValue, let r = g.changed, g.origin == o.origin, g.texelsPerUnit == o.texelsPerUnit { world.changes.inked.append(r.insetBy(dx: -1 / g.texelsPerUnit, dy: -1 / g.texelsPerUnit)) } else { world.changes.ink = true } } }
    public static let format = MTLPixelFormat.bgra8Unorm

    init(device: MTLDevice, store: BrickStore, library: MTLLibrary? = nil) throws { self.device = device; self.store = store; world = World(store); arena = FrameArena(device); land = GroundCopies(device)
        let lib = try library ?? device.makeLibrary(source: ShaderSource.world(), options: nil); var p: [String: MTLComputePipelineState] = [:]; for n in ["traceView", "traceSun", "traceMovers", "reproject", "confirmSky", "lightTiles"] { p[n] = try device.makeComputePipelineState(function: lib.makeFunction(name: n)!) }; pipes = p
        let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: "pictureCorner"); d.fragmentFunction = lib.makeFunction(name: "pictureOver"); let c = d.colorAttachments[0]!; c.pixelFormat = Self.format; c.isBlendingEnabled = true; c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        over = try device.makeRenderPipelineState(descriptor: d); answers = EngineQuery(store); volumes = try VolumesPass(device: device, library: lib, format: Self.format)
        crowdPass = try CrowdPass(device: device, library: lib, format: Self.format); crowd = crowdPass.steps; gore = try Gore(device: device, library: lib, format: Self.format)
        veiling = try GroundPass(device: device, library: lib, format: Self.format)
        water = try WaterPass(device: device, library: lib, format: Self.format); passes = [water, veiling, try EmberPass(device: device, library: lib, format: Self.format, embers: world.embers), volumes, try WeatherPass(device: device, library: lib, format: Self.format)] }

    /// The world's shaders, compiled from source. Slow the first time on a Mac: call it off the main thread.
    public static func library(on device: MTLDevice) throws -> MTLLibrary { try device.makeLibrary(source: ShaderSource.world(), options: nil) }
    /// Uses the brick file shipped with the app. `cache` is a file the engine may write for models it had to build itself.
    public convenience init(device: MTLDevice, library: MTLLibrary, cache: URL? = nil) throws {
        guard let store = BrickPool(device: device, bake: .bundled(), cache: cache, megabytes: 90) else { throw CocoaError(.fileReadNoSuchFile) }
        try self.init(device: device, store: store, library: library) }

    /// The person whose picture covers a point on screen, if nothing nearer hides it there, and where that person stands. On the thread that renders.
    public func pickCrowd(_ point: CGPoint, camera: Camera) -> (row: Int, generation: UInt8, position: SIMD3<Float>)? {
        let at = SIMD2(Float((point.x - camera.translation.width) / camera.scale), Float((point.y - camera.translation.height) / camera.scale)), scene = answers.pick(point, camera: camera).map { $0.position.z * texels / (2 * 3.4 / 5.5) } ?? -1e9
        return crowdPass.pick(at, pixel: Float(1 / (camera.scale * camera.displayScale)), behind: scene).flatMap { hit in place(ofRow: hit.row, generation: hit.generation).map { (hit.row, hit.generation, $0) } } }
    /// Where a person is in the newest step on screen; nil once somebody else has the row or nobody.
    public func place(ofRow row: Int, generation: UInt8) -> SIMD3<Float>? { guard let step = crowd.held() else { return nil }; defer { crowd.finished(nil, step) }
        guard row >= 0, row < step.count else { return nil }; let b = step.rows[row]; return b.generation == generation ? SIMD3(Float(b.x), Float(b.y), Float(b.z)) / 64 : nil }
    /// For logs: aims at the chest of up to 200 people in view and says whom the click finds.
    public func pickCheck(camera: Camera) -> String { guard let step = crowd.held() else { return "nobody" }; defer { crowd.finished(nil, step) }; var aimed = 0, right = 0, other = 0
        for (row, b) in step.rows.enumerated() where b.generation != 0 && aimed < 200 { let p = SIMD3(Float(b.x), Float(b.y), Float(b.z)) / 64, q = Extent(low: p * texels, high: p * texels).projected.low
            let at = CGPoint(x: CGFloat(q.x) * camera.scale + camera.translation.width, y: CGFloat(q.y - 20 * 5.5 / texels) * camera.scale + camera.translation.height); guard at.x > 4, at.y > 4, at.x < camera.viewport.width - 4, at.y < camera.viewport.height - 4 else { continue }
            aimed += 1; if let hit = pickCrowd(at, camera: camera) { if hit.row == row { right += 1 } else { other += 1 } } }
        return "aimed at \(aimed) in view: \(right) found, \(other) somebody in front, \(aimed - right - other) hidden or missed" }
    /// For logs: how many people arrived, are dressed, and stand where they can be seen. Call it when the GPU has finished.
    public var crowdCensus: String { rays == nil ? "nothing drawn yet" : crowdPass.census(view, world, keptRays()) }
    /// How many finer figures are kept for close views.
    var closeFigures: Int { crowdPass.closeUps.count }
    /// What the last finished picture took on the graphics card.
    var lastFrameMilliseconds: Double { lock.withLock { lastGPU } }
    public var costumes: [CrowdCostume] { get { crowdPass.costumes } set { crowdPass.costumes = newValue } }
    /// Do the slow part of `apply` for new models on another thread first. `all`: nothing is on screen yet.
    public nonisolated func prepare(_ changes: [SceneChange], all: Bool = false) { world.prepare(changes, all: all) }
    /// Until the first picture is shown: models that still have to be built stay out of sight instead of standing there as blocks, and come in when they are ready.
    public var opening: Bool { get { world.opening } set { world.opening = newValue; store.hurry(newValue) } }
    /// Whether a frame may hold the calling thread until its lists and levels are worked out. Off for a view on the main thread.
    public var blocks = true { didSet { store.waits = blocks } }
    public func apply(_ changes: [SceneChange]) { crowdPass.remember(changes); world.apply(changes, at: clock) }
    /// Bake lightning into the lit picture and relight every frame. The tool sets this to measure the cheap path, which leaves it false.
    public var bakeLightning = false
    private var clock = 0.0, lastScale: CGFloat?, turnedAt = -10.0, thinned = false
    public func sleep() { keeper.sync {}; marks = []; land.clear(); (rays, spare, layer, picture, bolt, view, lampRuns) = (nil, nil, nil, nil, nil, nil, nil); needs = []; arena.empty(); store.sleep(); lists = Lists(); crowdPass.sleep(); gore.sleep() }
    /// Everything Metal holds for the engine, whether it is in use or only reserved.
    var residentBytes: Int { let c = lists.cells; var held: [MTLBuffer?] = [rays, spare, layer, lampRuns?.start, lampRuns?.lamps, c?.sunStart, c?.sunList, c?.mirrorStart, c?.mirrorList, store.models, store.grid, store.bricks, store.attrs, store.indices]
        for b in [lists.wide, lists.near] { held += [b?.start, b?.list, b?.near] }; return held.reduce(arena.bytes + land.bytes + gore.bytes + gore.keptBytes + crowdPass.bytes + (picture?.allocatedSize ?? 0) + (bolt?.allocatedSize ?? 0)) { $0 + ($1?.length ?? 0) } }
    /// Everything on screen is exact and final: no list, level, edit or tile is still on its way.
    var unsettled: String { "building \(building), tiles \(needs.filter { $0 != 0 }.count) of \(needs.count) \(Set(needs)), lists \(lists.cells != nil), movers \(world.bodies.filter(\.moving).count), levels due \(world.due), unmarked \(marks.count)" }
    var isSettled: Bool { !building && marks.isEmpty && world.due == 0 && described && !landStale && !answers.isBusy && !waiting && lists.cells != nil }
    /// Has a tile in view still something to do? What is left over beyond the view does not count.
    private var waiting: Bool { guard let v = view else { return false }; var found = false; tiles(v, v.from, v.to) { if needs[at($0)] != 0 { found = true } }; return found }

    /// Read the composed rays by absolute sample. For tests and tools; the GPU must be idle.
    func keptRays() -> (Int, Int) -> Ray { let r = rays!.contents().assumingMemoryBound(to: Ray.self), w = torus.x, h = torus.y; return { x, y in r[(y % h) * w + x % w] } }
    // MARK: Tiles
    private func at(_ t: SIMD2<Int>) -> Int { let n = torus / 16; return (t.y % n.y) * n.x + t.x % n.x }
    private func tiles(_ v: View, _ a: SIMD2<Int>, _ b: SIMD2<Int>, _ visit: (SIMD2<Int>) -> Void) { let lo = pointwiseMax(a, v.from), hi = pointwiseMin(b, v.to) &- 1; guard lo.x <= hi.x, lo.y <= hi.y else { return }
        for y in lo.y >> 4...hi.y >> 4 { for x in lo.x >> 4...hi.x >> 4 { visit(SIMD2(x, y)) } } }
    private func flag(_ v: View, _ e: Extent, _ need: UInt8) { let r = v.samples(e.projected), a = pointwiseMax(r.0, v.from), b = pointwiseMin(r.1, v.to) &- 1, w = torus.x / 16, h = torus.y / 16; guard a.x <= b.x, a.y <= b.y else { return }
        needs.withUnsafeMutableBufferPointer { for y in a.y >> 4...b.y >> 4 { let row = y % h * w; for x in a.x >> 4...b.x >> 4 { $0[row + x % w] |= need } } } }
    private func tileCount(_ v: View, _ e: Extent) -> Int { let r = v.samples(e.projected), a = pointwiseMax(r.0, v.from), b = pointwiseMin(r.1, v.to); guard a.x < b.x, a.y < b.y else { return 0 }; let s = (b &- a) / 16 &+ 1; return s.x * s.y }
    /// Mark the tiles that show a changed box, or its shadow, or its reflection. Tracing a tile lights it, so until its turn comes it keeps the light it has.
    private func mark(_ v: View, _ e: Extent, _ extra: UInt8 = 0) { let casts = world.drawn.shadowOpacity > 0; flag(v, e, Need.trace | Need.sun | extra)
        if casts { for part in e.shaded(world.drawn.shadow, floor: world.terrain.lowest) { flag(v, part, Need.sun | extra) } }
        // Water shows it too, as far down the picture as it stands tall. The mirrored ray is found together with the view ray.
        if e.high.z > world.terrain.sea { for part in e.shaded(Self.mirrored, floor: world.terrain.sea) where world.terrain.isWet(part) { flag(v, part, Need.trace | Need.sun | extra) } } }
    /// Mark what changed, nearest the middle first, for as long as its share lasts. `anew`: every tile in view is traced again anyway.
    private func markChanges(_ v: View, _ changed: [Extent], _ relit: [Extent], anew: Bool, _ focus: Focus, _ share: Share) {
        // Bodies join the kept surface only as fast as their tiles can be traced in the same frame. The others stay movers, which look the same.
        let joining = world.joining, whole = anew || share.isEndless || world.opening; var taken = 0
        for k in whole ? Array(joining.indices) : focus.order(joining.lazy.map { self.world.bodies[$0].box }) { let n = joining[k], e = world.bodies[n].box
            if whole { marks.append((e, false)) } else { let mine = tileCount(v, e) + (world.drawn.shadowOpacity > 0 ? e.shaded(world.drawn.shadow, floor: world.terrain.lowest).reduce(0) { $0 + tileCount(v, $1) } / 2 : 0); taken += mine; if taken > 96, taken > mine { break }; mark(v, e, Need.now) }
            world.join(n); if !whole, share.isSpent { break } }
        marks += changed.map { ($0, false) } + relit.map { ($0, true) }; guard !marks.isEmpty else { return }
        let all = Need.trace | Need.sun; var waits = anew; if !waits, marks.count > 64 { waits = true; tiles(v, v.from, v.to) { if needs[at($0)] & all != all { waits = false } } }
        if waits { marks = []; return }
        if !share.isEndless, marks.count > 64 { let list = marks; marks = focus.order(list.lazy.map(\.box)).map { list[$0] } }
        var n = 0; while n < marks.count { let m = marks[n]; if m.relit { flag(v, m.box, Need.light) } else { mark(v, m.box) }; n += 1; if n % 8 == 0, share.isSpent { break } }
        marks.removeFirst(n) }
    private func flagAll(_ need: UInt8) { if let v = view { tiles(v, v.from, v.to) { needs[at($0)] |= need } } }
    /// Does a tile that left the view share its place in the torus with one now in view?
    private func shares(_ t: SIMD2<Int>, _ v: View) -> Bool { let n = SIMD2(torus.x / 16, torus.y / 16), a = SIMD2(v.from.x >> 4, v.from.y >> 4), b = SIMD2((v.to.x - 1) >> 4, (v.to.y - 1) >> 4), x = a.x + ((t.x - a.x) % n.x + n.x) % n.x, y = a.y + ((t.y - a.y) % n.y + n.y) % n.y; return x <= b.x && y <= b.y }

    // MARK: Lists
    /// Where water reflects a point, seen from the viewer: this far toward the viewer for each texel of height.
    private static let mirrored = SIMD2<Float>(repeating: 5.5 / 6.8)
    /// Seconds a body stands still before it joins the kept surface.
    private static let patience = 0.4
    private func rebuildLists(_ v: View, wait: Bool, patience: Double = EngineRenderer.patience) { guard !building else { return }; building = true; listedAt = clock; tally.lists += 1
        let joining = Dictionary(uniqueKeysWithValues: world.resting(patience).map { (world.bodies[$0].slot, world.bodies[$0].settledAt) }), number = world.beginLists(), entries = world.bodies.indices.compactMap { n in !world.bodies[n].moving || joining[world.bodies[n].slot] != nil ? ViewBins.Entry(slot: world.bodies[n].slot, box: world.bodies[n].box, casts: world.bodies[n].instance.castsShadow) : nil }, lean = world.drawn.shadow, margin = (v.high - v.low) / 2, low = v.low - margin, high = v.high + margin, size = v.sample * Float(v.side) * 24
        let device = device, work = { [self] in var all = Extent(); for e in entries { all.add(e.box) }; let r = all.isEmpty ? (low: SIMD2<Float>.zero, high: SIMD2<Float>.one) : all.projected
            // Three independent sorts of the same boxes, side by side.
            nonisolated(unsafe) var made = Lists(); let gate = NSLock()
            DispatchQueue.concurrentPerform(iterations: 3) { k in switch k {
                case 0: let b = ViewBins(device, entries, low: r.low - 8, high: r.high + 8, size: max(r.high.x - r.low.x, r.high.y - r.low.y, 1) / 96); gate.withLock { made.wide = b }
                case 1: let b = ViewBins(device, entries, low: low, high: high, size: size); gate.withLock { made.near = b }
                default: let c = DirectionCells(device, entries, lean: lean); gate.withLock { made.cells = c } } }
            lock.withLock { arrived = (made, joining, number) } }
        if wait { work() } else { builder.async(execute: work) } }
    private func takeLists(_ v: View) { guard let (l, joining, number) = lock.withLock({ defer { arrived = nil }; return arrived }) else { return }
        building = false; let turned = lists.cells?.lean != l.cells?.lean; lists = l; lampRuns = nil; world.settle(joining, lists: number); if turned { flagAll(Need.sun | Need.light) } }

    // MARK: Frame
    public func render(into target: MTLTexture, camera: Camera, time: Double, budget: Double, commands: MTLCommandBuffer) -> FrameReport {
        let begin = DispatchTime.now().uptimeNanoseconds; clock = time; world.step(to: time); let turning = lastScale != nil && lastScale! != camera.scale, v = View(camera), block = arena.block(); var report = FrameReport(), since = begin, worked = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        func phase(_ name: String) { guard PassClock.shared != nil else { return }; let t = DispatchTime.now().uptimeNanoseconds, w = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); report.phases.append((name, Double(t - since) / 1e6, Double(w - worked) / 1e6)); (since, worked) = (t, w) }
        phase("step")
        if turning { turnedAt = time }; lastScale = camera.scale
        // Sharpening waits for the zoom to end and then grows in, so that it neither shimmers nor pops.
        let rest = Float(min(1, max(0, (time - turnedAt - 0.1) / 0.3))), sharp = v.side == 2 ? 0.5 * rest * rest * (3 - 2 * rest) : 0
        // 1. Where is the camera? A pan keeps the surface; a zoom carries it over; anything else starts afresh.
        var zoomedFrom: View?, need = v.torus
        if let old = view, rays != nil { if old.sample != v.sample || old.lattice != v.lattice || old.side != v.side || torus != need { zoomedFrom = old } }
        if view == nil || rays == nil { torus = need; rays = nil }
        need = v.torus; let oldTorus = torus
        if zoomedFrom != nil { spare = spare?.length == need.x * need.y * 16 ? spare : device.makeBuffer(length: need.x * need.y * 16); swap(&rays, &spare) } else if rays == nil { rays = device.makeBuffer(length: need.x * need.y * 16) }
        let anew = zoomedFrom != nil || rays == nil || needs.count != need.x * need.y / 256
        if anew { torus = need; needs = [UInt8](repeating: 0, count: need.x * need.y / 256); moverTiles = []; tiles(v, v.from, v.to) { needs[at($0)] = Need.trace | Need.sun | Need.light | (zoomedFrom == nil ? Need.bare : 0) } }
        else if let old = view, old.origin != v.origin { let a = old.from, b = old.to &- 1; tiles(v, v.from, v.to) { t in if t.x < a.x >> 4 || t.y < a.y >> 4 || t.x > b.x >> 4 || t.y > b.y >> 4 { needs[at(t)] = 15 } }
            // What left the view is forgotten: it is traced afresh when it comes back.
            tiles(old, old.from, old.to) { t in if t.x < v.from.x >> 4 || t.y < v.from.y >> 4 || t.x > (v.to.x - 1) >> 4 || t.y > (v.to.y - 1) >> 4, !shares(t, v) { needs[at(t)] = 0 } } }
        if picture == nil || picture!.width != torus.x / v.side || picture!.height != torus.y / v.side { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: torus.x / v.side, height: torus.y / v.side, mipmapped: false); d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private; picture = device.makeTexture(descriptor: d); let w = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: d.width, height: d.height, mipmapped: false); w.usage = [.shaderRead, .shaderWrite]; w.storageMode = .private; bolt = device.makeTexture(descriptor: w); flagAll(Need.light) }
        if zoomedFrom == nil, time - turnedAt > 1 { spare = nil } // the second buffer is only for zooming
        view = v
        // 2. What did the world change?
        takeLists(v); let first = lists.wide == nil; if first { if building { if blocks { builder.sync {} } } else { rebuildLists(v, wait: blocks, patience: 0) }; takeLists(v)
            // Nothing can be drawn without lists. A view that must stay responsive comes back for them.
            if lists.wide == nil { arena.give(block); report.refining = true; report.unfinished = 1; phase("lists"); return report } } // woken while the last lists were still being built: take those
        let ch = world.changes; world.changes = World.Changes(); if ch.light || ch.ground || ch.ink || bakeLightning { flagAll(Need.light) }; if ch.sun { flagAll(Need.sun | Need.light) }
        for r in ch.inked { let seen = r.intersection(CGRect(x: CGFloat(v.low.x) - 1, y: CGFloat(v.low.y) - 1, width: CGFloat(v.high.x - v.low.x) + 2, height: CGFloat(v.high.y - v.low.y) + 2)); if !seen.isEmpty { let s = v.samples((SIMD2(Float(seen.minX), Float(seen.minY)), SIMD2(Float(seen.maxX), Float(seen.maxY)))); tiles(v, s.0, s.1) { needs[at($0)] |= Need.light } } }
        if ch.everything { flagAll(Need.trace | Need.sun | Need.light) }
        let covered = lists.near?.covers(v.low, v.high) == true, close = lists.near.map { $0.size <= v.sample * Float(v.side) * 60 && $0.size >= v.sample * Float(v.side) * 9 } ?? false, inner = (v.high - v.low) / 8
        // People stop and start all the time, so a few of them wait and join together; a crowd of new bodies joins at once.
        if !building { let resting = world.resting(Self.patience).count
            if ch.settled || resting > 64 || resting > 0 && time - listedAt > 1 || world.isCrowdedOut || !covered || !close || lists.near?.covers(v.low - inner, v.high + inner) != true || lists.cells?.lean != world.drawn.shadow { rebuildLists(v, wait: false) } }
        let bins = covered ? lists.near! : lists.wide!, cells = lists.cells!
        phase("lists")
        // 3. Levels: one voxel per sample in view, two steps coarser where only the shadow matters.
        // At fit the pixel holds two samples so the edge can be read; that sample is not a reason to keep a sub-pixel brick. One level finer than this changed nothing in the fit pictures.
        var chosen = false; let low = world.terrain.lowest, lean = world.drawn.shadow, casts = world.drawn.shadowOpacity > 0
        let pad = SIMD2<Float>(repeating: 32 * v.sample)
        func level(_ box: Extent, _ scale: Float) -> Int { let r = box.projected, seen = r.high.x > v.low.x - pad.x && r.high.y > v.low.y - pad.y && r.low.x < v.high.x + pad.x && r.low.y < v.high.y + pad.y, l = Int(log2(max(1, v.texelsPerSample / scale)).rounded(.down)); return min(5, max(0, l + (seen ? 0 : 2))) }
        // Anything the store moved must be looked up again; a body that only came or changed is looked up alone. One round is finished before the next begins, so that the far ones get their turn.
        let version = store.version
        // A camera that only moved leaves most bodies at the level they have: those need no new answer.
        stirred = stirred || levelsFor == nil || levelsFor!.1 != version || ch.settled || !ch.traced.isEmpty
        again = again || stirred || levelsFor!.0 != v || world.hasPlan()
        let focus = Focus(middle: (v.low + v.high) / 2, reach: max(1, simd_length(v.high - v.low) / 2)), share = Share(blocks ? nil : chore); chosen = again || world.due > 0
        if again, world.due == 0 { again = false; world.figures = crowdPass.worn; world.choose(level, all: stirred, waits: blocks); stirred = false; levelsFor = (v, version) }
        world.take(level, focus, share)
        // Levels arrive on their own thread, so a body can fall short between choices. Check every frame: a stuck one would keep the picture unfinished forever.
        phase("choice of levels")
        let (short, blocky) = shortOfLevel(v, lean, low, casts); unsharp = short || world.isPlanning
        phase("shortfall")
        let figures = crowdPass.needed // people are no bodies of the world, so nobody else asks for their bricks
        if chosen || unsharp || !figures.isEmpty || world.frame % 15 == 0, blocks || lock.withLock({ if keeping { return false }; keeping = true; return true }) {
            let shown = world.bodies.map { (number: $0.number, level: max(0, $0.shown)) }, wanted = figures + world.bodies.filter { $0.shown != $0.wanted }.map { (number: $0.number, level: $0.wanted) }
            // While levels are due somebody may still show bricks the store has replaced, so none of them may come to rest.
            if world.due == 0 { kept += 1 }; let store = store, kept = kept
            if blocks { keeper.sync { store.keep(shown: shown, wanted: wanted, frame: kept) } } else { nonisolated(unsafe) let store = store; keeper.async { [self] in store.keep(shown: shown, wanted: wanted, frame: kept); lock.withLock { keeping = false } } } }
        phase("keep")
        markChanges(v, ch.traced + world.changes.traced, ch.relit, anew: anew || ch.everything, focus, Share(blocks ? nil : chore)); world.changes.traced = []
        phase("changed tiles")
        // 4. Movers: the tiles that show or shade one now, and those that did a frame ago.
        var slotTable = [UInt16](repeating: 0, count: needs.count), order: [SIMD2<Int>] = [], latest: [UInt32] = [], pairs: [(tile: Int, slot: UInt32)] = [], run: [UInt32] = [0], movers: [UInt32] = []
        for n in world.bodies.indices where world.bodies[n].moving && world.bodies[n].record > 0 && world.bodies[n].instance.opacity > 0 { let e = world.bodies[n].box, slot = UInt32(world.bodies[n].slot), shades = casts && world.bodies[n].instance.castsShadow
            for part in shades ? e.shaded(lean, floor: world.floor(under: e, lean)) : [e] { let r = v.samples(part.projected); tiles(v, r.0, r.1) { t in let i = at(t); if slotTable[i] == 0 { order.append(t); latest.append(0); slotTable[i] = UInt16(order.count) }
                let k = Int(slotTable[i]) - 1; if latest[k] != slot { latest[k] = slot; pairs.append((k, slot)) } } } }
        if !order.isEmpty { run = [UInt32](repeating: 0, count: order.count + 1); for p in pairs { run[p.tile + 1] += 1 }; for k in 0..<order.count { run[k + 1] += run[k] }; var next = run; movers = [UInt32](repeating: 0, count: pairs.count); for p in pairs { movers[Int(next[p.tile])] = p.slot; next[p.tile] += 1 } }
        let first16 = SIMD2(v.from.x >> 4, v.from.y >> 4), last16 = SIMD2((v.to.x - 1) >> 4, (v.to.y - 1) >> 4); func inView(_ t: SIMD2<Int>) -> Bool { t.x >= first16.x && t.y >= first16.y && t.x <= last16.x && t.y <= last16.y }
        let stale = moverTiles.filter { inView($0) && slotTable[at($0)] == 0 }; for t in stale { needs[at(t)] |= Need.light }; moverTiles = order
        phase("mover tiles")
        // 5. Choose tiles: empty ones first, then what changed, nearest the middle first, as many as the budget allows.
        // While the zoom moves every tile is lit anew each frame, so two of its four rays must do. The first frame at rest lights them all.
        let thin = v.side == 2 && turning; if thinned, !thin { flagAll(Need.light) }; thinned = thin
        var bare: [SIMD2<Int>] = [], work: [SIMD2<Int>] = [], sunOnly: [SIMD2<Int>] = [], urgent: [SIMD2<Int>] = [], sunNow: [SIMD2<Int>] = [], lit: [SIMD2<Int>] = [], all: [SIMD2<Int>] = []; let middle = (v.origin &+ v.size / 2) / 16
        tiles(v, v.from, v.to) { t in all.append(t); let n = needs[at(t)]; if n & Need.bare != 0 { bare.append(t) } else if n & Need.trace != 0 { if n & Need.now != 0 { urgent.append(t) } else { work.append(t) } } else if n & Need.now != 0 { sunNow.append(t) } else if n & Need.sun != 0 { sunOnly.append(t) } }
        func away(_ t: SIMD2<Int>) -> Int { let d = t &- middle; return d.x * d.x + d.y * d.y }
        // The second limit: a cheap past must not promise too much.
        let room = max(48, Int(min(max(0.4, budget - fixed) / perTile, budget * 110))); let coarse = bare.count > room ? bare : []; if coarse.isEmpty { work = bare + work } else { work = bare }
        if let z = zoomedFrom { let k = v.sample / z.sample, rim = Float(View.rim), a = (z.low - v.low) / v.sample - rim / k, b = a + (SIMD2<Float>(z.size) + 2 * rim) / k; bare = all.filter { let p = SIMD2<Float>($0 &* 16 &- v.origin); return p.x < a.x || p.y < a.y || p.x + 16 > b.x || p.y + 16 > b.y } } else { bare = coarse }
        /// The `n` tiles nearest the middle, in no order. Counted by distance, because sorting a whole view takes longer than lighting it.
        func nearest(_ list: [SIMD2<Int>], _ n: Int) -> [SIMD2<Int>] { guard list.count > n else { return list }; guard n > 0 else { return [] }
            var rings = [Int](repeating: 0, count: 256); func ring(_ t: SIMD2<Int>) -> Int { min(255, Int(Double(away(t)).squareRoot())) }
            for t in list { rings[ring(t)] += 1 }
            var last = 0, sum = rings[0]; while sum < n { last += 1; sum += rings[last] }
            var spare = n - (sum - rings[last]), out: [SIMD2<Int>] = []; out.reserveCapacity(n)
            for t in list { let k = ring(t); if k < last { out.append(t) } else if k == last, spare > 0 { spare -= 1; out.append(t) } }
            return out }
        let traced = urgent + nearest(work, max(0, room - urgent.count)), sunned = sunNow + nearest(sunOnly, max(0, room - traced.count - sunNow.count))
        for t in bare { needs[at(t)] = Need.trace | Need.sun | Need.light }; for t in traced { needs[at(t)] = Need.light }; for t in sunned { needs[at(t)] = needs[at(t)] & ~(Need.sun | Need.now) | Need.light }
        // Outlines read their neighbours, so a retraced tile relights the ring around it. A mover's tiles already reach that far beyond it.
        var ring = [Bool](repeating: false, count: needs.count); for t in traced { for d in [SIMD2(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)] where inView(t &+ d) { ring[at(t &+ d)] = true } }
        for t in all { let i = at(t); if needs[i] & Need.light != 0 || slotTable[i] != 0 || ring[i] || zoomedFrom != nil { lit.append(t); needs[i] &= ~Need.light } }
        tally.traced += traced.count; tally.sunned += traced.count + sunned.count; tally.lit += lit.count; tally.movers += order.count
        phase("tiles")
        // 6. Encode.
        // Clouds are told of a few times a second and glide in between.
        volumes.hasClouds = world.hasClouds; volumes.zoom = v.zoom
        if world.hasClouds { let glide = Float(min(0.6, max(0, time - world.plumesAt))); volumes.plumes = world.plumes.map { p in guard p.kind == .cloud else { return p }; var q = p; q.base += p.reach * glide; return q }; veiling.look(volumes.plumes) }
        else { volumes.plumes = world.plumes; veiling.look([]) }
        var F = FrameConstants(); F.cam = SIMD4(View.base.x, View.base.y, v.sample, v.lattice); F.bins = SIMD4(bins.low.x, bins.low.y, 1 / bins.size, bakeLightning ? 0 : world.drawn.flash); F.sunRay = SIMD4(-cells.lean.x, -cells.lean.y, 1, casts ? 1 : 0); F.sunCells = SIMD4(cells.origin.x, cells.origin.y, cells.cell, Float(DirectionCells.side))
        F.origin = SIMD4(Int32(v.origin.x), Int32(v.origin.y), Int32(v.side), Int32(torus.x / 16)); F.size = SIMD4(UInt32(torus.x), UInt32(torus.y), UInt32(bins.columns), UInt32(bins.rows)); let stamp = stampTexels(v)
        F.look = SIMD4(world.drawn.shadowsOnBuildings ? 1 : 0, min(1, stamp / v.texelsPerSample), v.lattice > 0 ? 1 : v.texelsPerSample / stamp, Float(time)); F.ink = SIMD4(16, 17, 38, world.drawn.shadowOpacity)
        if world.drawn.contactShadows { F.sunRay.w = 2 } // 0 off, 1 cast only, 2 cast and contact
        world.terrain.tell(); let mine = land.take(world.terrain, whole: ch.ground, rows: ch.rows); land.hold(mine, until: commands)
        if lampRuns == nil || lampRuns!.bins != ObjectIdentifier(bins) || ch.lamps { lampRuns = sortLamps(bins) }
        let (scene, resources) = sceneTable(block, bins, cells)
        // The movers' layer follows how many tiles they touch, down as well as up: a crowd that left must not keep its memory.
        let least = max(256, order.count) * 4096; roomy = (layer?.length ?? 0) > least * 3 ? roomy + 1 : 0
        if (layer?.length ?? 0) < max(1, order.count) * 4096 || roomy > 120 { layer = device.makeBuffer(length: least / 4 * 5); roomy = 0 }
        func list(_ t: [SIMD2<Int>]) -> (MTLBuffer, Int) { block.put(t.map { SIMD2(UInt32($0.x), UInt32($0.y)) }) }; let (tb, to) = block.put(slotTable)
        func pass(_ name: String, _ count: Int, _ body: (MTLComputeCommandEncoder) -> Void) { guard count > 0 else { return }; let e = commands.compute(name)!; e.setComputePipelineState(pipes[name]!); e.setBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setBuffer(scene.0, offset: scene.1, index: 1); e.useResources(resources, usage: .read); e.setBuffer(rays, offset: 0, index: 2); body(e); e.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)); e.endEncoding() }
        func tiled(_ e: MTLComputeCommandEncoder, _ t: (MTLBuffer, Int), block n: UInt32 = 1) { e.setBuffer(t.0, offset: t.1, index: 3); var w = SIMD4<UInt32>(n, 0, 0, 0); e.setBytes(&w, length: 16, index: 4) }
        if let z = zoomedFrom, let old = spare { let e = commands.compute("reproject")!; e.setComputePipelineState(pipes["reproject"]!); var O = F; O.cam = SIMD4(View.base.x, View.base.y, z.sample, z.lattice); O.size.x = UInt32(oldTorus.x); O.size.y = UInt32(oldTorus.y); let span = v.to &- v.from; var now = SIMD4(Int32(v.from.x), Int32(v.from.y), 0, 0), then = SIMD4(Int32(z.from.x), Int32(z.from.y), Int32(z.to.x - z.from.x), Int32(z.to.y - z.from.y))
            e.setBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setBytes(&O, length: MemoryLayout<FrameConstants>.stride, index: 1); e.setBuffer(old, offset: 0, index: 2); e.setBuffer(rays, offset: 0, index: 3); e.setBytes(&now, length: 16, index: 4); e.setBytes(&then, length: 16, index: 5); e.dispatchThreads(MTLSize(width: span.x, height: span.y, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)); e.endEncoding() }
        if !bare.isEmpty { let t = list(bare); pass("traceView", bare.count) { tiled($0, t, block: 4) }; pass("traceSun", bare.count) { tiled($0, t, block: 4) } }
        if zoomedFrom != nil || !bare.isEmpty { let doubted = zoomedFrom != nil ? all : bare, t = list(doubted), wet = water.tiles(F); pass("confirmSky", doubted.count) { tiled($0, t); $0.setBuffer(wet, offset: 0, index: 5); $0.setThreadgroupMemoryLength(16, index: 0) } }
        let t = list(traced), sun = list(traced + sunned); pass("traceView", traced.count) { tiled($0, t) }; pass("traceSun", traced.count + sunned.count) { tiled($0, sun) }
        let changed = traced + bare, touched = list(changed), context = PassContext(commands: commands, frame: F, scene: scene.0, sceneOffset: scene.1, resources: resources, rays: rays!, layer: layer!, tiles: tb, tilesOffset: to, sky: world.sky, time: time, viewport: v.size / v.side, traced: touched.0, tracedOffset: touched.1, tracedCount: changed.count); if !changed.isEmpty { for p in passes { p.afterTrace(context) } }
        if !order.isEmpty { let t = list(order), a = block.put(run), b = block.put(movers); pass("traceMovers", order.count) { tiled($0, t); $0.setBuffer(layer, offset: 0, index: 5); $0.setBuffer(a.0, offset: a.1, index: 6); $0.setBuffer(b.0, offset: b.1, index: 7) } }
        if !lit.isEmpty { let t = list(lit); var g = ground.map { SIMD4(Float($0.origin.x), Float($0.origin.y), Float($0.texelsPerUnit), 1) } ?? .zero; var sky = world.table.values; if !bakeLightning { sky[SkyTable.flashField].x = 0 }; pass("lightTiles", lit.count) { e in tiled(e, t); e.setBuffer(layer, offset: 0, index: 5); e.setBuffer(tb, offset: to, index: 6); sky.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 7) }; e.setBytes(&g, length: 16, index: 8); e.setTexture(picture, index: 0); e.setTexture(ground?.texture ?? blank, index: 1); e.setTexture(bolt, index: 2); var half: UInt32 = thin ? 1 : 0; e.setBytes(&half, length: 4, index: 9) } }
        gore.land(context, pixel: v.sample * Float(v.side), block); gore.keep(context, size: torus, from: v.from, to: v.to, traced: changed, anew: anew || ch.everything, block); let among: ((MTLRenderCommandEncoder) -> Void)? = gore.isLive ? { [gore, world] in gore.fly(context, $0, world.table) } : nil
        let d = MTLRenderPassDescriptor(); d.colorAttachments[0].texture = target; d.colorAttachments[0].loadAction = .load; d.colorAttachments[0].storeAction = .store
        func over(_ name: String, _ body: (MTLRenderCommandEncoder) -> Void) { let e = commands.render(name, d)!; body(e); e.endEncoding() }
        func lay(_ p: EnginePass) { over("\(type(of: p))") { p.overPicture(context, $0) } }
        func drawPicture(_ e: MTLRenderCommandEncoder) { e.setRenderPipelineState(self.over); e.setFragmentBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); var k = sharp; e.setFragmentBytes(&k, length: 4, index: 1); e.setFragmentTexture(picture, index: 0); e.setFragmentTexture(bolt, index: 1); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        // People stand over the lit picture and the water, under smoke and rain. Their poses are traced on their own, so no tile is retraced for them.
        var crowdMissing = false
        let groundCount = veiling.veil == nil ? 2 : 3
        veiling.zoom = v.zoom
        if PassClock.shared != nil { over("picture", drawPicture); passes.prefix(groundCount).forEach(lay); if gore.isLive { over("gore") { gore.paint(context, $0, world.table) } }; crowdMissing = crowdPass.draw(context, v, world: world, table: world.table, into: target, block, among: among); passes.dropFirst(groundCount).forEach(lay) }
        else if crowd.isEmpty, !gore.isLive { over("picture") { e in drawPicture(e); for p in passes { p.overPicture(context, e) } } }
        else { over("picture") { e in drawPicture(e); for p in passes.prefix(groundCount) { p.overPicture(context, e) }; gore.paint(context, e, world.table) }
            crowdMissing = crowdPass.draw(context, v, world: world, table: world.table, into: target, block, among: among)
            over("air") { e in for p in passes.dropFirst(groundCount) { p.overPicture(context, e) } } }
        phase("encode")
        // 7. Learn what a tile costs, so the next frame can keep its budget.
        let tileCount = traced.count + sunned.count / 2, arena = arena; commands.addCompletedHandler { [weak self] c in arena.give(block); guard let self else { return }; let ms = (c.gpuEndTime - c.gpuStartTime) * 1000; self.lock.withLock { self.lastGPU = ms; if tileCount > 64 { let each = max(0.0005, (ms - self.fixed) / Double(tileCount)); self.perTile = min(0.05, max(each, self.perTile * 0.85 + each * 0.15)) } else { self.fixed = min(12, max(0.3, self.fixed * 0.8 + (ms - Double(tileCount) * self.perTile) * 0.2)) } } }
        // The table for questions about solidity follows on its own thread; movers are refreshed four times a second.
        if ch.bodies && !ch.traced.isEmpty || ch.settled || ch.ground || first { described = false } else if ch.bodies || landStale, world.frame % 15 == 0 { described = false }
        // A land that changes many times a second is not told each time: the copy of all bodies costs more than the change.
        landStale = landStale || ch.rows != nil; if !described { described = answers.describe(world, on: builder); if described { landStale = false } }; answers.show(camera, v, torus: torus, rays: rays!, layer: layer!, table: slotTable, clouds: veiling.clouds)
        phase("answers")
        report.gpuMilliseconds = lock.withLock { lastGPU }; report.tracedPixels = (traced.count + bare.count / 16) * 256
        // The visible picture is not final yet. A list build alone changes nothing on screen, unless the sun has moved.
        let mending = world.bodies.indices.contains(where: { world.bodies[$0].busy > 0 }), sunMoved = lists.cells?.lean != world.drawn.shadow
        report.dressing = crowdMissing
        report.refining = waiting || mending || sunMoved || unsharp || again || world.due > 0 || !marks.isEmpty || world.bodies.contains(where: \.listed)
        report.unfinished = Float(all.count { let i = at($0); return needs[i] != 0 || !blocky.isEmpty && blocky[i] }) / Float(max(1, all.count))
        if world.due > 0 || !marks.isEmpty { report.unfinished = max(report.unfinished, 0.01) } // how much of the view these will touch is not known yet
        report.moving = world.bodies.indices.contains(where: { world.bodies[$0].moving }) || passes.contains(where: { $0.isMoving }) || crowdPass.steps.isMoving(time) || gore.isMoving(time) || crowdMissing || (v.side == 2 && rest < 1)
        phase("report"); report.cpuMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6; return report }

    /// Is a body whose picture or shadow is in view not at the level it was asked for? A level the pool has no room for does not count: the picture is as sharp as it can be.
    /// The tiles are those where it shows: one level short is only a little soft, two or more are blocks.
    private func shortOfLevel(_ v: View, _ lean: SIMD2<Float>, _ low: Float, _ casts: Bool) -> (Bool, blocky: [Bool]) { var short = false, blocky: [Bool] = []; let late = world.bodies.indices.filter { world.bodies[$0].shown != world.bodies[$0].wanted }; guard !late.isEmpty else { return (false, []) }
        // A store that is busy has not said no: ask again next frame.
        let out = store.haveGivenUp(late.map { (world.bodies[$0].number, world.bodies[$0].wanted) })
        for (k, n) in late.enumerated() where out?[k] != true { let b = world.bodies[n]
            if !short { short = b.box.shaded(casts ? lean : .zero, floor: low).contains { let r = $0.projected; return r.high.x > v.low.x && r.high.y > v.low.y && r.low.x < v.high.x && r.low.y < v.high.y } }
            if b.shown > b.wanted + 1 { let r = v.samples(b.box.projected); if blocky.isEmpty { blocky = [Bool](repeating: false, count: needs.count) }; tiles(v, r.0, r.1) { blocky[at($0)] = true } } }
        return (short, blocky) }
    /// Width in texels of the app's drawn pixel at this zoom: how wide outlines and folds are.
    private func stampTexels(_ v: View) -> Float { if v.lattice > 0 { return v.lattice * 36 / 5.5 }; let texel = 1 / (v.texelsPerSample * Float(v.side)), face = texel; return max(2, min(16, (0.36 / max(0.001, face * 3.4 / 5.5)).rounded(.down)), texel < 0.125 ? 6 : texel < 0.25 ? 3 : texel < 0.45 ? 2 : 1) }
    private func sortLamps(_ b: ViewBins) -> (MTLBuffer, MTLBuffer, ObjectIdentifier) {
        func each(_ visit: (Int, Int) -> Void) { for (n, l) in world.lamps.enumerated() { let r = SIMD3<Float>(repeating: l.point.w); ViewBins.span(Extent(low: l.point.xyz - r, high: l.point.xyz + r), b.low, b.size, b.columns, b.rows) { k, _ in visit(k, n) } } }
        var start = [UInt32](repeating: 0, count: b.columns * b.rows + 1); each { k, _ in start[k + 1] += 1 }; for k in 1..<start.count { start[k] += start[k - 1] }
        var next = start, out = [Lamp](repeating: Lamp(point: .zero, colour: .zero, beam: .zero), count: Int(start.last!)); each { k, n in out[Int(next[k])] = world.lamps[n]; next[k] += 1 }
        return (device.buffer(start), device.buffer(out), ObjectIdentifier(b)) }
    private func sceneTable(_ block: FrameArena.Block, _ b: ViewBins, _ c: DirectionCells) -> ((MTLBuffer, Int), [MTLResource]) { let slots = block.put(world.slots), lit = block.put(world.lit), g = land.now!, l = lampRuns!; func p(_ x: MTLBuffer, _ o: Int = 0) -> UInt64 { x.gpuAddress + UInt64(o) }
        var t = SceneTable(slots: p(slots.0, slots.1), models: p(store.models), grid: p(store.grid), bricks: p(store.bricks), attrs: p(store.attrs), indices: p(store.indices), viewStart: p(b.start), viewList: p(b.list), viewNear: p(b.near), sunStart: p(c.sunStart), sunList: p(c.sunList), mirrorStart: p(c.mirrorStart), mirrorList: p(c.mirrorList), lampStart: p(l.start), lamps: p(l.lamps), lit: p(lit.0, lit.1), ground: p(g.surface), paint: p(g.paint), skin: p(g.skin))
        t.land = SIMD4(world.terrain.origin.x, world.terrain.origin.y, 1 / world.terrain.cell, world.terrain.highest); t.landSize = SIMD4(UInt32(world.terrain.columns), UInt32(world.terrain.rows), world.terrain.skins.isEmpty ? 0 : 1, 0)
        return (block.put([t]), [slots.0, lit.0, store.models, store.grid, store.bricks, store.attrs, store.indices, b.start, b.list, b.near, c.sunStart, c.sunList, c.mirrorStart, c.mirrorList, l.start, l.lamps, g.surface, g.paint, g.skin]) }
}
private func / (a: SIMD2<Int>, b: Int) -> SIMD2<Int> { SIMD2(a.x / b, a.y / b) }

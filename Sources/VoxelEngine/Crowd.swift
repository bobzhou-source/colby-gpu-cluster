import CoreGraphics
import Foundation
import Metal
import simd

/// How one kind of body looks in one posture. The app describes this once; the crowd itself is only rows of `CrowdBody`.
public struct CrowdCostume: Sendable, Equatable {
    /// The raw bytes found in `CrowdBody`. A posture without a costume borrows posture 0 of its kind; a kind without any is not drawn.
    public var kind, posture: UInt8
    /// `frames[build][frame]`: defined models with the feet at the origin. The high byte of `look` picks the build, `phase` runs through its frames.
    public var frames: [[ModelID]]
    /// Coat and trousers, picked by the low byte of `look`. They replace the two key colours below.
    public var cloth: [SIMD2<UInt32>]
    public static let coat: UInt32 = 0xFF00FE, trousers: UInt32 = 0xFE00FF
    /// Weapon RGB and two four-bit swatches (breastplate, helmet) share CrowdBody.metal.
    public static let metal: UInt32 = 0xFD00FD, plate: UInt32 = 0xFC00FC, helm: UInt32 = 0xFB00FB
    public static let smith: [UInt32] = [0xAEB8C4, 0xB8864A, 0xEBDFC0, 0x8A5636, 0x6E6A78, 0xD07A45, 0xD9A441, 0x7A86A8, 0x3F6FD8, 0xF6C343, 0xBFD8FF, 0xC08AF7]
    public static func forged(_ key: UInt32, _ metal: UInt32) -> UInt32 {
        if key == Self.metal { return metal == 0 ? smith[0] : metal & 0xFFFFFF }
        let i = Int(metal >> (key == plate ? 24 : 28) & 15)
        return i < smith.count ? smith[i] : smith[0]
    }
    /// The legs in the model are its own and are always drawn, even for a body whose soles are followed: robes, hooves, a giant's.
    public var ownLegs = false
    /// `Box.emission` shows: eyes, lanterns and hot iron keep their light after dark.
    public var shines = false
    /// What runs in the veins, for wounds and stumps.
    public var blood: UInt32 = Burst.red.0
    /// A thin light edge on the side the sky shines on, for a kind that must stand out from ground as dark as itself.
    public var edged = false
    /// Lies there and does not get up: drawn darker, duller and flatter, so that those on their feet stand out.
    public var fallen = false
    /// Hangs on a wall it faces: the wall just behind it is darkened close around the body.
    public var clings = false
    /// Where a figure comes apart, in texels: belt, neck, lean of the chest. A belt below 0 says it lies along +x, one below -1.5 that it is laid out for `CorpsePose`. Models not named here are cut by their height.
    public var joints: [ModelID: SIMD3<Float>] = [:]
    /// How to make the finer figure shown close up. Models not named here keep their one figure.
    public var close: [ModelID: FineFigure.Recipe] = [:]
    public init(kind: UInt8, posture: UInt8, frames: [[ModelID]], cloth: [SIMD2<UInt32>]) { (self.kind, self.posture, self.frames, self.cloth) = (kind, posture, frames, cloth) }
    /// Rows of this kind are parts torn off somebody: `health` holds the part in bits 0-2 and its owner's kind in bits 4-7, `look` the owner's look, `phase` how far it has turned over.
    public static func tornOff(kind: UInt8) -> CrowdCostume { .init(kind: kind, posture: 0, frames: [], cloth: []) }
}

/// Takes the crowd's steps from the simulation's own thread. The renderer blends from one to the next.
public final class CrowdSteps: @unchecked Sendable {
    final class Step { let buffer: MTLBuffer; var count = 0, start = 0.0, duration = 0.0, readers = 0, drawn = false, serial = 0
        init(_ b: MTLBuffer) { buffer = b }
        var rows: UnsafeBufferPointer<CrowdBody> { UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: CrowdBody.self), count: count) } }
    private let device: MTLDevice, lock = NSLock()
    private var spare: [Step] = [], waiting: [Step] = [], from: Step?, to: Step?, made = 0, count = 0
    /// Two on screen, one or two still read by the GPU, one being filled, one waiting.
    private static let most = 6
    init(_ d: MTLDevice) { device = d }

    /// Hand over one step, from one thread at a time. `fill` writes the rows straight into memory the GPU reads, outside every lock, and returns how many are in use;
    /// rows below that count which hold nobody must have generation 0. `time` is on the clock of `render(time:)`: the picture travels from the step before to this one
    /// between `time` and `time + duration`. With duration 0 it cuts. Returns false, without calling `fill`, when the GPU still holds every buffer.
    @discardableResult public func step(capacity: Int, at time: Double, duration: Double, fill: (UnsafeMutableBufferPointer<CrowdBody>) -> Int) -> Bool {
        let bytes = max(1, capacity) * MemoryLayout<CrowdBody>.stride
        guard let s: Step = lock.withLock({ () -> Step? in
            if let i = spare.firstIndex(where: { $0.readers == 0 && $0.buffer.length >= bytes }) { return spare.remove(at: i) }
            // Too small for this crowd: replaced by a larger one.
            if made >= Self.most { guard let i = spare.firstIndex(where: { $0.readers == 0 }) else { return nil }; spare.remove(at: i); made -= 1 }
            guard let b = device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }; made += 1; return Step(b) }) else { return false }
        s.count = min(capacity, max(0, fill(UnsafeMutableBufferPointer(start: s.buffer.contents().bindMemory(to: CrowdBody.self, capacity: capacity), count: capacity))))
        (s.start, s.duration, s.drawn) = (time, duration, false)
        lock.withLock { count += 1; s.serial = count; waiting.append(s); while waiting.count > 2 { spare.append(waiting.removeFirst()) } }; return true }

    /// The two steps to blend at a moment, held until `finished`. A step nobody saw is passed over, so the blend always starts from what was last shown.
    func current(_ time: Double) -> (from: Step?, to: Step, u: Float)? { lock.withLock {
        while let n = waiting.first, n.start <= time || to == nil { waiting.removeFirst()
            if let t = to { if t.drawn { if let f = from { spare.append(f) }; from = t } else { spare.append(t) } }; to = n }
        guard let t = to else { return nil }; let u = t.duration > 0 ? Float(min(1, max(0, (time - t.start) / t.duration))) : 1
        t.drawn = true; t.readers += 1; let f = u < 1 ? from : nil; f?.readers += 1; return (f, t, u) } }
    func finished(_ a: Step?, _ b: Step) { lock.withLock { a?.readers -= 1; b.readers -= 1 } }
    /// The newest step on screen, for questions. It is not written again before `finished`.
    func held() -> Step? { lock.withLock { to?.readers += 1; return to } }
    /// Borrow the two buffers of a drawn frame without advancing the simulation or holding the lock while visiting rows.
    public func visitPicture(at time: Double, _ visit: (Int, CrowdBody, SIMD3<Float>) -> Void) {
        guard let (a, b) = lock.withLock({ () -> (Step?, Step)? in
            guard let to else { return nil }; from?.readers += 1; to.readers += 1; return (from, to)
        }) else { return }
        defer { finished(a, b) }
        let u = b.duration > 0 ? Float(min(1, max(0, (time - b.start) / b.duration))) : 1
        let previous = u < 1 ? a?.rows : nil
        for (i, row) in b.rows.enumerated() where row.generation != 0 {
            var p = SIMD3(Float(row.x), Float(row.y), Float(row.z))
            if let previous, i < previous.count, previous[i].generation == row.generation {
                let old = previous[i], q = SIMD3(Float(old.x), Float(old.y), Float(old.z))
                p = q + (p - q) * u
            }
            visit(i, row, p / 64)
        }
    }
    var isEmpty: Bool { lock.withLock { waiting.isEmpty && to == nil } }
    func isMoving(_ time: Double) -> Bool { lock.withLock { !waiting.isEmpty || to.map { time < $0.start + $0.duration } ?? false } }
    /// Buffers the GPU still reads live on in its own references.
    func sleep() { lock.withLock { (spare, waiting, from, to, made) = ([], [], nil, nil, 0) } }
    /// Steps handed over since launch.
    var taken: Int { lock.withLock { count } }
    var bytes: Int { lock.withLock { (spare + waiting + [from, to].compactMap { $0 }).reduce(0) { $0 + $1.buffer.length } } }
}

/// Draws the crowd over the finished picture. Bodies are never part of the kept surface, so however many walk, nothing is traced again.
/// Each pose is traced once into a sheet, seen from 16 sides on the lattice of the view, and every body with that pose reuses it.
final class CrowdPass {
    // Mirrors of the structs in TraceCrowd.metal.
    private struct Sheet { var offset: UInt32 = .max, size: UInt32 = 0, foot: UInt32 = 0, record: UInt32 = 0, body = SIMD4<Float>(40, 14, 28, 0), close = SIMD4<UInt32>.zero }
    private struct Order { var record, offset, size, foot: UInt32; var cell: Float; var pad0: Float = 1, way: UInt32 = 0, pad2: Float = 0; var pad3 = SIMD4<Float>.zero }
    private struct View2 { var step: SIMD4<Float>, target: SIMD4<Float>, counts: SIMD4<UInt32> }
    private struct Pose { let id: ModelID, joints: SIMD3<Float>?, recipe: FineFigure.Recipe?; var number = -1, level = -1, sheet = Sheet(), wantedAt = -1, carvedAt = -1
        /// Lies in a pose of its own, see `CorpsePose`: traced piece by piece on the spot, never kept in a sheet.
        var isLaid: Bool { (joints?.x ?? 0) < -1.5 }
        var fineNumber = 0, fineRecord: UInt32 = 0, fineSize: UInt32 = 0, fineFoot: UInt32 = 0
        var footprint: UInt32 = 0 }

    let steps: CrowdSteps
    var costumes: [CrowdCostume] = [] { didSet { if costumes != oldValue { lay() } } }
    private let device: MTLDevice, tracing: MTLComputePipelineState, bodies, fallen, feet: MTLRenderPipelineState, nearer, once: MTLDepthStencilState, corpses: MTLBuffer
    private var poses: [Pose] = [], outfit = [UInt16](repeating: 0, count: 256 * 32), entries: [SIMD4<UInt32>] = [], builds: [SIMD2<UInt32>] = [], cloth: [SIMD2<UInt32>] = []
    private var sheets: MTLBuffer?, used = 0, cell: Float = 0, depth: MTLTexture?, seen = -1, seenView: View?
    /// The finer poses are kept one direction at a time (a sixteenth of a sheet each), traced only for the directions the bodies in view
    /// are turned in, so their sheets grow with the bodies seen rather than with the poses known.
    private var ways: [UInt32] = [], wantedWays: [UInt16] = [], wayTable: MTLBuffer?, wayDirty = true
    /// 8 bytes a cell. A pose takes about 300 KB where every texel shows, less further out; an ordinary crowd wears about sixty.
    /// The sheets grow by `share` whenever the poses on screen need more, up to `most`.
    private static let share = 8 << 20, most = 60 << 20, tracesPerFrame = 12, finePerFrame = 4
    private var room = CrowdPass.share
    private(set) var tally = (drawn: 0, traced: 0)

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws { self.device = device; steps = CrowdSteps(device)
        guard let laid = CorpsePose.packed().withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { throw CocoaError(.featureUnsupported) }; corpses = laid
        tracing = try device.makeComputePipelineState(function: EffectPipes.function("crowdSheet", library))
        func pipe(_ a: String, _ b: String, fallen: Bool = false) throws -> MTLRenderPipelineState { let d = MTLRenderPipelineDescriptor(); d.vertexFunction = try EffectPipes.function(a, library); let k = MTLFunctionConstantValues(); var only = fallen; k.setConstantValue(&only, type: .bool, index: 20); d.fragmentFunction = try library.makeFunction(name: b, constantValues: k); d.depthAttachmentPixelFormat = .depth32Float
            let c = d.colorAttachments[0]!; c.pixelFormat = format; c.isBlendingEnabled = true; c.sourceRGBBlendFactor = .sourceAlpha; c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha; return try device.makeRenderPipelineState(descriptor: d) }
        (bodies, fallen, feet) = (try pipe("crowdCorner", "crowdBody"), try pipe("corpseCorner", "crowdBody", fallen: true), try pipe("crowdShade", "crowdFoot"))
        // Every foot shadow lies at one depth and is drawn only where none lies yet, so a dense crowd does not blacken the ground.
        func state(_ f: MTLCompareFunction) -> MTLDepthStencilState { let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = f; d.isDepthWriteEnabled = true; return device.makeDepthStencilState(descriptor: d)! }
        (nearer, once) = (state(.lessEqual), state(.less)) }

    /// Cloth is dyed by its key colour, and coarser levels hold only averages of that: such a figure waits for the finest.
    private var dyed: Set<ModelID> = []
    private func lay() { closeUps.empty(); dyed = Set(costumes.lazy.filter { !$0.cloth.isEmpty }.flatMap { $0.frames.joined() }); poses = []; entries = []; builds = []; cloth = []; outfit = .init(repeating: 0, count: 256 * 32); var known: [ModelID: UInt32] = [:], runs: [UInt32] = []; clear()
        // First sixteen slots are the armour palette, before any costume's cloth offset.
        for i in 0..<16 { cloth.append(SIMD2(CrowdCostume.forged(CrowdCostume.plate, UInt32(i) << 24), 0)) }
        for c in costumes where c.frames.isEmpty { for p in 0..<32 { outfit[Int(c.kind) * 32 + p] = Self.tornOff } }
        for c in costumes where c.posture < 32 && c.frames.contains(where: { !$0.isEmpty }) {
            entries.append(SIMD4(UInt32(builds.count), 0, UInt32(cloth.count), UInt32(min(255, max(1, c.cloth.count))) | c.blood << 8)); cloth += (c.cloth.isEmpty ? [SIMD2(0x7A7F8A, 0x4A4E5A)] : c.cloth).map { SIMD2($0.x | (c.edged ? 1 << 24 : 0) | (c.fallen ? 1 << 25 : 0) | (c.clings ? 1 << 26 : 0) | (c.cloth.count > 1 ? 1 << 27 : 0) | (c.ownLegs ? 1 << 28 : 0) | (c.shines ? 1 << 29 : 0), $0.y) }
            for f in c.frames where !f.isEmpty { let run = f.map { id -> UInt32 in if let n = known[id] { return n }; known[id] = UInt32(poses.count); poses.append(Pose(id: id, joints: c.joints[id], recipe: c.close[id])); return UInt32(poses.count - 1) }
                builds.append(SIMD2(UInt32(runs.count), UInt32(run.count))); runs += run; entries[entries.count - 1].y += 1 }
            outfit[Int(c.kind) * 32 + Int(c.posture)] = UInt16(entries.count) }
        for k in 0..<256 where outfit[k * 32] != 0 { for p in 1..<32 where outfit[k * 32 + p] == 0 { outfit[k * 32 + p] = outfit[k * 32] } }
        // The tail of the immutable build table maps frames to unique poses.
        // Walk cycles and outfits share both the sheet and all sixteen fine offsets.
        let base = UInt32(builds.count)
        for i in builds.indices { builds[i].x += base }
        builds.append(contentsOf: runs.lazy.map { SIMD2($0, 0) })
        hasLargeFigures = costumes.contains { $0.ownLegs }
        cuts = builds.count
        if hasLargeFigures { builds += repeatElement(.zero, count: poses.count * 2) }
        buildTable = builds.isEmpty ? nil : device.buffer(builds)
        figureIDs = hasLargeFigures ? Set(known.keys) : []
        originals = originals.filter { figureIDs.contains($0.key) }
        clear() }
    private var buildTable: MTLBuffer?, active: [Int] = []
    private var hasLargeFigures = false
    private func clear() { used = 0; seen = -1; ways = [UInt32](repeating: .max, count: poses.count * 16); wantedWays = [UInt16](repeating: 0, count: poses.count); wayDirty = true
        active.removeAll(keepingCapacity: true)
        for i in poses.indices { poses[i].sheet = Sheet(); poses[i].level = -1; poses[i].fineSize = 0; poses[i].fineFoot = 0; poses[i].fineRecord = 0; poses[i].wantedAt = -1; poses[i].carvedAt = -1 } }
    func sleep() { steps.sleep(); sheets = nil; room = Self.share; depth = nil; lay() }
    var bytes: Int { steps.bytes + (sheets?.length ?? 0) }
    /// The models of all poses on screen, traced or not.
    var worn: [Int] { active.compactMap { poses[$0].number >= 0 ? poses[$0].number : nil } }
    /// Models the brick store must keep at full detail for the poses on screen.
    var needed: [(number: Int, level: Int)] { active.compactMap { i -> (Int, Int)? in
        let p = poses[i]; return p.number >= 0 && (p.level != 0 || p.carvedAt == latest) ? (p.number, 0) : nil
    } + closeUps.wanted }

    // The city doesn't need size variants. Keep only the game's actual figure sources,
    // including worn equipment; don't retain changes to ground or buildings.
    private var figureIDs: Set<ModelID> = [], originals: [ModelID: [Box]] = [:], cuts = 0
    func remember(_ changes: [SceneChange]) {
        guard hasLargeFigures else { return }
        for case let .define(id, boxes) in changes where figureIDs.contains(id) { originals[id] = boxes }
    }
    /// Which model a body wears now. The shader picks by the same arithmetic.
    private func basePose(_ b: CrowdBody) -> Int? { var o = outfit[Int(b.kind) * 32 + Int(min(b.posture, 31))], phase = Int(b.phase); if o == Self.tornOff { o = b.health & 7 < 6 ? outfit[Int(b.spare > 0 ? b.spare : b.health >> 4) * 32] : 0; phase = 0 }; guard o > 0, o != Self.tornOff, b.generation != 0 else { return nil }
        let e = entries[Int(o) - 1], f = builds[Int(e.x) + Int(b.look >> 8) % Int(e.y)]; return Int(builds[Int(f.x) + ((phase * Int(f.y)) >> 8)].x) }
    /// Four optional pose indices per original. Only cuts actually on screen get a
    /// sheet or bricks; the whole crowd in that outfit shares a single entry.
    func pose(_ b: CrowdBody, in world: World? = nil) -> Int? {
        guard let base = basePose(b) else { return nil }
        guard b.size != 0, b.size != 32, hasLargeFigures else { return base }
        let slot = FigureSize.slot(b.size), row = cuts + base * 2 + slot / 2
        let current = builds[row][slot & 1]
        if current != 0 { return Int(current) }
        let source = poses[base]
        guard let world, let boxes = originals[source.id] else { return base }
        let id = "cut.\(b.size).\(source.id)"
        let cut = FigureSize.cut(boxes, size: Float(b.size) / 32, joints: source.joints)
        if world.modelNumber(id) == nil { world.apply([.define(id, cut.boxes)], at: world.now) }
        let index = poses.count
        poses.append(Pose(id: id, joints: cut.joints, recipe: source.recipe.map { _ in
            FineFigure.Recipe(coarse: cut.boxes, lies: (cut.joints?.x ?? 0) < 0)
        }))
        if dyed.contains(source.id) { dyed.insert(id) }
        ways += repeatElement(.max, count: 16); wantedWays.append(0); wayDirty = true
        builds[row][slot & 1] = UInt32(index); buildTable = nil
        return index
    }
    private static let tornOff = UInt16.max
    /// Bodies that lack something, and the parts themselves, are traced on the spot and need their bricks as long as they are seen.
    private func isCarved(_ b: CrowdBody) -> Bool { b.flags & 63 != 0 || outfit[Int(b.kind) * 32] == Self.tornOff }
    private static func place(_ b: CrowdBody) -> SIMD3<Float> { SIMD3(Float(b.x), Float(b.y), Float(b.z)) * (texels / 64) }

    /// Trace the poses this frame needs and does not have. Returns whether any is still missing.
    private func prepare(_ step: CrowdSteps.Step, _ v: View, world: World, frame: Int, _ c: PassContext) -> Bool {
        let texel = Float(5.5 / 36), pixel = v.sample * Float(v.side), size = v.lattice > 0 ? v.lattice : texel * exp2(max(0, (log2(pixel / texel)).rounded(.down)))
        if size != cell { cell = size; clear() }
        // Below five pixels nobody can tell a pose.
        let close = 40 * texel / pixel >= 5, shows = CloseFigures.shows(v); guard close || hasLargeFigures, !poses.isEmpty else { return false }
        let shadows = world.drawn.contactShadows
        if seen != step.serial || seenView != v || shadows != casting { (seen, seenView, casting) = (step.serial, v, shadows); let pad = SIMD2<Float>(repeating: hasLargeFigures ? 64 : 12), low = v.low - pad, high = v.high + pad
            for i in active { wantedWays[i] = 0; poses[i].sheet.close = .zero; poses[i].sheet.record = 0; poses[i].wantedAt = -1; poses[i].carvedAt = -1 }
            active.removeAll(keepingCapacity: true)
            for b in step.rows where b.generation != 0 && (close || b.size > 32 || b.kind >= 32) {
                let at = Extent(low: Self.place(b), high: Self.place(b)).projected.low
                if all(at .> low) && all(at .< high), let p = pose(b, in: world) {
                    let laid = poses[p].isLaid, carved = laid || isCarved(b)
                    if shows, !laid { wantedWays[p] |= 1 << ((UInt16(b.yaw) + 8) >> 4 & 15) }
                    if poses[p].wantedAt != frame { poses[p].wantedAt = frame; active.append(p) }
                    if carved || shadows { poses[p].carvedAt = frame } } }
            active.sort(); latest = frame }
        var orders: [Order] = [], missing = false
        for i in active {
            guard let n = world.modelNumber(poses[i].id) else { continue }; if n != poses[i].number { poses[i].number = n; poses[i].level = -1; poses[i].sheet.offset = .max }
            if poses[i].carvedAt == latest { let r = world.store.resolve(n, 0); poses[i].sheet.record = r.level == 0 ? UInt32(r.record) : 0; if r.level != 0, !world.store.hasGivenUp(n, 0) { missing = true } } else { poses[i].sheet.record = 0 }
            if poses[i].isLaid { poses[i].sheet.body = SIMD4(8, poses[i].joints!.x, poses[i].joints!.y, 0); let b = world.store.bounds(n)
                // How far the figure reaches with what lies loose beside it.
                func byte(_ v: Float, _ r: FloatingPointRoundingRule) -> UInt32 { UInt32(min(255, max(0, (v + 64).rounded(r)))) }
                poses[i].sheet.size = byte(b.low.x, .down) | byte(b.high.x, .up) << 8 | byte(b.low.y, .down) << 16 | byte(b.high.y, .up) << 24; poses[i].sheet.foot = UInt32(max(0, b.high.z.rounded(.up))); continue }
            guard poses[i].level != 0 else { continue }; let r = world.store.resolve(n, 0); guard r.record != 0, r.level != poses[i].level else { missing = missing || !world.store.hasGivenUp(n, 0); continue }
            if r.level != 0, dyed.contains(poses[i].id) { missing = missing || !world.store.hasGivenUp(n, 0); continue }
            if orders.count == Self.tracesPerFrame { missing = true; break }
            let b = world.store.bounds(n), span = SIMD2(max(abs(b.low.x), abs(b.high.x)), max(abs(b.low.y), abs(b.high.y))), reach = hypot(span.x, span.y) * Float(2).squareRoot(), side = Int((reach * 5.5 / texels / cell).rounded(.up)) + 1
            let up = Int(((reach * 3.4 + max(0, b.high.z) * 5.5) / texels / cell).rounded(.up)) + 1, down = Int(((reach * 3.4 - min(0, b.low.z) * 5.5) / texels / cell).rounded(.up)) + 1, w = side * 2 + 1, h = up + down + 1, cells = w * h * 16
            guard w < 512, h < 512, cells * 8 <= Self.share else { continue }
            if poses[i].sheet.offset == .max { if (used + cells) * 8 > room, room < Self.most { room += Self.share }
                if (used + cells) * 8 > room {
                    // Start over with what is on screen now. If that alone is too much, the rest stays flat.
                    if poses.contains(where: { $0.sheet.offset != .max && $0.wantedAt != latest }) { clear(); orders = []; missing = true; break }; continue }
                let tall = b.high.z, j = poses[i].joints ?? SIMD3(tall * 0.36, tall * 0.72, 0)
                // Pack the pose's actual length and breadth in quarter texels, without brick padding.
                poses[i].footprint = UInt32((b.high.x - b.low.x) * 4) | UInt32((b.high.y - b.low.y) * 4) << 16
                poses[i].sheet = Sheet(offset: UInt32(used), size: UInt32(w | h << 16), foot: UInt32(side | up << 16), record: poses[i].sheet.record, body: SIMD4(tall, j.x, j.y, j.z)); used += cells }
            poses[i].level = r.level; let s = poses[i].sheet; orders.append(Order(record: UInt32(r.record), offset: s.offset, size: s.size, foot: s.foot, cell: cell)); if r.level != 0, !world.store.hasGivenUp(n, 0) { missing = true } }
        // Close up: the finer figure traced at half the cell, one direction at a time, only where a body in view is turned that way.
        // Until its direction is traced the coarse figure stands.
        var fineOrders: [Order] = []
        if shows { let asked = active.filter { poses[$0].recipe != nil }, ready = closeUps.serve(asked.map { (poses[$0].id, poses[$0].recipe!) }, world.store, frame: frame)
            missing = missing || ready.missing
            for i in asked { poses[i].sheet.close = .zero }
            let fineCell = cell * 0.5, grain = 1 / Float(FineFigure.grain)
            for (k, i) in asked.enumerated() { let n = ready.numbers[k]; guard n != 0 else { continue }
                if poses[i].fineNumber != n { poses[i].fineNumber = n; poses[i].fineSize = 0; poses[i].fineFoot = 0; poses[i].fineRecord = 0; for way in 0..<16 { ways[i * 16 + way] = .max }; wayDirty = true }
                let r = world.store.resolve(n, 0); guard r.record != 0, r.level == 0 else { missing = missing || !world.store.hasGivenUp(n, 0); continue }
                if poses[i].fineSize == 0 {
                    // The finer model's boxes are in half texels, its bounds too: bring them back to texels before sizing the sheet.
                    let b = world.store.bounds(n), low = b.low * grain, high = b.high * grain, span = SIMD2(max(abs(low.x), abs(high.x)), max(abs(low.y), abs(high.y))), reach = hypot(span.x, span.y) * Float(2).squareRoot(), side = Int((reach * 5.5 / texels / fineCell).rounded(.up)) + 1
                    let up = Int(((reach * 3.4 + max(0, high.z) * 5.5) / texels / fineCell).rounded(.up)) + 1, down = Int(((reach * 3.4 - min(0, low.z) * 5.5) / texels / fineCell).rounded(.up)) + 1, w = side * 2 + 1, h = up + down + 1
                    guard w < 512, h < 512, w * h * 8 <= Self.share else { continue }
                    poses[i].fineSize = UInt32(w | h << 16); poses[i].fineFoot = UInt32(side | up << 16)
                }
                poses[i].fineRecord = UInt32(r.record)
                poses[i].sheet.close = SIMD4(0, poses[i].fineSize, poses[i].fineFoot, poses[i].fineRecord)
                let w = Int(poses[i].fineSize & 0xFFFF), h = Int(poses[i].fineSize >> 16), cells = w * h
                var mask = wantedWays[i]
                while mask != 0 { let way = mask.trailingZeroBitCount; mask &= mask - 1
                    guard ways[i * 16 + way] == .max else { continue }
                    guard fineOrders.count < Self.finePerFrame else { missing = true; continue }
                    if (used + cells) * 8 > room, room < Self.most { room += Self.share }
                    guard (used + cells) * 8 <= room else { missing = true; continue }
                    ways[i * 16 + way] = UInt32(used); wayDirty = true
                    fineOrders.append(Order(record: poses[i].fineRecord, offset: UInt32(used), size: poses[i].fineSize, foot: poses[i].fineFoot, cell: fineCell, pad0: 0.5, way: UInt32(way)))
                    used += cells } }
        } else if closeUps.isInUse { closeUps.rest(); for i in poses.indices { poses[i].sheet.close = .zero } }
        if shadows { for i in active { let span = poses[i].footprint; poses[i].sheet.close.x = span } }
        let coarseOrders = orders.count
        orders += fineOrders
        if !orders.isEmpty { tally.traced += orders.count
            if sheets?.length ?? 0 < room { let old = sheets; sheets = device.makeBuffer(length: room, options: .storageModePrivate)
                if let old, let sheets, let b = c.commands.makeBlitCommandEncoder() { b.copy(from: old, sourceOffset: 0, to: sheets, destinationOffset: 0, size: old.length); b.endEncoding() } }
            let e = c.commands.compute("crowd poses")!; e.setComputePipelineState(tracing); c.use(e); e.setBuffer(c.scene, offset: c.sceneOffset, index: 1); e.setBuffer(sheets, offset: 0, index: 2)
            for (k, var o) in orders.enumerated() { e.setBytes(&o, length: MemoryLayout<Order>.stride, index: 3); e.dispatchThreads(MTLSize(width: Int(o.size & 0xFFFF), height: Int(o.size >> 16), depth: k < coarseOrders ? 16 : 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)) }; e.endEncoding() }
        return missing }
    private var latest = 0, casting = false
    let closeUps = CloseFigures()

    /// Over the lit picture and the water, under smoke and rain. Returns whether something on screen is still on its way.
    /// `among`: draws more into the same pass, against the bodies' depth.
    func draw(_ c: PassContext, _ v: View, world: World, table: SkyTable, into target: MTLTexture, _ block: FrameArena.Block, among: ((MTLRenderCommandEncoder) -> Void)?) -> Bool {
        var now = entries.isEmpty ? nil : steps.current(c.time)
        if let (from, to, _) = now { let steps = steps; c.commands.addCompletedHandler { _ in steps.finished(from, to) }; if to.count == 0 { now = nil } }
        guard now != nil || among != nil else { return false }
        let missing = now.map { prepare($0.to, v, world: world, frame: world.frame, c) } ?? false
        if depth == nil || depth!.width != target.width || depth!.height != target.height { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: target.width, height: target.height, mipmapped: false); d.usage = .renderTarget; d.storageMode = .memoryless; depth = device.makeTexture(descriptor: d) }
        let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = target; p.colorAttachments[0].loadAction = .load; p.colorAttachments[0].storeAction = .store; p.depthAttachment.texture = depth; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1; p.depthAttachment.storeAction = .dontCare
        guard let e = c.commands.render("crowd", p) else { return missing }; if let now { drawBodies(e, c, v, table, block, now) }; among?(e); e.endEncoding(); return missing }
    /// From afar a crowd in many coats is confetti, so there everyone wears one quiet tone. All of it up to a zoom of 0.8, two thirds at 1.2, where heads and legs begin to show, nothing from 1.8.
    static func calm(_ zoom: Float) -> Float { let t = simd_clamp(1.8 - zoom, 0, 1); return t * t * (3 - 2 * t) }
    private func drawBodies(_ e: MTLRenderCommandEncoder, _ c: PassContext, _ v: View, _ table: SkyTable, _ block: FrameArena.Block, _ now: (from: CrowdSteps.Step?, to: CrowdSteps.Step, u: Float)) {
        let (from, to, u) = now, blank = sheets ?? c.rays; c.use(e); tally.drawn = to.count
        var F = c.frame, V = View2(step: SIMD4(u, cell, v.sample * Float(v.side), Self.calm(v.zoom)), target: SIMD4(Float(c.viewport.x), Float(c.viewport.y), 0, 0), counts: SIMD4(UInt32(from?.count ?? 0), UInt32(to.count), hasLargeFigures ? UInt32(cuts) : 0, 0))
        if buildTable == nil, !builds.isEmpty { buildTable = device.buffer(builds) }
        guard let buildTable else { return }
        let tables = [block.put(outfit), block.put(entries), (buildTable, 0), block.put(poses.map(\.sheet)), block.put(cloth)], old = from ?? to
        e.setVertexBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setFragmentBytes(&F, length: MemoryLayout<FrameConstants>.stride, index: 0); e.setVertexBytes(&V, length: MemoryLayout<View2>.stride, index: 4); e.setFragmentBytes(&V, length: MemoryLayout<View2>.stride, index: 4)
        if wayDirty || wayTable == nil {
            wayTable = device.buffer(ways); wayDirty = false
        }
        for (i, b) in [(c.scene, c.sceneOffset), (old.buffer, 0), (to.buffer, 0)].enumerated() { e.setVertexBuffer(b.0, offset: b.1, index: i + 1) }
        for (i, b) in ([(c.rays, 0), (c.layer, 0), (c.tiles, c.tilesOffset)] + tables).enumerated() { e.setVertexBuffer(b.0, offset: b.1, index: i + 5) }
        e.setVertexBuffer(wayTable!, offset: 0, index: 14); e.setVertexBuffer(corpses, offset: 0, index: 15)
        table.values.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 13); e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 13) }
        for (i, b) in [(c.scene, c.sceneOffset), (blank, 0)].enumerated() { e.setFragmentBuffer(b.0, offset: b.1, index: i + 1) }; e.setFragmentBuffer(corpses, offset: 0, index: 9); for (i, b) in [(c.rays, 0), (c.layer, 0), (c.tiles, c.tilesOffset)].enumerated() { e.setFragmentBuffer(b.0, offset: b.1, index: i + 5) }
        func quads(_ pipe: MTLRenderPipelineState, _ d: MTLDepthStencilState) { e.setRenderPipelineState(pipe); e.setDepthStencilState(d); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: to.count) }
        if c.frame.sunRay.w > 0, c.frame.sunRay.w > 1 || 40 * Float(5.5 / 36) / (v.sample * Float(v.side)) >= 5 { quads(feet, once) }; quads(bodies, nearer)
        guard poses.contains(where: \.isLaid) else { return }; var rows: [UInt32] = []; for (i, b) in to.rows.enumerated() where b.generation != 0 { if let p = pose(b), poses[p].isLaid { rows.append(UInt32(i)) } }
        guard !rows.isEmpty, let list = device.makeBuffer(bytes: rows, length: rows.count * 4, options: .storageModeShared) else { return }
        e.setVertexBuffer(list, offset: 0, index: 16); e.setRenderPipelineState(fallen); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: CorpsePose.pieces * 6, instanceCount: rows.count) }

    /// What became of the newest step on its way to the picture. The GPU must be idle.
    func census(_ v: View?, _ world: World, _ ray: (Int, Int) -> Ray) -> String {
        let defined = poses.filter { world.modelNumber($0.id) != nil }.count, resident = poses.filter { p in world.modelNumber(p.id).map { world.store.resolve($0, 0).record != 0 } ?? false }.count, sheets = poses.filter { $0.sheet.offset != .max }.count, views = ways.filter { $0 != .max }.count
        let looks = "\(costumes.count) costumes, \(poses.count) poses: \(defined) defined, \(resident) resident, \(sheets) traced, \(views) finer views in \((used * 8) >> 20) MB"
        guard let step = steps.held() else { return "no step; \(looks)" }; defer { steps.finished(nil, step) }
        var living = 0, dressed = 0, seen = 0, hidden = 0, grounded = 0, off: [Float] = [], kinds: [UInt8: Int] = [:], bins: [SIMD2<Int>: Int] = [:]
        for b in step.rows where b.generation != 0 { living += 1; kinds[b.kind, default: 0] += 1; guard pose(b) != nil else { continue }; dressed += 1; let at = Self.place(b); bins[SIMD2(Int(at.x / texels / 8), Int(at.y / texels / 8)), default: 0] += 1
            guard let v else { continue }; let q = SIMD2<Int>(((Extent(low: at, high: at).projected.low - View.base) / v.sample).rounded(.down)); guard all(q .>= v.origin), all(q .< v.origin &+ v.size) else { continue }
            seen += 1; let z = ray(q.x, q.y).s * (2 * 3.4 / 5.5); if z > at.z + 8 { hidden += 1 } else if z > at.z - 8 { grounded += 1 } else { off.append(at.z - z) } }
        let most = bins.max { ($0.value, $1.key.x, $1.key.y) < ($1.value, $0.key.x, $0.key.y) }.map { "\($0.value) about \($0.key.x * 8 + 4),\($0.key.y * 8 + 4)" } ?? "none"
        return "step \(step.serial) of \(steps.taken): \(step.count) rows, \(living) outside (kind:count \(kinds.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " "))), \(dressed) dressed; \(looks); in view \(seen): \(grounded) on the surface drawn there, \(hidden) behind something, \(off.count) above it\(off.max().map { " by up to \($0 / texels) units" } ?? ""); last draw \(tally.drawn) rows; densest \(most)" }

    /// The nearest body whose picture covers a point, given how near the scene itself is there (texels along the view ray).
    func pick(_ at: SIMD2<Float>, pixel: Float, behind s: Float) -> (row: Int, generation: UInt8)? { guard let step = steps.held() else { return nil }; defer { steps.finished(nil, step) }
        var best = s - 0.5, found: (Int, UInt8)?; for (i, b) in step.rows.enumerated() { guard let p = pose(b) else { continue }; let tall = max(poses[p].sheet.body.x, 8), wide = max(tall * 0.22 * 5.5 / texels, pixel * 1.5), foot = Extent(low: Self.place(b), high: Self.place(b)).projected.low
            guard abs(at.x - foot.x) <= wide, at.y <= foot.y + wide * 0.6, at.y >= foot.y - max(tall * 5.5 / texels, pixel * 2) - wide * 0.6 else { continue }
            let near = (foot.y - at.y) * texels / 6.8 + Self.place(b).z / Float(2 * 3.4 / 5.5); if near >= best { best = near; found = (i, b.generation) } }
        return found }
}

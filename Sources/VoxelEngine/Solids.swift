import Foundation
import Synchronization
import simd

/// Equal records are kept once and counted. Numbers start at 0 and stay the same while a record lives; memory is reserved whole and touched on use,
/// so the pointers a question holds never move.
final class Pool {
    let width: Int, words: UnsafeMutablePointer<UInt64>
    private let refs: UnsafeMutablePointer<UInt32>, room: Int
    private var table: UnsafeMutablePointer<UInt32>, mask: Int, high = 0, free: [UInt32] = []
    private(set) var live = 0
    init(width: Int, room: Int) { (self.width, self.room, mask) = (width, room, 1023)
        words = calloc(room * width, 8)!.bindMemory(to: UInt64.self, capacity: room * width); refs = calloc(room, 4)!.bindMemory(to: UInt32.self, capacity: room); table = calloc(1024, 4)!.bindMemory(to: UInt32.self, capacity: 1024) }
    deinit { Foundation.free(words); Foundation.free(refs); Foundation.free(table) }
    var bytes: Int { high * (width * 8 + 4) + (mask + 1) * 4 + free.capacity * 4 }

    private func slot(_ r: UnsafePointer<UInt64>) -> Int { var h: UInt64 = 0x9E37_79B9_7F4A_7C15; for k in 0..<width { h = (h ^ r[k]) &* 0xff51_afd7_ed55_8ccd; h ^= h >> 32 }; return Int(truncatingIfNeeded: h) & mask }
    /// The number of a record, held once more. `fresh`: nobody had it before. Nil when the pool is full.
    func intern(_ r: UnsafePointer<UInt64>) -> (at: Int, fresh: Bool)? {
        var s = slot(r); while table[s] != 0 { let i = Int(table[s]) - 1; if memcmp(words + i * width, r, width * 8) == 0 { refs[i] += 1; return (i, false) }; s = (s + 1) & mask }
        guard !free.isEmpty || high < room else { return nil }
        let i = free.popLast().map(Int.init) ?? { high += 1; return high - 1 }()
        (words + i * width).update(from: r, count: width); refs[i] = 1; live += 1; table[s] = UInt32(i + 1); if live * 3 > mask * 2 { grow() }; return (i, true) }
    func hold(_ i: Int) { refs[i] += 1 }
    /// True when that was the last holder. The record can still be read until the next `intern`.
    func drop(_ i: Int) -> Bool { refs[i] -= 1; guard refs[i] == 0 else { return false }
        var s = slot(words + i * width); while Int(table[s]) != i + 1 { s = (s + 1) & mask }
        // Close the gap, so that every record is still found by walking from its own slot.
        var hole = s, k = (s + 1) & mask; table[s] = 0
        while table[k] != 0 { let home = slot(words + (Int(table[k]) - 1) * width); if (k &- home) & mask >= (k &- hole) & mask { table[hole] = table[k]; table[k] = 0; hole = k }; k = (k + 1) & mask }
        free.append(UInt32(i)); live -= 1; return true }
    private func grow() { let old = table, n = mask + 1; mask = n * 2 - 1; table = calloc(n * 2, 4)!.bindMemory(to: UInt32.self, capacity: n * 2)
        for k in 0..<n where old[k] != 0 { var s = slot(words + (Int(old[k]) - 1) * width); while table[s] != 0 { s = (s + 1) & mask }; table[s] = old[k] }; Foundation.free(old) }
}

/// Every distinct brick of the city, and every distinct cube of 4 x 4 x 4 bricks. Houses share their fronts, and most of a house is all wall or all air.
/// Words, for bricks and cubes alike: 0 empty, 1...9 full of material (word - 1), else a record of its own, counted from 10.
final class Quarry {
    static let own: UInt32 = 10
    /// 8 slices, then base material | (first skin + 1) << 8. A skin: 8 slices of voxels made of another material, then that | (next skin + 1) << 8.
    /// Held while records come and go. Reading needs no lock: a record moves nowhere, and a shape is shown to readers only when it is whole.
    let gate = NSLock(); var built = 0
    let bricks = Pool(width: 9, room: 1 << 21), skins = Pool(width: 9, room: 1 << 20), cubes = Pool(width: 32, room: 1 << 19)
    var bytes: Int { bricks.bytes + skins.bytes + cubes.bytes }
    typealias Skin = (voxels: Mask, material: UInt8)

    /// Full, or out of room: then better solid than gone.
    func brick(_ all: Mask, _ base: UInt8, _ others: [Skin]) -> UInt32 {
        if all == .zero { return 0 }; if others.isEmpty, all == Mask(repeating: .max) { return UInt32(base) + 1 }
        var chain: UInt64 = 0
        for s in others.reversed() { guard let k = record(s.voxels, UInt64(s.material) | chain << 8, skins) else { continue }; if !k.fresh, chain != 0 { dropSkins(chain) }; chain = UInt64(k.at) + 1 }
        guard let b = record(all, UInt64(base) | chain << 8, bricks) else { dropSkins(chain); return UInt32(base) + 1 }
        if !b.fresh { dropSkins(chain) }; return UInt32(b.at) + Self.own }
    private func record(_ m: Mask, _ last: UInt64, _ pool: Pool) -> (at: Int, fresh: Bool)? { withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 9) { r in for z in 0..<8 { r[z] = m[z] }; r[8] = last; return pool.intern(r.baseAddress!) } }
    private func dropSkins(_ first: UInt64) { var k = first; while k != 0 { let i = Int(k) - 1, next = skins.words[i * 9 + 8] >> 8; guard skins.drop(i) else { return }; k = next } }
    func read(_ word: UInt32) -> (all: Mask, base: UInt8, others: [Skin]) {
        guard word >= Self.own else { return (word == 0 ? .zero : Mask(repeating: .max), UInt8(max(1, word) - 1), []) }
        func mask(_ p: UnsafeMutablePointer<UInt64>) -> Mask { var m = Mask.zero; for z in 0..<8 { m[z] = p[z] }; return m }
        let p = bricks.words + Int(word - Self.own) * 9; var out: [Skin] = [], k = p[8] >> 8
        while k != 0 { let s = skins.words + (Int(k) - 1) * 9; out.append((mask(s), UInt8(s[8] & 255))); k = s[8] >> 8 }
        return (mask(p), UInt8(p[8] & 255), out) }
    func dropBrick(_ word: UInt32) { guard word >= Self.own else { return }; let i = Int(word - Self.own), chain = bricks.words[i * 9 + 8] >> 8; if bricks.drop(i) { dropSkins(chain) } }

    /// Takes over the caller's hold on the 64 bricks.
    func cube(_ w: UnsafeMutablePointer<UInt32>) -> UInt32 {
        if w[0] < Self.own, (1..<64).allSatisfy({ w[$0] == w[0] }) { return w[0] }
        let k = UnsafeMutableRawPointer(w).withMemoryRebound(to: UInt64.self, capacity: 32) { cubes.intern($0) }
        guard let k else { for i in 0..<64 { dropBrick(w[i]) }; return 1 }
        if !k.fresh { for i in 0..<64 { dropBrick(w[i]) } }; return UInt32(k.at) + Self.own }
    func words(_ cube: UInt32) -> UnsafeMutablePointer<UInt32> { UnsafeMutableRawPointer(cubes.words + Int(cube - Self.own) * 32).assumingMemoryBound(to: UInt32.self) }
    func holdCube(_ c: UInt32) { if c >= Self.own { cubes.hold(Int(c - Self.own)) } }
    func dropCube(_ c: UInt32) { guard c >= Self.own else { return }; let w = (0..<64).map { words(c)[$0] }; if cubes.drop(Int(c - Self.own)) { w.forEach(dropBrick) } }
}

/// Where voxels are and what they are made of, for one model or one damaged copy of it. No paint.
/// Its place and size are known at once. Its bricks are cut when somebody first asks about one, from whichever thread that is.
final class Shape: @unchecked Sendable { // `source` and the bricks change only under the quarry's gate, or while nobody asks
    /// The raw pointers a question needs. Valid as long as the shape lives and is not edited.
    struct View { var top: UnsafeMutablePointer<UInt32>, cubes: UnsafeMutablePointer<UInt32>, bricks, skins: UnsafeMutablePointer<UInt64>, origin, dims, across: SIMD3<Int32> }
    static let own = Quarry.own
    let frame: Frame3, view: View, cut: UnsafeMutablePointer<Atomic<Bool>>
    /// What tells this solid from another, whatever its colours.
    let key: UInt64
    private let quarry: Quarry, count: Int, slabs: () -> [Slab]
    private var damaged = false
    var bytes: Int { count * 4 + 160 }

    init(_ f: Frame3, key: UInt64, _ q: Quarry, _ slabs: @escaping () -> [Slab]) { (frame, self.key, quarry, self.slabs) = (f, key, q, slabs); let d = SIMD3<Int32>(truncatingIfNeeded: f.dims(0)), a = (d &+ 3) &>> 2; count = max(1, Int(a.x) * Int(a.y) * Int(a.z))
        let top = UnsafeMutablePointer<UInt32>.allocate(capacity: count); top.initialize(repeating: 0, count: count); cut = .allocate(capacity: 1); cut.initialize(to: Atomic(false))
        view = View(top: top, cubes: UnsafeMutableRawPointer(q.cubes.words).assumingMemoryBound(to: UInt32.self), bricks: q.bricks.words, skins: q.skins.words, origin: SIMD3<Int32>(truncatingIfNeeded: f.origin), dims: d, across: a) }
    /// A copy that may be damaged. It shares everything until then.
    convenience init(copy s: Shape) { s.ready(); self.init(s.frame, key: s.key, s.quarry, s.slabs); quarry.gate.withLock { for i in 0..<count { view.top[i] = s.view.top[i]; quarry.holdCube(view.top[i]) } }; damaged = true; cut.pointee.store(true, ordering: .releasing) }
    deinit { quarry.gate.withLock { empty() }; view.top.deallocate(); cut.deinitialize(count: 1); cut.deallocate() }
    /// Under the gate.
    private func empty() { for i in 0..<count { quarry.dropCube(view.top[i]); view.top[i] = 0 } }
    /// Give the bricks back until somebody asks again. Not while anybody asks, and never for a damaged copy. Somebody may be cutting them meanwhile.
    func forget() { quarry.gate.withLock { guard !damaged, cut.pointee.load(ordering: .relaxed) else { return }; cut.pointee.store(false, ordering: .relaxed); empty() } }
    var isCut: Bool { cut.pointee.load(ordering: .acquiring) }
    @inline(__always) func ready() { if !cut.pointee.load(ordering: .acquiring) { build() } }
    @inline(never) private func build() { quarry.gate.withLock { guard !cut.pointee.load(ordering: .relaxed) else { return }; fill(slabs()); quarry.built += 1; cut.pointee.store(true, ordering: .releasing) } }

    /// Later slabs win, as in the picture.
    private func fill(_ slabs: [Slab]) {
        let q = quarry, d = frame.dims(0), o = frame.origin, cells = d.x * d.y * d.z
        // -1 empty, -2 - m full of material m, else a record of 72 words: eight slices for each of the nine materials, no voxel in two of them.
        var ref = [Int32](repeating: -1, count: cells), records: [UInt64] = [], has: [UInt16] = []
        for s in slabs {
            let lo = SIMD3<Int>(truncatingIfNeeded: s.low) &- o, hi = SIMD3<Int>(truncatingIfNeeded: s.high) &- o, m = Int(s.paint >> 24 & 15)
            guard lo.x < hi.x, lo.y < hi.y, lo.z < hi.z else { continue }
            for bz in lo.z >> 3...(hi.z - 1) >> 3 { for by in lo.y >> 3...(hi.y - 1) >> 3 { for bx in lo.x >> 3...(hi.x - 1) >> 3 {
                let i = (bz * d.y + by) * d.x + bx, b = SIMD3(bx, by, bz) &* 8
                let a = SIMD3(max(lo.x - b.x, 0), max(lo.y - b.y, 0), max(lo.z - b.z, 0)), e = SIMD3(min(hi.x - b.x, 8), min(hi.y - b.y, 8), min(hi.z - b.z, 8)), whole = a == .zero && e == SIMD3(repeating: 8)
                if ref[i] < 0 { if whole { ref[i] = -2 - Int32(m); continue }; if ref[i] == -2 - Int32(m) { continue }
                    let was = Int(-2 - ref[i]); ref[i] = Int32(has.count); has.append(was < 0 ? 0 : 1 << UInt16(was)); records.append(contentsOf: repeatElement(0, count: 72))
                    if was >= 0 { for z in 0..<8 { records[records.count - 72 + was * 8 + z] = .max } } }
                // The same rectangle in every slice it reaches: one row of x, repeated along y.
                let row = (UInt64(1) << UInt64(e.x - a.x) - 1) << UInt64(a.x); var area: UInt64 = 0; for y in a.y..<e.y { area |= row << UInt64(y * 8) }
                let at = Int(ref[i]) * 72, others = has[Int(ref[i])] & ~(1 << UInt16(m)); has[Int(ref[i])] |= 1 << UInt16(m)
                records.withUnsafeMutableBufferPointer { p in for z in a.z..<e.z { var k = others; while k != 0 { p[at + k.trailingZeroBitCount * 8 + z] &= ~area; k &= k - 1 }; p[at + m * 8 + z] |= area } }
            } } } }
        func brick(_ i: Int) -> UInt32 { if ref[i] < 0 { return ref[i] == -1 ? 0 : UInt32(-1 - ref[i]) }
            let at = Int(ref[i]) * 72
            return records.withUnsafeBufferPointer { p in var all = Mask.zero, base = 0, most = 0, others: [Quarry.Skin] = []
                func slices(_ m: Int) -> Mask { var v = Mask.zero; for z in 0..<8 { v[z] = p[at + m * 8 + z] }; return v }
                var k = has[Int(ref[i])]; while k != 0 { let m = k.trailingZeroBitCount, v = slices(m); k &= k - 1; all |= v; var n = 0; for z in 0..<8 { n += v[z].nonzeroBitCount }; if n > most { (base, most) = (m, n) } }
                k = has[Int(ref[i])] & ~(1 << UInt16(base)); while k != 0 { let m = k.trailingZeroBitCount, v = slices(m); k &= k - 1; if v != .zero { others.append((v, UInt8(m))) } }
                return q.brick(all, UInt8(base), others) } }
        let a = SIMD3<Int>(truncatingIfNeeded: view.across)
        withUnsafeTemporaryAllocation(byteCount: 256, alignment: 8) { raw in let w = raw.bindMemory(to: UInt32.self).baseAddress!
            for z in 0..<a.z { for y in 0..<a.y { for x in 0..<a.x {
                for k in 0..<64 { let c = SIMD3(x * 4 + k & 3, y * 4 + k >> 2 & 3, z * 4 + k >> 4); w[k] = c.x < d.x && c.y < d.y && c.z < d.z ? brick((c.z * d.y + c.y) * d.x + c.x) : 0 }
                view.top[(z * a.y + y) * a.x + x] = q.cube(w) } } } } }

    /// Take a cut's voxels out. `gone` counts them by height above the frame's origin.
    func carve(_ c: Cut, gone: UnsafeMutablePointer<Int>? = nil) {
        ready(); quarry.gate.lock(); defer { quarry.gate.unlock() }
        let r = c.reach, o = frame.origin, d = frame.dims(0), size = d &* 8
        let y0 = max(r.low.y - o.y, 0), y1 = min(r.high.y - o.y, size.y), z0 = max(max(r.low.z, c.floor) - o.z, 0), z1 = min(r.high.z - o.z, size.z)
        guard y0 < y1, z0 < z1 else { return }
        var out: [SIMD3<Int32>: Mask] = [:] // what to take from each brick
        for z in z0..<z1 { for y in y0..<y1 { guard let run = c.row(y + o.y, z + o.z, 0) else { continue }
            let a = max(run.0 - o.x, 0), b = min(run.1 - o.x, size.x - 1); guard a <= b else { continue }
            for bx in a >> 3...b >> 3 { let from = max(a - bx * 8, 0), to = min(b - bx * 8, 7); out[SIMD3(Int32(bx), Int32(y >> 3), Int32(z >> 3)), default: .zero][z & 7] |= ((UInt64(1) << UInt64(to - from + 1)) - 1) << UInt64((y & 7) * 8 + from) } } }
        for (cube, list) in Dictionary(grouping: out, by: { $0.key &>> 2 }) { let at = Int((cube.z * view.across.y + cube.y) * view.across.x + cube.x), old = view.top[at]; if old == 0 { continue }
            withUnsafeTemporaryAllocation(byteCount: 256, alignment: 8) { raw in let w = raw.bindMemory(to: UInt32.self).baseAddress!
                for k in 0..<64 { w[k] = old < Self.own ? old : quarry.words(old)[k]; if w[k] >= Self.own { quarry.bricks.hold(Int(w[k] - Self.own)) } }
                // A cube of solid rock may reach past the model's last brick; nothing is there to be seen, and nothing asks there.
                for (cell, taken) in list { let k = Int((cell.z & 3) * 16 + (cell.y & 3) * 4 + (cell.x & 3)), was = w[k]; if was == 0 { continue }
                    let b = quarry.read(was), left = b.all & ~taken; if left == b.all { continue }
                    if let gone { for z in 0..<8 { gone[Int(cell.z) * 8 + z] += (b.all[z] & taken[z]).nonzeroBitCount } }
                    w[k] = quarry.brick(left, b.base, b.others.compactMap { let m = $0.voxels & left; return m == .zero ? nil : (m, $0.material) }); quarry.dropBrick(was) }
                view.top[at] = quarry.cube(w); quarry.dropCube(old) } } }

    /// What the renderer's Damage.floor finds: the height below which `fraction` of everything ever cut away lies.
    func floor(_ cuts: [Cut], _ fraction: Float) -> Int {
        guard fraction > 0, !cuts.isEmpty else { return .min }
        let work = Shape(copy: self), n = frame.dims(0).z * 8, gone = UnsafeMutablePointer<Int>.allocate(capacity: n); gone.initialize(repeating: 0, count: n); defer { gone.deallocate() }
        for var c in cuts { c.floor = .min; work.carve(c, gone: gone) }
        let goal = Int((Float((0..<n).reduce(0) { $0 + gone[$1] }) * fraction).rounded(.up)); var sum = 0
        // The renderer starts counting at the lowest brick the cuts touch, so an empty damage ends there too.
        let start = max(0, (cuts.map(\.reach.low.z).min()! - frame.origin.z) >> 3 * 8)
        for z in start..<max(start, n) { sum += gone[z]; if sum >= goal { return frame.origin.z + z + 1 } }
        return frame.origin.z + n }
}

extension Shape.View {
    /// `c` counts from the origin.
    @inline(__always) func inside(_ c: SIMD3<Int32>) -> Bool { c.x >= 0 && c.y >= 0 && c.z >= 0 && c.x >> 3 < dims.x && c.y >> 3 < dims.y && c.z >> 3 < dims.z }
    @inline(__always) func cube(_ x: Int32, _ y: Int32, _ z: Int32) -> UInt32 { top[Int(((z >> 2) * across.y + (y >> 2)) * across.x + (x >> 2))] }
    /// The word of a brick inside the model.
    @inline(__always) func word(_ x: Int32, _ y: Int32, _ z: Int32) -> UInt32 { let c = cube(x, y, z)
        return c < Shape.own ? c : cubes[Int(c - Shape.own) * 64 + Int((z & 3) << 4 | (y & 3) << 2 | (x & 3))] }
    @inline(__always) func slices(_ word: UInt32) -> UnsafeMutablePointer<UInt64> { bricks + Int(word - Shape.own) * 9 }
    @inline(__always) func has(_ c: SIMD3<Int32>) -> Bool { guard inside(c) else { return false }; let id = word(c.x >> 3, c.y >> 3, c.z >> 3)
        return id < Shape.own ? id != 0 : slices(id)[Int(c.z & 7)] >> UInt64((c.y & 7) * 8 + (c.x & 7)) & 1 != 0 }
    func material(_ c: SIMD3<Int32>) -> Material { let id = word(c.x >> 3, c.y >> 3, c.z >> 3); if id < Shape.own { return Material(rawValue: UInt8(max(1, id) - 1)) ?? .matte }
        let info = slices(id)[8], bit = UInt64((c.y & 7) * 8 + (c.x & 7)); var k = info >> 8
        while k != 0 { let s = skins + (Int(k) - 1) * 9; if s[Int(c.z & 7)] >> bit & 1 != 0 { return Material(rawValue: UInt8(s[8] & 255)) ?? .matte }; k = s[8] >> 8 }
        return Material(rawValue: UInt8(info & 255)) ?? .matte }
}

extension LocalEdit {
    /// Carry an edit into the voxels of one instance.
    init(_ e: Edit, in i: Instance) { let a = Float(i.yaw & 15) * .pi / 8, c = cos(a), s = sin(a)
        func local(_ p: SIMD3<Float>) -> SIMD3<Float> { var q = (p - i.position) * texels; q.z -= simd_dot(q.xy, i.tilt); return SIMD3(c * q.x + s * q.y, c * q.y - s * q.x, q.z) / i.scale }
        self = switch e { case let .sphere(centre, radius, char): .sphere(centre: local(centre), radius: radius * texels / i.scale, char: char)
            case let .box(low, high, char): .box(centre: local((low + high) / 2), half: (high - low) / 2 * texels / i.scale, yaw: -a, char: char)
            case let .restore(f): .restore(fraction: f) } }
}

/// The solid part of the scene, told by the same changes as the renderer and cut by the same arithmetic, but owned by the simulation:
/// asking never waits for a frame, and drawing never changes an answer. Everything is at full detail from the first question.
///
/// `apply` and `tick` are called between steps. In between any number of threads may ask.
public final class SolidWorld: WorldQuery, @unchecked Sendable {
    /// What a question reads; no references, so asking never touches a retain count.
    private struct Solid { var view: Shape.View, shape: Unmanaged<Shape>, cut: UnsafeMutablePointer<Atomic<Bool>>, pivot: SIMD3<Float>, cos, sin, scale: Float, tilt: SIMD2<Float>, low, high: SIMD3<Float>, rect: SIMD4<Int32>, id: InstanceID
        @inline(__always) func local(_ q: SIMD3<Float>) -> SIMD3<Float> { var d = q - pivot; d.z -= d.x * tilt.x + d.y * tilt.y
            return SIMD3(cos * d.x + sin * d.y, cos * d.y - sin * d.x, d.z) / scale - SIMD3<Float>(view.origin) }
        @inline(__always) func has(_ c: SIMD3<Int32>) -> Bool { ready(); return view.has(c) }
        @inline(__always) func ready() { if !cut.pointee.load(ordering: .acquiring) { shape._withUnsafeGuaranteedRef { $0.ready() } } }
        @inline(__always) func turned(_ v: SIMD2<Float>) -> SIMD2<Float> { SIMD2(cos * v.x - sin * v.y, sin * v.x + cos * v.y) } }
    /// A model as told: its boxes if no file has them, else the name of its content there.
    private final class Model { let frame: Frame3, key: UInt64, slabs: [Slab]?, content: ContentHash; var shape: Shape?
        init(_ s: [Slab], _ bake: BakeFile?) { frame = Frame3(s); content = ContentHash(s); slabs = bake?.model(content) == nil ? s : nil
            // Only shape and material count, so a building with other windows lit is still the same solid.
            var h = ContentHash(); for b in s { for v in [b.low, b.high] { h.mix(UInt64(UInt16(bitPattern: v.x)) | UInt64(UInt16(bitPattern: v.y)) << 16 | UInt64(UInt16(bitPattern: v.z)) << 32) }; h.mix(b.paint >> 24 & 15) }; key = h.a ^ h.b &* 0x9E37_79B9_7F4A_7C15 } }
    private struct Owner { var latest: Instance, taken: Instance, base, shape: Shape, cuts: [Cut] = [], changed = -1000, takenAt = -1000, waiting = false, fuss = 0
        /// Steps it must rest before its next change counts.
        var patience: Int { min(600, SolidWorld.patience << fuss) } }

    private var solids: UnsafeMutablePointer<Solid>, capacity = 1024, used = 0, owners: [Owner?] = [], free: [Int] = [], rows: [InstanceID: Int] = [:], waiting: Set<InstanceID> = []
    private var models: [ModelID: Model] = [:], shapes: [UInt64: Weak] = [:], terrain = Terrain()
    /// Rows by the model most recently requested, including moves still waiting to be taken.
    private var users: [ModelID: Set<Int>] = [:]
    private struct Weak { weak var shape: Shape? }
    private let bake: BakeFile?, quarry = Quarry()
    // 2-unit cells over the simulation's whole range, +-512 units.
    private static let side: Int32 = 512, cell: Float = 2 * texels, reach: Float = 512 * texels
    private var cells = [[Int32]](repeating: [], count: 512 * 512)
    private var log: [(revision: UInt64, low: SIMD3<Float>, high: SIMD3<Float>)] = [], forgotten: UInt64 = 0, batch: [Extent] = []
    /// Blows the simulation has struck and that have not come back as changes yet, and where such blows fell.
    private var expected: [(id: InstanceID, edit: Edit)] = [], blows: [(revision: UInt64, low: SIMD3<Float>, high: SIMD3<Float>)] = []
    private var clock = 0

    public private(set) var revision: UInt64 = 0
    /// Rises whenever something as tall as a storey comes, goes or changes its model.
    public private(set) var built: UInt64 = 0
    public init() { bake = BakeFile.bundled(); solids = .allocate(capacity: capacity) }
    init(bake: BakeFile?) { self.bake = bake; solids = .allocate(capacity: capacity) }
    deinit { solids.deallocate() }

    public var count: Int { rows.count }
    /// Instances whose newest place or model has not been taken in yet, because it keeps changing.
    public var restless: Int { waiting.count }
    public var isEmpty: Bool { terrain.columns == 0 }
    /// Ground covered by terrain, in world units.
    public var ground: (low: SIMD2<Float>, high: SIMD2<Float>) { (terrain.origin / texels, (terrain.origin + SIMD2(Float(terrain.columns), Float(terrain.rows)) * terrain.cell) / texels) }
    public var bytes: Int { var seen = Set<ObjectIdentifier>(), n = capacity * MemoryLayout<Solid>.stride + cells.count * 8 + rows.count * 24 + terrain.surface.count * 12 + quarry.bytes
        for m in models.values { n += (m.slabs?.count ?? 0) * MemoryLayout<Slab>.stride; if let s = m.shape, seen.insert(ObjectIdentifier(s)).inserted { n += s.bytes } }
        for case let o? in owners { for s in [o.base, o.shape] where seen.insert(ObjectIdentifier(s)).inserted { n += s.bytes } }
        return n }

    /// Where the memory is, and which instances changed the ground most often. For tests.
    var ledger: String { let slabs = models.values.reduce(0) { $0 + ($1.slabs?.count ?? 0) } * MemoryLayout<Slab>.stride
        let restless = owners.compactMap { $0 }.filter { $0.fuss > 0 }.sorted { ($1.fuss, $0.latest.model) < ($0.fuss, $1.latest.model) }.prefix(8).map { "\($0.latest.model.prefix(40)) x\($0.fuss)" }
        func mb(_ n: Int) -> String { String(format: "%.1f MB", Double(n) / 1e6) }
        return "\(models.count) models, slabs \(mb(slabs)); \(quarry.bricks.live) bricks \(mb(quarry.bricks.bytes)), \(quarry.built) shapes cut so far, \(quarry.skins.live) skins \(mb(quarry.skins.bytes)), \(quarry.cubes.live) cubes \(mb(quarry.cubes.bytes)); fussy \(restless)" }

    /// Give back every brick nobody will ask about soon: after a survey of the whole city hardly any is needed again.
    public func rest() { for m in models.values { m.shape?.forget() }; for case let o? in owners { o.base.forget(); o.shape.forget() } }

    /// How far around a change the ground is looked at again, in units: a giant's reach and the cells it may have to pass.
    static let around: Float = 8
    /// Every shape about the things these changes name, still uncut. Whoever looks at the ground there again will ask about all of them.
    public func uncut(about changes: [SceneChange]) -> [Uncut] { uncut(about: changes, near: []) }
    /// Every shape within these boxes, in units, still uncut.
    public func uncut(near boxes: [(low: SIMD2<Float>, high: SIMD2<Float>)]) -> [Uncut] { uncut(about: [], near: boxes) }
    private func uncut(about changes: [SceneChange], near boxes: [(low: SIMD2<Float>, high: SIMD2<Float>)]) -> [Uncut] { var out: [Uncut] = [], seen = Set<ObjectIdentifier>()
        func add(_ s: Shape?) { if let s, !s.isCut, seen.insert(ObjectIdentifier(s)).inserted { out.append(Uncut(shape: s)) } }
        let margin = (changes.isEmpty ? 3 : Self.around) * texels
        func about(_ low: SIMD3<Float>, _ high: SIMD3<Float>) { let a = SIMD2(Self.slot(low.x - margin), Self.slot(low.y - margin)), b = SIMD2(Self.slot(high.x + margin), Self.slot(high.y + margin))
            // Most neighbours are already cut. Read the same flag as Shape.isCut without copying an Owner.
            for y in a.y...b.y { for x in a.x...b.x { for r in cells[Int(y * Self.side + x)] {
                let s = solids + Int(r)
                if !s.pointee.cut.pointee.load(ordering: .acquiring) { add(s.pointee.shape.takeUnretainedValue()) }
            } } } }
        func place(_ i: Instance) { guard i.solid, let s = shape(i.collision ?? i.model) else { return }; add(s); let e = World.place(i, SIMD3<Float>(s.frame.low), SIMD3<Float>(s.frame.high)); about(e.low, e.high) }
        for b in boxes { about(SIMD3(b.low * texels, 0), SIMD3(b.high * texels, 0)) }
        // A model that comes with these changes has to be known, or neither it nor what stands around it would be found.
        for case let .define(id, boxes) in changes where models[id] == nil && !boxes.isEmpty { models[id] = model(boxes, id) }
        for c in changes { switch c {
            case let .put(id, i): if let r = rows[id] { let o = owners[r]!.latest; if o.model == (i.collision ?? i.model), o.position == i.position, o.yaw == i.yaw, o.scale == i.scale, o.tilt == i.tilt { continue }; about(solids[r].low, solids[r].high) }; place(i)
            case let .move(id, to, yaw, _): if let r = rows[id] { about(solids[r].low, solids[r].high); var i = owners[r]!.latest; i.position = to; i.yaw = yaw; place(i) }
            case let .remove(id), let .edit(id, _): if let r = rows[id] { about(solids[r].low, solids[r].high) }
            default: break } }
        return out }
    /// Bricks to be cut on whatever thread has time, while the simulation goes on asking.
    public struct Uncut: Sendable { let shape: Shape; public func cut() { shape.ready() } }

    // MARK: Fingerprints

    /// Tiles of 8 x 8 units over the simulation's whole range. Two worlds whose number for a tile is the same answer every question there alike.
    public static let tiles = 128, tile: Float = 8
    public func fingerprints() -> [UInt64] { var out = [UInt64](repeating: 0, count: Self.tiles * Self.tiles)
        for case let o? in owners { let i = o.taken; var h = ContentHash(); h.mix(o.base.key); h.mix(UInt64(i.yaw & 15)); for v in [i.position.x, i.position.y, i.position.z, i.scale, i.tilt.x, i.tilt.y] { h.mix(UInt64((v + 0).bitPattern)) }
            for c in o.cuts { for v in [c.centre.x, c.centre.y, c.centre.z, c.half.x, c.half.y, c.half.z, c.turn?.x ?? 2, c.turn?.y ?? 2] { h.mix(UInt64(v.bitPattern)) }; h.mix(UInt64(bitPattern: Int64(c.floor))) }
            let f = o.base.frame, e = World.place(i, SIMD3<Float>(f.low), SIMD3<Float>(f.high)), a = Self.tile(at: e.low.xy / texels - 0.05), b = Self.tile(at: e.high.xy / texels + 0.05), one = h.a ^ h.b
            for y in a.y...b.y { for x in a.x...b.x { out[y * Self.tiles + x] &+= one } } }
        // Equal things may stand in any order, but land is told by where it lies.
        for y in 0..<terrain.rows { for x in 0..<terrain.columns { let g = terrain.surface[y * terrain.columns + x], p = terrain.origin / texels + (SIMD2(Float(x), Float(y)) + 0.5) * terrain.cell / texels, t = Self.tile(at: p), k = t.y * Self.tiles + t.x
            out[k] = (out[k] ^ (UInt64(g.x.bitPattern) << 32 | UInt64(g.y.bitPattern))) &* 0x9E37_79B9_7F4A_7C15 } }
        return out }
    private static func tile(at p: SIMD2<Float>) -> SIMD2<Int> { let q = (p + 512) / tile; return SIMD2(max(0, min(tiles - 1, Int(q.x.rounded(.down)))), max(0, min(tiles - 1, Int(q.y.rounded(.down))))) }
    /// Where two lists of fingerprints differ, as few regions; nil when they cannot be compared.
    public static func changes(_ a: [UInt64], _ b: [UInt64]) -> [(low: SIMD3<Float>, high: SIMD3<Float>)]? { guard a.count == tiles * tiles, b.count == a.count else { return nil }
        var out: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []
        for y in 0..<tiles { var x = 0; while x < tiles { guard a[y * tiles + x] != b[y * tiles + x] else { x += 1; continue }; let from = x; while x < tiles, a[y * tiles + x] != b[y * tiles + x] { x += 1 }
            let low = SIMD3(Float(from) * tile - 512, Float(y) * tile - 512, -512), high = SIMD3(Float(x) * tile - 512, Float(y + 1) * tile - 512, 512)
            if let k = out.lastIndex(where: { $0.low.x == low.x && $0.high.x == high.x && $0.high.y == low.y }) { out[k].high.y = high.y } else { out.append((low, high)) } } }
        return out }

    // MARK: Changes

    public func apply(_ changes: [SceneChange]) {
        guard !changes.isEmpty else { return }
        for c in changes { switch c {
            case let .define(id, boxes): define(id, boxes)
            case let .put(id, i):
                if let model = i.collision { var body = i; body.model = model; put(id, body) }
                else { put(id, i) }
            case let .move(id, to, yaw, _): if let r = rows[id] { var i = owners[r]!.latest; i.position = to; i.yaw = yaw; change(id, r, i) }
            case let .remove(id): remove(id)
            case let .edit(id, e): edit(id, e)
            case let .terrain(origin, cell, columns, heights, paint, water): land(Terrain(origin: origin, cell: cell, columns: columns, heights: heights, paint: paint, water: water))
            case let .patch(low, size, heights, paint, water, skin): if let e = terrain.patch(low, size, heights, paint, water, skin)?.shape { batch.append(e) }
            case .lights, .sky, .plumes: break } }
        note() }

    /// One simulation step has passed.
    public func tick() { clock += 1; guard !waiting.isEmpty else { return }
        for id in waiting.sorted() { guard let r = rows[id] else { waiting.remove(id); continue }; let o = owners[r]!
            if clock - o.changed >= o.patience || clock - o.takenAt >= Self.patience && simd_distance(o.latest.position, o.taken.position) > Self.drift { take(id, r) } }
        note() }
    /// A fountain or a rising deck changes many times a minute, and every change would rebuild the paths around it. The first change
    /// counts at once; after that a thing must rest, half a second at first and twice as long each time, or have moved further than a small step.
    private static let patience = 15, drift: Float = 0.25

    private func model(_ boxes: [Box]?, _ id: ModelID) -> Model? { let s = boxes.map { $0.compactMap(Slab.init) } ?? bake.flatMap { b in b.content(of: id).flatMap { b.model($0) } }?.slabs.slabs(); return s.flatMap { $0.isEmpty ? nil : Model($0, bake) } }
    private func define(_ id: ModelID, _ boxes: [Box]) {
        // Only users of this model can change. Keep row order: it also determines the free list.
        if boxes.isEmpty {
            guard models.removeValue(forKey: id) != nil, let matches = users[id]?.sorted() else { return }
            for r in matches { remove(solids[r].id) }
            return
        }
        let known = models[id] != nil, new = model(boxes, id)
        if !known || new?.key != models[id]?.key { models[id] = new }        // The same again keeps the bricks already cut.
        if known, let matches = users[id]?.sorted() {
            for r in matches where owners[r]!.cuts.isEmpty { change(solids[r].id, r, owners[r]!.latest) }
        }
    }
    private func unlink(_ r: Int, from model: ModelID) {
        users[model]?.remove(r)
        if users[model]?.isEmpty == true { users[model] = nil }
    }
    private func shape(_ id: ModelID) -> Shape? {
        if models[id] == nil { models[id] = model(nil, id) }
        guard let m = models[id] else { return nil }; if let s = m.shape { return s }
        let s = shapes[m.key]?.shape ?? { let own = m.slabs, file = bake, content = m.content; return Shape(m.frame, key: m.key, quarry) { own ?? file?.model(content)?.slabs.slabs() ?? [] } }(); shapes[m.key] = Weak(shape: s); m.shape = s; return s }

    private func put(_ id: InstanceID, _ i: Instance) {
        guard let r = rows[id] else { guard i.solid, let s = shape(i.model) else { return }
            let r = free.popLast() ?? { if used == capacity { let p = UnsafeMutablePointer<Solid>.allocate(capacity: capacity * 2); p.moveInitialize(from: solids, count: used); solids.deallocate(); solids = p; capacity *= 2 }; used += 1; owners.append(nil); return used - 1 }()
            rows[id] = r; users[i.model, default: []].insert(r)
            owners[r] = Owner(latest: i, taken: i, base: s, shape: s); stand(id, r); return }
        if i.solid { change(id, r, i) } else { remove(id) } }
    private func change(_ id: InstanceID, _ r: Int, _ i: Instance) {
        let o = owners[r]!; owners[r]!.latest = i
        if i.model != o.latest.model { unlink(r, from: o.latest.model); users[i.model, default: []].insert(r) }
        // Another model replaces the damaged copy, as the renderer's `put` does.
        let next = i.model == o.latest.model && !o.cuts.isEmpty ? o.base : shape(i.model)
        guard let next else { remove(id); return }
        if i.model != o.latest.model { owners[r]!.cuts = []; }
        let same = next === o.base && (o.cuts.isEmpty || i.model == o.latest.model) && i.position == o.taken.position && i.yaw & 15 == o.taken.yaw & 15 && i.scale == o.taken.scale && i.tilt == o.taken.tilt
        if same { owners[r]!.waiting = false; waiting.remove(id); owners[r]!.taken = i; return }
        let calm = clock - o.changed >= o.patience; owners[r]!.changed = clock
        if calm || i.collision != nil { take(id, r) } else { owners[r]!.waiting = true; waiting.insert(id) } }
    /// Make the newest place and model count.
    private func take(_ id: InstanceID, _ r: Int) { waiting.remove(id); lift(r); var o = owners[r]!
        if o.cuts.isEmpty { guard let s = shape(o.latest.model) else { discard(id, r); return }; (o.base, o.shape) = (s, s) }
        o.waiting = false; o.taken = o.latest; o.fuss = clock - o.takenAt < 900 ? min(6, o.fuss + 1) : 0; o.takenAt = clock; owners[r] = o; stand(id, r) }
    private func remove(_ id: InstanceID) { guard let r = rows[id] else { return }; waiting.remove(id); lift(r); discard(id, r) }
    private func discard(_ id: InstanceID, _ r: Int) {
        unlink(r, from: owners[r]!.latest.model)
        rows[id] = nil; owners[r] = nil; free.append(r)
    }
    /// These edits, when they arrive, are the simulation's own.
    public func expect(_ changes: [SceneChange]) { for case let .edit(id, e) in changes { expected.append((id, e)) }; if expected.count > 256 { expected.removeFirst(expected.count - 256) } }
    public func struck(since r: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { blows.filter { $0.revision > r }.map { ($0.low, $0.high) } }
    private func edit(_ id: InstanceID, _ blow: Edit) { guard let r = rows[id] else { return }; var o = owners[r]!
        let mine = LocalEdit(blow, in: o.latest), box: (low: SIMD3<Int>, high: SIMD3<Int>)
        if let c = Cut(mine) { if o.cuts.contains(c) { return } // The app repeats a building's blows whenever it places it again.
            box = c.reach; if o.shape === o.base { o.shape = Shape(copy: o.base) }; o.shape.carve(c); o.cuts.append(c) }
        else { guard case .restore(let f) = mine, !o.cuts.isEmpty else { return }; box = Damage.union(o.cuts)
            if f >= 1 { o.cuts = []; o.shape = o.base } else { let z = o.base.floor(o.cuts, f), s = Shape(copy: o.base); for k in o.cuts.indices { o.cuts[k].floor = max(o.cuts[k].floor, z); s.carve(o.cuts[k]) }; o.shape = s } }
        owners[r] = o; (solids[r].view, solids[r].shape, solids[r].cut) = (o.shape.view, .passUnretained(o.shape), o.shape.cut)
        let low = pointwiseMax(box.low, o.base.frame.low), high = pointwiseMin(box.high, o.base.frame.high)
        if low.x < high.x, low.y < high.y, low.z < high.z { let e = World.place(o.taken, SIMD3<Float>(low), SIMD3<Float>(high)); batch.append(e)
            if let k = expected.firstIndex(where: { $0.id == id && $0.edit == blow }) { expected.remove(at: k); blows.append((revision + 1, e.low / texels, e.high / texels)); if blows.count > 512 { blows.removeFirst(256) } } } }
    private func land(_ t: Terrain) { let old = terrain; terrain = t
        guard old.origin == t.origin, old.cell == t.cell, old.columns == t.columns, old.rows == t.rows else { for u in [old, t] where u.columns > 0 { batch.append(area(u, 0, 0, u.columns - 1, u.rows - 1)) }; return }
        var a = SIMD2(Int.max, Int.max), b = SIMD2(-1, -1); for k in t.surface.indices where t.surface[k] != old.surface[k] { let p = SIMD2(k % t.columns, k / t.columns); a = pointwiseMin(a, p); b = pointwiseMax(b, p) }
        if b.x >= 0 { batch.append(area(t, a.x, a.y, b.x, b.y)) } }
    private func area(_ t: Terrain, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Extent { Extent(low: SIMD3(t.origin + SIMD2(Float(x0), Float(y0)) * t.cell, t.lowest), high: SIMD3(t.origin + SIMD2(Float(x1 + 1), Float(y1 + 1)) * t.cell, t.highest)) }

    private func stand(_ id: InstanceID, _ r: Int) { let o = owners[r]!, i = o.taken, a = Float(i.yaw & 15) * .pi / 8, f = o.base.frame, e = World.place(i, SIMD3<Float>(f.low), SIMD3<Float>(f.high))
        func at(_ v: Float) -> Int32 { Int32(max(0, min(Float(Self.side - 1), ((v + Self.reach) / Self.cell).rounded(.down)))) }
        let rect = SIMD4(at(e.low.x), at(e.low.y), at(e.high.x), at(e.high.y))
        (solids + r).initialize(to: Solid(view: o.shape.view, shape: .passUnretained(o.shape), cut: o.shape.cut, pivot: i.position * texels, cos: cos(a), sin: sin(a), scale: i.scale, tilt: i.tilt, low: e.low, high: e.high, rect: rect, id: id))
        for y in rect.y...rect.w { for x in rect.x...rect.z { cells[Int(y * Self.side + x)].append(Int32(r)) } }
        if e.high.z - e.low.z > texels { built += 1 }; batch.append(e) }
    private func lift(_ r: Int) { let s = solids[r]; for y in s.rect.y...s.rect.w { for x in s.rect.x...s.rect.z { cells[Int(y * Self.side + x)].removeAll { $0 == Int32(r) } } }
        if s.high.z - s.low.z > texels { built += 1 }; batch.append(Extent(low: s.low, high: s.high)) }

    /// Turn what this batch touched into a few regions.
    private func note() { guard !batch.isEmpty else { return }
        // Too many: those in one square count as one, in squares as small as will do. One box around all of them could be the whole city.
        var side: Float = 8 * texels; while batch.count > 64 { var out: [Extent] = [], at: [SIMD2<Int32>: Int] = [:]
            for e in batch { let k = SIMD2<Int32>(simd_clamp((e.low.xy + e.high.xy) / 2 / side, SIMD2(repeating: -1e6), SIMD2(repeating: 1e6)).rounded(.down))
                if let i = at[k] { out[i].add(e) } else { at[k] = out.count; out.append(e) } }
            batch = out; side *= 2 }
        var out: [Extent] = []
        for var e in batch { while let k = out.firstIndex(where: { $0.meets(e) }) { e.add(out.remove(at: k)) }; out.append(e) }
        batch.removeAll(keepingCapacity: true); revision += 1
        for e in out { log.append((revision, e.low / texels, e.high / texels)) }
        if log.count > 1024 { let cut = log.count - 512; forgotten = log[cut - 1].revision; log.removeFirst(cut) } }
    /// Older than the memory of changes: everything may differ.
    public func dirty(since r: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] {
        if r < forgotten { return [(SIMD3(repeating: -512), SIMD3(repeating: 512))] }
        return log.filter { $0.revision > r }.map { ($0.low, $0.high) } }

    // MARK: Questions

    @inline(__always) private static func slot(_ v: Float) -> Int32 { Int32(max(0, min(511, ((v + reach) / cell).rounded(.down)))) }
    @inline(__always) private func near(_ q: SIMD2<Float>, _ visit: (UnsafePointer<Solid>) -> Bool) {
        cells.withUnsafeBufferPointer { c in c[Int(Self.slot(q.y) * Self.side + Self.slot(q.x))].withUnsafeBufferPointer { for r in $0 { let s = UnsafePointer(solids + Int(r)); if q.x >= s.pointee.low.x, q.x <= s.pointee.high.x, q.y >= s.pointee.low.y, q.y <= s.pointee.high.y, visit(s) { return } } } } }
    @inline(__always) private static func down(_ v: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>(v.rounded(.down)) }

    public func isSolid(_ p: SIMD3<Float>) -> Bool { let q = p * texels; if let g = terrain.height(q.xy), q.z < g.x { return true }
        var hit = false; near(q.xy) { s in if q.z >= s.pointee.low.z, q.z <= s.pointee.high.z, s.pointee.has(Self.down(s.pointee.local(q))) { hit = true }; return hit }; return hit }

    /// Height beneath a free-standing object, without climbing it.
    public func groundHeight(at p: SIMD2<Float>) -> Float? { terrain.height(p * texels).map { $0.x / texels } }
    /// The terrain alone answers all three diagonal support probes when they share a cell
    /// and only ignored obstacles can stand there. Otherwise the caller must probe separately.
    package func exposedGround(at p: SIMD2<Float>, inset: Float, below top: Float, ignoring ids: ClosedRange<InstanceID>) -> (z: Float, water: Float?)? {
        let a = (p - inset) * texels, b = (p + inset) * texels
        let lo = ((a - terrain.origin) / terrain.cell).rounded(.down)
        guard lo == ((b - terrain.origin) / terrain.cell).rounded(.down),
              lo.x >= 0, lo.y >= 0, lo.x < Float(terrain.columns), lo.y < Float(terrain.rows) else { return nil }
        let g = terrain.surface[Int(lo.y) * terrain.columns + Int(lo.x)]
        guard g.x < top * texels else { return nil }
        for y in Self.slot(a.y)...Self.slot(b.y) { for x in Self.slot(a.x)...Self.slot(b.x) {
            for r in cells[Int(y * Self.side + x)] where !ids.contains(solids[Int(r)].id) { return nil }
        } }
        // Even an ignored obstacle can close over the water at the centre.
        return (g.x / texels, g.y > g.x ? water(at: p) : nil)
    }
    /// Inside a solid the answer is `p.z` itself.
    public func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) { let q = p * texels
        var best = terrain.height(q.xy).map { min($0.x, q.z) } ?? -.infinity, who: InstanceID?
        near(q.xy) { s in guard s.pointee.low.z <= q.z, s.pointee.high.z > best else { return false }
            s.pointee.ready(); let l = s.pointee.local(q), v = s.pointee.view, c = Self.down(SIMD3(l.x, l.y, min(l.z, 1e6)))
            guard c.x >= 0, c.y >= 0, c.x >> 3 < v.dims.x, c.y >> 3 < v.dims.y, c.z >= 0 else { return false }
            var z = min(c.z, v.dims.z * 8 - 1); let bit = UInt64((c.y & 7) * 8 + (c.x & 7))
            while z >= 0 { let id = v.word(c.x >> 3, c.y >> 3, z >> 3); if id == 0 { z = (z >> 3) * 8 - 1; continue }
                if id >= Shape.own { let m = v.slices(id); var k = z & 7; while k >= 0, m[Int(k)] >> bit & 1 == 0 { k -= 1 }; if k < 0 { z = (z >> 3) * 8 - 1; continue }; z = (z >> 3) * 8 + k }
                let d = q.xy - s.pointee.pivot.xy, top = z == c.z ? q.z : min(q.z, (Float(z + 1 + v.origin.z)) * s.pointee.scale + s.pointee.pivot.z + simd_dot(d, s.pointee.tilt))
                if top > best || top == best && who.map({ s.pointee.id < $0 }) ?? true { best = top; who = s.pointee.id }
                break }
            return false }
        return (z: best == q.z ? p.z : best / texels, instance: who) }

    /// The water's surface where nothing solid stands in it.
    public func water(at p: SIMD2<Float>) -> Float? { let q = p * texels
        guard let g = terrain.height(q), g.y > g.x else { return nil }
        let at = SIMD3(q, g.y - 0.5); var dry = false
        near(q) { s in if at.z >= s.pointee.low.z, at.z <= s.pointee.high.z, s.pointee.has(Self.down(s.pointee.local(at))) { dry = true }; return dry }
        return dry ? nil : g.y / texels }

    /// The simulation points at nothing.
    public func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { nil }

    public func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)? {
        let p = a * texels, d = (b - a) * texels; guard d != .zero || isSolid(a) else { return nil }
        var best: Float = 2, normal = SIMD3<Float>(0, 0, 1), material = Material.meadow, id = InstanceID.max
        if let g = overLand(p, d) { (best, normal, material) = g }
        // Walk the cells the line crosses. A solid is asked in the first cell of its rectangle the line comes to.
        var x = Self.slot(p.x), y = Self.slot(p.y), last = SIMD2<Int32>(-1, -1)
        let ex = Self.slot(p.x + d.x), ey = Self.slot(p.y + d.y), sx: Int32 = d.x > 0 ? 1 : -1, sy: Int32 = d.y > 0 ? 1 : -1
        cells.withUnsafeBufferPointer { cells in while true {
            cells[Int(y * Self.side + x)].withUnsafeBufferPointer { for r in $0 { let s = UnsafePointer(solids + Int(r)), e = s.pointee.rect
                if last.x >= e.x, last.x <= e.z, last.y >= e.y, last.y <= e.w { continue }
                if let h = Self.cross(s, p, d, best) , h.t < best || s.pointee.id < id { best = h.t; id = s.pointee.id; material = s.pointee.view.material(h.at)
                    switch h.axis { case 0: normal = SIMD3(s.pointee.turned(SIMD2(h.sign, 0)), 0); case 1: normal = SIMD3(s.pointee.turned(SIMD2(0, h.sign)), 0)
                        case 2: normal = simd_normalize(SIMD3(-s.pointee.tilt * h.sign, h.sign)); default: normal = SIMD3(0, 0, 1) } } } }
            if x == ex && y == ey { break }; last = SIMD2(x, y)
            let tx = x == ex ? .infinity : ((Float(x + (sx > 0 ? 1 : 0)) * Self.cell - Self.reach) - p.x) / d.x, ty = y == ey ? .infinity : ((Float(y + (sy > 0 ? 1 : 0)) * Self.cell - Self.reach) - p.y) / d.y
            if min(tx, ty) > best { break }
            if tx < ty { x += sx } else { y += sy } } }
        return best <= 1 ? (a + (b - a) * best, normal, material, id) : nil }

    /// First voxel of one solid along p + d t, no later than `limit`.
    private static func cross(_ s: UnsafePointer<Solid>, _ p: SIMD3<Float>, _ d: SIMD3<Float>, _ limit: Float) -> (t: Float, axis: Int, sign: Float, at: SIMD3<Int32>)? {
        let a = s.pointee.local(p), v = s.pointee.view, size = v.dims &* 8, end = s.pointee.local(p + d), r = end - a
        var t: Float = 0, out = min(1, limit), axis = -1; let far = SIMD3<Float>(size)
        for k in 0..<3 { if abs(r[k]) < 1e-7 { if a[k] < 0 || a[k] >= far[k] { return nil }; continue }
            var u = -a[k] / r[k], w = (far[k] - a[k]) / r[k]; if u > w { swap(&u, &w) }; if u > t { t = u; axis = k }; out = min(out, w); if t > out { return nil } }
        s.pointee.ready(); var c = down(a + r * t); for k in 0..<3 { c[k] = min(max(c[k], 0), size[k] - 1) }
        if axis >= 0 { c[axis] = r[axis] > 0 ? 0 : size[axis] - 1 }
        /// Leave the box of voxels lo ..< lo + n through its nearest face.
        @inline(__always) func leave(_ lo: SIMD3<Int32>, _ n: Int32) { var next = Float.infinity, k = 0
            for i in 0..<3 where abs(r[i]) >= 1e-7 { let u = (Float(r[i] > 0 ? lo[i] + n : lo[i]) - a[i]) / r[i]; if u < next { next = u; k = i } }
            if next == .infinity { t = .infinity; return }
            t = max(t, next); axis = k; if n > 1 { let q = down(a + r * t); for i in 0..<3 where i != k { c[i] = min(max(q[i], lo[i]), lo[i] + n - 1) } }
            c[k] = r[k] > 0 ? lo[k] + n : lo[k] - 1 }
        while t <= out, c.x >= 0, c.y >= 0, c.z >= 0, c.x < size.x, c.y < size.y, c.z < size.z {
            let cube = v.cube(c.x >> 3, c.y >> 3, c.z >> 3); if cube == 0 { leave((c &>> 5) &* 32, 32); continue }
            let id = v.word(c.x >> 3, c.y >> 3, c.z >> 3); if id == 0 { leave((c &>> 3) &* 8, 8); continue }
            if id < Shape.own || v.slices(id)[Int(c.z & 7)] >> UInt64((c.y & 7) * 8 + (c.x & 7)) & 1 != 0 { return (t, axis, axis < 0 ? 1 : r[axis] > 0 ? -1 : 1, c) }
            leave(c, 1) }
        return nil }

    /// Terrain is a field of flat columns.
    private func overLand(_ p: SIMD3<Float>, _ d: SIMD3<Float>) -> (Float, SIMD3<Float>, Material)? {
        guard terrain.columns > 0, min(p.z, p.z + d.z) < terrain.highest else { return nil }
        let size = SIMD2(Float(terrain.columns), Float(terrain.rows)), a = (p.xy - terrain.origin) / terrain.cell, r = d.xy / terrain.cell
        var t: Float = 0, out: Float = 1, axis = -1
        for k in 0..<2 { if r[k] == 0 { if a[k] < 0 || a[k] >= size[k] { return nil }; continue }
            var u = -a[k] / r[k], w = (size[k] - a[k]) / r[k]; if u > w { swap(&u, &w) }; if u > t { t = u; axis = k }; out = min(out, w); if t > out { return nil } }
        let q = a + r * t; var x = min(max(Int(q.x.rounded(.down)), 0), terrain.columns - 1), y = min(max(Int(q.y.rounded(.down)), 0), terrain.rows - 1)
        while t <= out, x >= 0, y >= 0, x < terrain.columns, y < terrain.rows { let k = y * terrain.columns + x, h = terrain.surface[k].x
            let tx = r.x == 0 ? .infinity : (Float(r.x > 0 ? x + 1 : x) - a.x) / r.x, ty = r.y == 0 ? .infinity : (Float(r.y > 0 ? y + 1 : y) - a.y) / r.y, next = min(tx, ty)
            func made() -> Material { Material(rawValue: UInt8(terrain.paint[k] >> 24)) ?? .meadow }
            if p.z + d.z * t < h { return (t, axis < 0 ? SIMD3(0, 0, 1) : axis == 0 ? SIMD3(r.x > 0 ? -1 : 1, 0, 0) : SIMD3(0, r.y > 0 ? -1 : 1, 0), made()) }
            if d.z < 0 { let u = (h - p.z) / d.z; if u <= min(next, out) { return (max(u, t), SIMD3(0, 0, 1), made()) } }
            if next == .infinity { break }
            t = max(t, next); if tx < ty { x += r.x > 0 ? 1 : -1; axis = 0 } else { y += r.y > 0 ? 1 : -1; axis = 1 } }
        return nil }

    /// On a tilted deck, distance is measured in the deck's own upright frame.
    public func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? {
        let r = radius * texels, h = height * texels, start = foot * texels; guard var push = pressed(start, r, h) else { return nil }; var p = start
        for _ in 0..<8 { p += push; guard let next = pressed(p, r, h) else { return p / texels }; push = next }
        // Wedged between things that push it to and fro: the nearest free place around, if there is one within two units.
        for ring in 1...16 { for k in 0..<16 { let a = Float(k) * .pi / 8, q = start + SIMD3(cos(a), sin(a), 0) * (Float(ring) * texels / 8); if pressed(q, r, h) == nil { return q / texels } } }
        return p / texels }
    /// One look: the way out of whatever presses deepest on an upright capsule, or nil when it is free. For asking whether and how much, not for getting out.
    public func press(on foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? { pressed(foot * texels, radius * texels, height * texels).map { $0 / texels } }
    /// The deepest press on an upright capsule, as the way out of it; nil when it is free.
    private func pressed(_ p: SIMD3<Float>, _ r: Float, _ height: Float) -> SIMD3<Float>? { let slack = 0.001 * texels; var push = SIMD3<Float>.zero, depth: Float = 0; let z0 = p.z + r, z1 = max(z0, p.z + height - r)
        let x0 = Self.slot(p.x - r), x1 = Self.slot(p.x + r), y0 = Self.slot(p.y - r), y1 = Self.slot(p.y + r)
        cells.withUnsafeBufferPointer { cells in for y in y0...y1 { for x in x0...x1 { cells[Int(y * Self.side + x)].withUnsafeBufferPointer { for n in $0 { let s = UnsafePointer(solids + Int(n)), e = s.pointee.rect
            guard x == max(e.x, x0), y == max(e.y, y0), p.x + r > s.pointee.low.x, p.x - r < s.pointee.high.x, p.y + r > s.pointee.low.y, p.y - r < s.pointee.high.y, z1 + r > s.pointee.low.z, z0 - r < s.pointee.high.z else { continue }
            if let o = Self.press(s, p, z0, z1, r, max(depth, slack)) { depth = o.depth; push = o.push } } } } } }
        if let o = pressLand(p, z0, z1, r, max(depth, slack)) { depth = o.depth; push = o.push }
        if let g = terrain.height(p.xy)?.x, p.z < g - slack, g - p.z > depth { depth = g - p.z; push = SIMD3(0, 0, depth) }
        return depth > 0 ? push : nil }

    /// How far an upright capsule reaches into one solid, if deeper than `least`, and the way out.
    private static func press(_ s: UnsafePointer<Solid>, _ p: SIMD3<Float>, _ z0: Float, _ z1: Float, _ r: Float, _ least: Float) -> (depth: Float, push: SIMD3<Float>)? {
        let k = s.pointee.scale, v = s.pointee.view, a = s.pointee.local(SIMD3(p.xy, z0)), top = a.z + (z1 - z0) / k, R = r / k, size = v.dims &* 8
        let lo = pointwiseMax(down(a - R), .zero), hi = pointwiseMin(down(SIMD3(a.x, a.y, top) + R), size &- 1); guard lo.x <= hi.x, lo.y <= hi.y, lo.z <= hi.z else { return nil }
        var best = (r - least) / k; guard best > 0 else { return nil }; best *= best; s.pointee.ready()
        var away = SIMD3<Float>.zero, found = false
        @inline(__always) func gap(_ x: Float, _ lo: Float, _ n: Float) -> Float { x < lo ? x - lo : x > lo + n ? x - lo - n : 0 }
        @inline(__always) func rise(_ lo: Float, _ n: Float) -> Float { lo + n < a.z ? a.z - lo - n : lo > top ? top - lo : 0 }
        search: for bz in lo.z >> 3...hi.z >> 3 { let gz = rise(Float(bz * 8), 8); if gz * gz >= best { continue }
            for by in lo.y >> 3...hi.y >> 3 { let gy = gap(a.y, Float(by * 8), 8); if gz * gz + gy * gy >= best { continue }
                for bx in lo.x >> 3...hi.x >> 3 { let id = v.word(bx, by, bz); if id == 0 { continue }
                    let gx = gap(a.x, Float(bx * 8), 8), d = gx * gx + gy * gy + gz * gz; if d >= best { continue }
                    if id < Shape.own { best = d; away = SIMD3(gx, gy, gz); found = true; if d == 0 { break search }; continue }
                    let m = v.slices(id)
                    for z in 0..<8 where m[z] != 0 { let dz = rise(Float(bz * 8 + Int32(z)), 1); if dz * dz >= best { continue }
                        for y in 0..<8 { var row = m[z] >> UInt64(y * 8) & 255; if row == 0 { continue }; let dy = gap(a.y, Float(by * 8 + Int32(y)), 1), side = dz * dz + dy * dy; if side >= best { continue }
                            while row != 0 { let x = row.trailingZeroBitCount; row &= row - 1; let dx = gap(a.x, Float(bx * 8 + Int32(x)), 1), d = side + dx * dx; if d < best { best = d; away = SIMD3(dx, dy, dz); found = true } } } }
                    if found, best == 0 { break search } } } }
        guard found else { return nil }
        if best > 0 { let l = best.squareRoot(), depth = r - l * k; away = away / l * depth; return (depth, SIMD3(s.pointee.turned(away.xy), away.z)) }
        // The middle is inside: leave sideways by the shortest way that frees the whole height.
        let c = down(a), z = max(0, down(SIMD3(0, 0, a.z)).z)...max(0, max(down(SIMD3(0, 0, a.z)).z, min(size.z - 1, down(SIMD3(0, 0, top)).z)))
        func blocked(_ x: Int32, _ y: Int32) -> Bool { var h = z.lowerBound; while h <= z.upperBound { if v.has(SIMD3(x, y, h)) { return true }; h += v.inside(SIMD3(x, y, h)) && v.word(x >> 3, y >> 3, h >> 3) == 0 ? 8 - h & 7 : 1 }; return false }
        var way = SIMD2<Float>.zero, far = Float.infinity
        for d in [SIMD2<Int32>(-1, 0), SIMD2(1, 0), SIMD2(0, -1), SIMD2(0, 1)] { var q = SIMD2(c.x, c.y), n: Float = 0; let ax = d.x != 0 ? 0 : 1, first = (d.x + d.y) > 0 ? Float(q[ax] + 1) - a[ax] : a[ax] - Float(q[ax])
            while n < 4096, first + n < far { q &+= d; if !blocked(q.x, q.y) { if first + n < far { far = first + n; way = SIMD2(Float(d.x), Float(d.y)) }; break }; n += 1 } }
        let depth = far * k + r; return (depth, SIMD3(s.pointee.turned(way) * depth, 0)) }

    /// Columns of land beside the body push like walls; the one under its middle lifts it.
    private func pressLand(_ p: SIMD3<Float>, _ z0: Float, _ z1: Float, _ r: Float, _ least: Float) -> (depth: Float, push: SIMD3<Float>)? {
        guard terrain.columns > 0, z0 - r < terrain.highest else { return nil }
        let a = (p.xy - terrain.origin) / terrain.cell, w = r / terrain.cell, x0 = max(0, Int((a.x - w).rounded(.down))), x1 = min(terrain.columns - 1, Int((a.x + w).rounded(.down))), y0 = max(0, Int((a.y - w).rounded(.down))), y1 = min(terrain.rows - 1, Int((a.y + w).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return nil }; var best = r - least, away = SIMD3<Float>.zero; guard best > 0 else { return nil }; let first = best
        for y in y0...y1 { for x in x0...x1 { let h = terrain.surface[y * terrain.columns + x].x; if h <= z0 - r { continue }
            let low = terrain.origin + SIMD2(Float(x), Float(y)) * terrain.cell, d = SIMD3(p.xy - simd_clamp(p.xy, low, low + terrain.cell), max(0, z0 - h)), l = simd_length(d); if l > 0, l < best { best = l; away = d } } }
        return best < first ? (r - best, away / best * (r - best)) : nil }
}

// MARK: Windows

/// One window's glass: `at` is the middle of its lower edge on the outside, in world units, and `out` points into the open.
public struct Pane: Sendable, Equatable {
    public var instance: InstanceID, at: SIMD3<Float>, out: SIMD2<Float>, wide, tall: Float
    /// How high it lies over the ground in front, once somebody stands there.
    public var sill: Float = 0
    public init(instance: InstanceID, at: SIMD3<Float>, out: SIMD2<Float>, wide: Float, tall: Float) { (self.instance, self.at, self.out, self.wide, self.tall) = (instance, at, out, wide, tall) }
}

extension SolidWorld {
    /// Everything tall as it stands now, to look for windows in on another thread.
    public func glazing() -> Glazing {
        var out: [Glazing.Thing] = []
        for r in owners.indices { guard let o = owners[r], solids[r].high.z - solids[r].low.z > texels, o.taken.scale == 1, o.taken.tilt == .zero, o.taken.yaw & 3 == 0, let m = models[o.taken.model] else { continue }
            out.append(.init(id: solids[r].id, at: o.taken.position, turn: Int(o.taken.yaw & 15) / 4, content: m.content, slabs: m.slabs)) }
        return Glazing(things: out, bake: bake) }
}

/// Where the glass is in things as they stood at one moment. A window is read from the model itself, so there is no second list to keep right.
public struct Glazing: Sendable {
    struct Thing: Sendable { let id: InstanceID, at: SIMD3<Float>, turn: Int, content: ContentHash, slabs: [Slab]? }
    let things: [Thing], bake: BakeFile?
    /// Texels: smaller glass is a light over a door or a glint on a pane.
    private static let least = SIMD2<Int16>(12, 14)

    public func panes() -> [Pane] {
        var known: [ContentHash: [Pane]] = [:], out: [Pane] = []
        for t in things {
            let own = known[t.content] ?? Self.find(t.slabs ?? bake?.model(t.content)?.slabs.slabs() ?? []); known[t.content] = own
            for var p in own { p.instance = t.id; p.out = Self.turn(p.out, t.turn); let q = Self.turn(SIMD2(p.at.x, p.at.y), t.turn); p.at = t.at + SIMD3(q.x, q.y, p.at.z); out.append(p) } }
        return out }
    private static func turn(_ v: SIMD2<Float>, _ quarters: Int) -> SIMD2<Float> { switch quarters & 3 { case 0: v; case 1: SIMD2(-v.y, v.x); case 2: -v; default: SIMD2(v.y, -v.x) } }

    /// Thin upright glass with the building on one side of it and air on the other.
    static func find(_ slabs: [Slab]) -> [Pane] { var out: [Pane] = []
        for g in slabs where g.paint >> 24 & 15 == UInt64(Material.glass.rawValue) {
            let size = g.high &- g.low, k = size.x == 1 ? 0 : 1; guard size[k] == 1, size[1 - k] >= least.x, size.z >= least.y else { continue }
            // Off the middle, where a bar may cross the pane, and beyond the frame.
            var p = SIMD3<Int16>(g.low.x &+ size.x / 4, g.low.y &+ size.y / 4, g.low.z &+ size.z * 2 / 3); let face = g.low[k]
            func full(_ d: Int16) -> Bool { p[k] = face &+ d; return slabs.contains { all($0.low .<= p) && all(p .< $0.high) } }
            let front = full(6), back = full(-6); guard front != back else { continue }
            var way = SIMD2<Float>.zero; way[k] = front ? -1 : 1
            var at = SIMD3(Float(g.low.x) + Float(size.x) / 2, Float(g.low.y) + Float(size.y) / 2, Float(g.low.z)); at[k] = Float(front ? g.low[k] : g.high[k])
            out.append(Pane(instance: 0, at: at / texels, out: way, wide: Float(size[1 - k]) / texels, tall: Float(size.z) / texels)) }
        return out }
}

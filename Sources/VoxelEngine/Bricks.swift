import Foundation
import simd

/// One voxel's paint, exactly the first two words of a Ray: colour 24 | material 4 | ao 4 || normal 16 | emission 8 | group 8.
/// The high word is never zero for a voxel that exists, so 0 means empty.
typealias Paint = UInt64

enum Paints {
    /// Interior voxels keep no paint of their own: nobody can see them until an edit reads the authored boxes again.
    static let neutral = Paint(0x808080) | Paint(0xFFFF) << 32
    /// Burnt faces, as the app's own carving paints them: slate, shaded, no light and no room.
    static let char = Paint(0x493831) | Paint(Material.slate.rawValue) << 24 | Paint(2) << 28 | Paint(0xFFFF) << 32

    static func pack(_ b: Box) -> Paint {
        // Folding a high group onto another one would light the wrong room, which is a false reading.
        precondition(b.emissionGroup <= 255, "a model may use emission groups 0...255")
        return Paint(b.color & 0xFFFFFF) | Paint(b.material.rawValue) << 24 | Paint((UInt32(b.ao) + 8) / 17) << 28
            | Paint(b.normal.map(encode) ?? 0xFFFF) << 32 | Paint(b.emission) << 48 | Paint(b.emissionGroup) << 56 }
    /// Octahedral 8+8 bits on 254 steps, so the axes are exact.
    static func encode(_ v: SIMD3<Float>) -> UInt32 {
        let l = abs(v.x) + abs(v.y) + abs(v.z)
        guard l > 0, l.isFinite else { return 0xFFFF }
        var p = SIMD2(v.x, v.y) / l
        if v.z < 0 { p = SIMD2((1 - abs(p.y)) * (p.x >= 0 ? 1 : -1), (1 - abs(p.x)) * (p.y >= 0 ? 1 : -1)) }
        let code = UInt32(((p.x * 0.5 + 0.5) * 254).rounded()) | UInt32(((p.y * 0.5 + 0.5) * 254).rounded()) << 8
        return code == 0 ? 254 | 254 << 8 : code // all four corners mean straight down; 0 would read as no voxel
    }
    static func decode(_ e: UInt32) -> SIMD3<Float> {
        let f = SIMD2(Float(e & 255), Float(e >> 8 & 255)) / 254 * 2 - 1
        var n = SIMD3(f.x, f.y, 1 - abs(f.x) - abs(f.y))
        if n.z < 0 { n = SIMD3((1 - abs(f.y)) * (f.x >= 0 ? 1 : -1), (1 - abs(f.x)) * (f.y >= 0 ? 1 : -1), n.z) }
        return simd_normalize(n) }
}

/// A box snapped to voxels: all that bricks depend on, so also what a model's content hash is taken from.
struct Slab: Equatable {
    var low, high: SIMD3<Int16>, paint: Paint
}
extension Slab {
    /// Every authored box keeps at least one voxel, however thin it is.
    init?(_ b: Box) {
        var lo = SIMD3<Int16>.zero, hi = lo
        for k in 0..<3 { guard b.low[k].isFinite, b.high[k].isFinite, b.high[k] >= b.low[k] else { return nil }
            let a = min(max(b.low[k].rounded(), -32000), 31998); lo[k] = Int16(a); hi[k] = Int16(min(max(b.high[k].rounded(), a + 1), 31999)) }
        (low, high, paint) = (lo, hi, Paints.pack(b)) }
}

struct ContentHash: Hashable, Comparable {
    var a: UInt64 = 0xcbf29ce484222325, b: UInt64 = 0x9e3779b97f4a7c15
    @inline(__always) mutating func mix(_ v: UInt64) { a = (a ^ v) &* 0x100000001b3; a ^= a >> 29; b = (b &+ v) &* 0xbf58476d1ce4e5b9; b ^= b >> 31 }
    static func < (l: Self, r: Self) -> Bool { l.a != r.a ? l.a < r.a : l.b < r.b }
    init() {}
    init(_ slabs: [Slab]) { mix(UInt64(BakeFormat.builder)); mix(UInt64(slabs.count))
        for s in slabs { mix(UInt64(UInt16(bitPattern: s.low.x)) | UInt64(UInt16(bitPattern: s.low.y)) << 16 | UInt64(UInt16(bitPattern: s.low.z)) << 32 | UInt64(UInt16(bitPattern: s.high.x)) << 48)
            mix(UInt64(UInt16(bitPattern: s.high.y)) | UInt64(UInt16(bitPattern: s.high.z)) << 16); mix(s.paint) } }
    init(name: String) { for c in name.utf8 { mix(UInt64(c)) }; mix(UInt64(name.utf8.count)) }
    init(bytes p: UnsafeRawBufferPointer) { mix(UInt64(p.count)); var i = 0
        while i + 8 <= p.count { mix(p.loadUnaligned(fromByteOffset: i, as: UInt64.self)); i += 8 }
        var tail: UInt64 = 0; while i < p.count { tail = tail << 8 | UInt64(p[i]); i += 1 }; mix(tail) }
}

typealias Mask = SIMD8<UInt64> // eight z slices of 8x8 bits, bit y*8+x

/// One level of one model, or a window of it, while it is being built. ref: -1 empty, -2-k uniform paint k, else a block of 512 cells.
struct Level {
    let dims: SIMD3<Int>
    var ref: [Int32], uniform: [Paint] = [], cells: [Paint] = []
    init(_ d: SIMD3<Int>) { dims = d; ref = [Int32](repeating: -1, count: d.x * d.y * d.z) }

    @inline(__always) func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * dims.y + y) * dims.x + x }
    /// Offset of the brick's 512 cells, giving it cells of its own if it had none.
    mutating func materialize(_ i: Int) -> Int {
        let r = ref[i]; if r >= 0 { return Int(r) * 512 }
        let base = cells.count
        cells.append(contentsOf: repeatElement(r == -1 ? 0 : uniform[Int(-2 - r)], count: 512)); ref[i] = Int32(base / 512)
        return base }
    mutating func fill(_ lo: SIMD3<Int>, _ hi: SIMD3<Int>, _ paint: Paint) {
        var shared: Int32 = 0
        for bz in lo.z >> 3...(hi.z - 1) >> 3 { for by in lo.y >> 3...(hi.y - 1) >> 3 { for bx in lo.x >> 3...(hi.x - 1) >> 3 {
            let i = index(bx, by, bz), b = SIMD3(bx, by, bz) &* 8
            let x0 = max(lo.x - b.x, 0), x1 = min(hi.x - b.x, 8), y0 = max(lo.y - b.y, 0), y1 = min(hi.y - b.y, 8), z0 = max(lo.z - b.z, 0), z1 = min(hi.z - b.z, 8)
            if x0 == 0, y0 == 0, z0 == 0, x1 == 8, y1 == 8, z1 == 8, ref[i] < 0 {
                if shared == 0 { uniform.append(paint); shared = Int32(-1 - uniform.count) }
                ref[i] = shared; continue }
            let base = materialize(i)
            cells.withUnsafeMutableBufferPointer { c in
                for z in z0..<z1 { for y in y0..<y1 { for x in x0..<x1 { c[base + (z * 8 + y) * 8 + x] = paint } } } } } } } }
    @inline(__always) func at(_ x: Int, _ y: Int, _ z: Int) -> Paint {
        guard x >= 0, y >= 0, z >= 0, x >> 3 < dims.x, y >> 3 < dims.y, z >> 3 < dims.z else { return 0 }
        let r = ref[index(x >> 3, y >> 3, z >> 3)]
        return r == -1 ? 0 : r < 0 ? uniform[Int(-2 - r)] : cells[Int(r) * 512 + ((z & 7) * 8 + (y & 7)) * 8 + (x & 7)] }

    func occupancy() -> [Mask] {
        cells.withUnsafeBufferPointer { c in ref.map { r in
            if r < 0 { return r == -1 ? .zero : Mask(repeating: .max) }
            var o = Mask.zero
            for z in 0..<8 { var m: UInt64 = 0; let b = Int(r) * 512 + z * 64
                for k in 0..<64 { m |= (c[b + k] != 0 ? 1 : 0) << UInt64(k) }
                o[z] = m }
            return o } } }
    /// Voxels with an open side. The floor side is never seen.
    func exposure(_ occ: [Mask]) -> [Mask] {
        let X0: UInt64 = 0x0101010101010101, X7 = X0 << 7, full = Mask(repeating: .max)
        return occ.withUnsafeBufferPointer { occ in [Mask](unsafeUninitializedCapacity: occ.count) { out, n in n = occ.count
            for z in 0..<dims.z { for y in 0..<dims.y { for x in 0..<dims.x {
                let i = index(x, y, z), o = occ[i]; if o == .zero { out[i] = .zero; continue }
                let px = x + 1 < dims.x ? occ[i + 1] : .zero, nx = x > 0 ? occ[i - 1] : .zero
                let py = y + 1 < dims.y ? occ[i + dims.x] : .zero, ny = y > 0 ? occ[i - dims.x] : .zero
                let up = z + 1 < dims.z ? occ[i + dims.x * dims.y][0] : 0
                if o == full, px == full, nx == full, py == full, ny == full, up == .max { out[i] = .zero; continue }
                var r = Mask.zero
                for k in 0..<8 { let m = o[k]
                    let a = (m >> 1 & ~X7) | (px[k] & X0) << 7, b = (m << 1 & ~X0) | (nx[k] & X7) >> 7
                    let c = m >> 8 | py[k] << 56, d = m << 8 | ny[k] >> 56, e = k < 7 ? o[k + 1] : up
                    r[k] = m & ~(a & b & c & d & e) }
                out[i] = r } } } } } }

    /// Half the detail: a cell is solid when three of its eight voxels are. Its paint averages what can be seen.
    func halved(whole: Bool = true) -> Level {
        let occ = occupancy(), open = exposure(occ)
        var out = Level(SIMD3((dims.x + 1) / 2, (dims.y + 1) / 2, (dims.z + 1) / 2)), thin: [(at: SIMD3<Int>, paint: Paint, count: Int)] = []
        for z in 0..<out.dims.z { for y in 0..<out.dims.y { for x in 0..<out.dims.x {
            var kids = SIMD8<Int>(repeating: -1), any = false, solid = true
            for k in 0..<8 { let cx = x * 2 + (k & 1), cy = y * 2 + (k >> 1 & 1), cz = z * 2 + (k >> 2)
                guard cx < dims.x, cy < dims.y, cz < dims.z else { solid = false; continue }
                let i = index(cx, cy, cz); kids[k] = i
                if ref[i] != -1 { any = true }
                if ref[i] >= -1 || ref[i] != ref[kids[0]] { solid = false } }
            if !any { continue }
            let o = out.index(x, y, z)
            if solid { out.uniform.append(uniform[Int(-2 - ref[kids[0]])]); out.ref[o] = Int32(-1 - out.uniform.count); continue }
            let base = out.materialize(o)
            for k in 0..<8 where kids[k] >= 0 && ref[kids[k]] != -1 {
                let i = kids[k], r = ref[i], m = occ[i], e = open[i], flat = r < 0 ? uniform[Int(-2 - r)] : 0, from = Int(max(r, 0)) * 512
                let shift = SIMD3((k & 1) * 4, (k >> 1 & 1) * 4, (k >> 2) * 4)
                for cz in 0..<4 { let slices = (m[cz * 2], m[cz * 2 + 1], e[cz * 2], e[cz * 2 + 1])
                    for cy in 0..<4 { for cx in 0..<4 { let s = UInt64(cy * 16 + cx * 2)
                        // four bits per slice: x, x+1, then the same one row down
                        @inline(__always) func quad(_ v: UInt64) -> UInt64 { let q = v >> s; return q & 3 | q >> 6 & 12 }
                        let here = quad(slices.0) | quad(slices.1) << 4; guard here != 0 else { continue }
                        let seen = quad(slices.2) | quad(slices.3) << 4, n = here.nonzeroBitCount
                        // Nobody will ever see this cell's paint either.
                        if seen == 0 { if n >= 3 { out.cells[base + (((shift.z + cz) * 8) + shift.y + cy) * 8 + shift.x + cx] = Paints.neutral }; continue }
                        var mean = Mean(), bits = seen
                        while bits != 0 { let j = bits.trailingZeroBitCount; bits &= bits - 1
                            mean.add(r < 0 ? flat : cells[from + ((cz * 2 + j >> 2) * 8 + cy * 2 + (j >> 1 & 1)) * 8 + cx * 2 + (j & 1)]) }
                        let cell = shift &+ SIMD3(cx, cy, cz)
                        if n < 3 { thin.append((SIMD3(x, y, z) &* 8 &+ cell, mean.paint, n)) } else { out.cells[base + (cell.z * 8 + cell.y) * 8 + cell.x] = mean.paint } } } } } } } }
        // Bars and sills too thin to stay as cells still cover part of what is behind them: blend them into the cell they stand on.
        let kept = out.cells.contains { $0 != 0 } || !out.uniform.isEmpty
        for t in thin { for d in [SIMD3(-1, 0, 0), SIMD3(0, -1, 0), SIMD3(0, 0, -1)] { let q = t.at &+ d, under = out.at(q.x, q.y, q.z)
            guard under != 0 else { continue }
            let i = out.materialize(out.index(q.x >> 3, q.y >> 3, q.z >> 3)) + ((q.z & 7) * 8 + (q.y & 7)) * 8 + (q.x & 7)
            out.cells[i] = Self.blend(under, t.paint, t.count); break } }
        // A model thinner than one cell everywhere (a person, a pole) must still be somewhere.
        if whole, !kept, let most = thin.map(\.count).max() {
            for t in thin where t.count == most { out.cells[out.materialize(out.index(t.at.x >> 3, t.at.y >> 3, t.at.z >> 3)) + ((t.at.z & 7) * 8 + (t.at.y & 7)) * 8 + (t.at.x & 7)] = t.paint } }
        return out }

    private static func blend(_ under: Paint, _ over: Paint, _ n: Int) -> Paint {
        func mix(_ s: UInt64, _ m: UInt64) -> Paint { let u = Int(under >> s & m), v = Int(over >> s & m); return Paint(u + (v - u) * n / 4) << s }
        // Glow belongs to one group per cell; a lamp and a room never lend each other their light.
        let gu = Int(under >> 48 & 255) * (4 - n), go = Int(over >> 48 & 255) * n, same = under >> 56 == over >> 56
        let glow = Paint((same ? gu + go : max(gu, go)) / 4), group = same || gu >= go ? under >> 56 : over >> 56
        return under & 0x0000_FFFF_0F00_0000 | mix(0, 255) | mix(8, 255) | mix(16, 255) | mix(28, 15) | glow << 48 | group << 56 }

    /// Running average of the visible voxels of one cell.
    private struct Mean {
        var w = 0, r = 0, g = 0, b = 0, ao = 0, faces = 0, normal = SIMD3<Float>.zero, first: Paint = 0, glows = SIMD8<Int>.zero, groups = SIMD8<UInt64>.zero, used = 0
        @inline(__always) mutating func add(_ a: Paint) {
            // matte is the fallback material: anything more particular speaks for the cell
            if first == 0 || (first >> 24 & 15 == 0 && a >> 24 & 15 != 0) { first = a }
            w += 1; r += Int(a >> 16 & 255); g += Int(a >> 8 & 255); b += Int(a & 255); ao += Int(a >> 28 & 15)
            let n = UInt32(truncatingIfNeeded: a >> 32) & 0xFFFF; if n == 0xFFFF { faces += 1 } else { normal += Paints.decode(n) }
            let group = a >> 56, glow = Int(a >> 48 & 255); var k = 0; while k < used, groups[k] != group { k += 1 }
            if k == used { groups[k] = group; used += 1 }; glows[k] += glow }
        var paint: Paint {
            var top = 0; for k in 1..<max(1, used) where glows[k] > glows[top] { top = k }
            let n: UInt32 = faces * 2 >= w || simd_length_squared(normal) < 0.01 ? 0xFFFF : Paints.encode(normal), h = w / 2
            return Paint(((r + h) / w) << 16 | ((g + h) / w) << 8 | ((b + h) / w)) | first & 0xF00_0000 | Paint(ao / w) << 28 | Paint(n) << 32 | Paint(glows[top] / w) << 48 | groups[top] << 56 }
    }
}

extension Level {
    /// Slabs are painted in authored order, so later ones win where faces coincide. `origin` is the window's corner in voxels.
    init(_ slabs: [Slab], origin o: SIMD3<Int>, dims: SIMD3<Int>) {
        self.init(dims); let size = dims &* 8
        for s in slabs {
            let lo = SIMD3<Int>(truncatingIfNeeded: s.low) &- o, hi = SIMD3<Int>(truncatingIfNeeded: s.high) &- o
            let a = SIMD3(max(lo.x, 0), max(lo.y, 0), max(lo.z, 0)), b = SIMD3(min(hi.x, size.x), min(hi.y, size.y), min(hi.z, size.z))
            if a.x < b.x, a.y < b.y, a.z < b.z { fill(a, b, s.paint) } } }
}

/// Where a model's voxels are. The corner sits on a multiple of 32, so the bricks of all levels nest.
struct Frame3 { var low = SIMD3<Int>.zero, high = SIMD3<Int>(1, 1, 1), origin = SIMD3<Int>.zero
    init() {}
    init(_ slabs: [Slab]) { guard let f = slabs.first else { return }
        var lo = f.low, hi = f.high
        for s in slabs { lo = pointwiseMin(lo, s.low); hi = pointwiseMax(hi, s.high) }
        (low, high) = (SIMD3(truncatingIfNeeded: lo), SIMD3(truncatingIfNeeded: hi)); origin = low & ~31 }
    init(low: SIMD3<Int>, high: SIMD3<Int>) { (self.low, self.high, origin) = (low, high, low & ~31) }
    func dims(_ level: Int) -> SIMD3<Int> { let s = high &- origin, n = SIMD3((s.x + 7) / 8, (s.y + 7) / 8, (s.z + 7) / 8), k = (1 << level) - 1
        return SIMD3((n.x + k) >> level, (n.y + k) >> level, (n.z + k) >> level) }
}

/// A brick with paint for its open voxels, in bit order.
struct Patch: Equatable { var occupied: Mask, open: Mask, paints: [Paint]
    static let empty = Patch(occupied: .zero, open: .zero, paints: [])
    var isBuried: Bool { open == .zero && occupied == Mask(repeating: .max) }
}
extension Level {
    func patch(_ i: Int, _ occ: Mask, _ open: Mask) -> Patch {
        if occ == .zero { return .empty }
        let r = ref[i]; var list: [Paint] = []; var n = 0; for z in 0..<8 { n += open[z].nonzeroBitCount }
        list.reserveCapacity(n)
        for z in 0..<8 { var m = open[z]; while m != 0 { let k = m.trailingZeroBitCount; m &= m - 1; list.append(r < 0 ? uniform[Int(-2 - r)] : cells[Int(r) * 512 + z * 64 + k]) } }
        return Patch(occupied: occ, open: open, paints: list) }
    mutating func set(_ i: Int, _ p: Patch) {
        if p.occupied == .zero { ref[i] = -1; return }
        if p.isBuried { if uniform.isEmpty { uniform.append(Paints.neutral) }; ref[i] = -2; return } // window levels hold no other uniform paint
        ref[i] = -1; let base = materialize(i); var n = 0
        for z in 0..<8 { var m = p.occupied[z]; let o = p.open[z]
            while m != 0 { let k = m.trailingZeroBitCount; m &= m - 1
                if o >> UInt64(k) & 1 != 0 { cells[base + z * 64 + k] = p.paints[n]; n += 1 } else { cells[base + z * 64 + k] = Paints.neutral } } } }
}

/// One level of one model in the tracer's own form (Layout.h). Brick numbers are local: 0 empty, 1 buried, 2... its own.
struct Block: Equatable {
    static let words = 34
    var origin = SIMD3<Int>.zero, dims = SIMD3<Int>.zero, level = 0
    /// Bricks of 34 words; paint of open voxels as places in the palette, whose first entry is neutral.
    var grid: [UInt32] = [], bricks: [UInt32] = [], palette: [Paint] = [Paints.neutral], paints: [UInt32] = []
    var count: Int { bricks.count / Self.words }
    /// Past 65535 colours 16-bit places no longer reach, and paint is stored whole.
    var wide: Bool { palette.count > 65535 }
    var gpuBytes: Int { grid.count * 4 + bricks.count * 4 + (wide ? paints.count * 8 : palette.count * 8 + paints.count * 2) }

    init() {}
    init(_ l: Level, origin: SIMD3<Int>, level: Int) {
        (self.origin, dims, self.level) = (origin, l.dims, level)
        let occ = l.occupancy(), open = l.exposure(occ); var seen: [ContentHash: UInt32] = [:], place: [Paint: UInt32] = [Paints.neutral: 0], list: [Paint] = []
        grid.reserveCapacity(occ.count)
        for i in occ.indices {
            if occ[i] == .zero { grid.append(0); continue }
            if open[i] == .zero, occ[i] == Mask(repeating: .max) { grid.append(1); continue }
            var key = ContentHash(), same = open[i] != .zero; let r = l.ref[i]; list.removeAll(keepingCapacity: true)
            for z in 0..<8 { key.mix(occ[i][z]); key.mix(open[i][z]); var m = open[i][z]
                while m != 0 { let k = m.trailingZeroBitCount; m &= m - 1; let v = r < 0 ? l.uniform[Int(-2 - r)] : l.cells[Int(r) * 512 + z * 64 + k]
                    if let f = list.first, f != v { same = false }; key.mix(v); list.append(v) } }
            if let hit = seen[key] { grid.append(hit); continue }
            let id = UInt32(count + 2); seen[key] = id; grid.append(id)
            for m in [occ[i], open[i]] { for z in 0..<8 { bricks.append(UInt32(truncatingIfNeeded: m[z])); bricks.append(UInt32(m[z] >> 32)) } }
            bricks.append(UInt32(paints.count)); bricks.append(same ? 1 : 0)
            for v in same ? list.prefix(1) : list[...] { paints.append(place[v] ?? { let n = UInt32(palette.count); palette.append(v); place[v] = n; return n }()) } } }

    func mask(_ brick: Int, _ word: Int) -> Mask { var m = Mask.zero; for z in 0..<8 { m[z] = UInt64(bricks[brick * Self.words + word + z * 2]) | UInt64(bricks[brick * Self.words + word + z * 2 + 1]) << 32 }; return m }
    func patch(_ cell: Int) -> Patch { let id = Int(grid[cell])
        if id == 0 { return .empty }; if id == 1 { return Patch(occupied: Mask(repeating: .max), open: .zero, paints: []) }
        let open = mask(id - 2, 16), at = Int(bricks[(id - 2) * Self.words + 32]), one = bricks[(id - 2) * Self.words + 33] & 1 != 0; var n = 0; for z in 0..<8 { n += open[z].nonzeroBitCount }
        return Patch(occupied: mask(id - 2, 0), open: open, paints: (0..<n).map { palette[Int(paints[at + (one ? 0 : $0)])] }) }
    /// The paint of a voxel of this level, 0 where there is none, neutral where nobody can see it.
    func paint(_ v: SIMD3<Int>) -> Paint { let c = v &- origin; guard c.x >= 0, c.y >= 0, c.z >= 0, c.x >> 3 < dims.x, c.y >> 3 < dims.y, c.z >> 3 < dims.z else { return 0 }
        return patch(((c.z >> 3) * dims.y + c.y >> 3) * dims.x + c.x >> 3).at(c & 7) }
}
extension Patch {
    func at(_ c: SIMD3<Int>) -> Paint { let bit = UInt64(c.y * 8 + c.x); guard occupied[c.z] >> bit & 1 != 0 else { return 0 }; guard open[c.z] >> bit & 1 != 0 else { return Paints.neutral }
        var n = (open[c.z] & ((1 << bit) - 1)).nonzeroBitCount; for z in 0..<c.z { n += open[z].nonzeroBitCount }; return paints[n] }
}

enum Bricks {
    static let levels = 6, coarsest = 5
    /// Every level of a model, finest first.
    static func build(_ slabs: [Slab], _ f: Frame3) -> [Block] {
        var l = Level(slabs, origin: f.origin, dims: f.dims(0)), out: [Block] = []
        for k in 0..<levels { out.append(Block(l, origin: f.origin &>> SIMD3(repeating: k), level: k)); if k < coarsest { l = l.halved() } }
        return out }
    /// A stand-in for the coarsest level, straight from the slabs. A slab smaller than a cell covers only its share of it:
    /// a window pane must not light the whole cell, and the bar in front of it must not put the pane out.
    static func rough(_ slabs: [Slab], _ f: Frame3) -> Block {
        struct Cell { var color = SIMD3<Float>.zero, glow: Float = 0, most: Float = 0, paint: Paint = 0 }
        let origin = f.origin &>> SIMD3(repeating: 5), dims = f.dims(5), size = dims &* 8; var cells = [Cell](repeating: Cell(), count: size.x * size.y * size.z)
        for s in slabs { var lo = SIMD3<Int>.zero, hi = lo, part = SIMD3<Float>.zero
            for k in 0..<3 { let a = Int(s.low[k]), b = Int(s.high[k]), low = (a + 16) >> 5, high = (b + 16) >> 5
                // a slab under half a cell thick still holds the cell its middle is in
                (lo[k], hi[k]) = low < high ? (low - origin[k], high - origin[k]) : (((a + b) >> 6) - origin[k], ((a + b) >> 6) + 1 - origin[k])
                part[k] = min(1, Float(b - a) / 32) }
            // its two longer sides are the face that is seen
            let share = max(part.x * part.y, part.y * part.z, part.x * part.z), color = SIMD3(Float(s.paint >> 16 & 255), Float(s.paint >> 8 & 255), Float(s.paint & 255)), glow = Float(s.paint >> 48 & 255)
            for z in lo.z..<hi.z { for y in lo.y..<hi.y { for x in lo.x..<hi.x { let i = (z * size.y + y) * size.x + x; var c = cells[i]
                c.color = c.paint == 0 ? color : c.color + (color - c.color) * share; c.glow += (glow - c.glow) * share; c.most *= 1 - share
                if c.paint == 0 || share >= c.most { c.paint = s.paint; c.most = share }
                cells[i] = c } } } }
        var l = Level(dims)
        for z in 0..<size.z { for y in 0..<size.y { for x in 0..<size.x { let c = cells[(z * size.y + y) * size.x + x]; if c.paint == 0 { continue }
            let rgb = SIMD3<UInt64>(c.color.rounded(.toNearestOrAwayFromZero)), at = l.materialize(l.index(x >> 3, y >> 3, z >> 3)) + ((z & 7) * 8 + (y & 7)) * 8 + (x & 7)
            l.cells[at] = c.paint & 0xFF00_FFFF_FF00_0000 | rgb.x << 16 | rgb.y << 8 | rgb.z | Paint(c.glow.rounded()) << 48 } } }
        return Block(l, origin: origin, level: 5) }
}

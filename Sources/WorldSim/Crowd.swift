import simd
import VoxelEngine

// The ground a crowd stands on, the way to a goal, and the fields that carry density and mood.
// Everything shares one lattice of half-unit cells.

/// Where a person can stand: walkable cells with their height and the distance to the nearest wall or drop,
/// found by walking outward from known ground, so roofs and sealed rooms never appear. Two storeys per cell.
final class Footing {
    static let cell: Float = 0.5, step: Float = 0.35, wade: Float = 0.3, tile = 16
    /// Nodes are lattice cells, followed by tiles of 256 cells for second storeys.
    let low: SIMD2<Float>, width, depth, base, nodes: Int
    let view: View
    private(set) var revision = 0
    private let upperTiles: Int
    private var upperUsed = 0
    private let raw: UnsafeMutablePointer<Int16>, queue: UnsafeMutablePointer<Int32>

    struct View: @unchecked Sendable {
        let low: SIMD2<Float>, width, depth, base, tilesAcross: Int
        /// Height of the surface, or -infinity where nobody can stand.
        let z: UnsafeMutablePointer<Float16>
        /// Distance to the nearest wall or edge in 1/256 unit.
        let clear: UnsafeMutablePointer<Int16>
        /// Off the surface: the way back to it.
        let back: UnsafeMutablePointer<SIMD2<Int8>>
        /// First node of a tile's second storey, or -1. -2: a neighbouring tile has one, so look carefully here too.
        let upper: UnsafeMutablePointer<Int32>

        @inline(__always) func cellOf(_ p: SIMD2<Float>) -> Int {
            let q = simd_clamp(simd_int((p - low) * (1 / Footing.cell)), .zero, SIMD2(Int32(width - 1), Int32(depth - 1)))
            return Int(q.y) &* width &+ Int(q.x)
        }
        /// The storey of `cell` within a step of `height`, or -1.
        @inline(__always) func node(_ cell: Int, _ height: Float) -> Int {
            if abs(Float(z[cell]) - height) <= Footing.step { return cell }
            let x = cell % width, y = cell / width
            let t = upper[(y >> 4) * tilesAcross + (x >> 4)]
            guard t >= 0 else { return -1 }
            let n = Int(t) + (y & 15) << 4 + (x & 15)
            return abs(Float(z[n]) - height) <= Footing.step ? n : -1
        }
        @inline(__always) func center(_ cell: Int) -> SIMD2<Float> { low + (SIMD2(Float(cell % width), Float(cell / width)) + 0.5) * Footing.cell }

        /// The four nodes about `p` and their weights. Missing nodes are -1.
        @inline(__always) func corners(_ p: SIMD2<Float>, _ height: Float) -> (SIMD4<Int32>, SIMD4<Float>) {
            var q = (p - low) * (1 / Footing.cell) - 0.5
            q = simd_clamp(q, .zero, SIMD2(Float(width) - 1.001, Float(depth) - 1.001))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), c = y &* width &+ x
            let w = SIMD4((1 - f.x) * (1 - f.y), f.x * (1 - f.y), (1 - f.x) * f.y, f.x * f.y)
            if upper[(y >> 4) * tilesAcross + (x >> 4)] == -1 { return (SIMD4(Int32(c), Int32(c + 1), Int32(c + width), Int32(c + width + 1)), w) }
            return (SIMD4(Int32(node(c, height)), Int32(node(c + 1, height)), Int32(node(c + width, height)), Int32(node(c + width + 1, height))), w)
        }

        /// Distance to the nearest wall and the direction away from it.
        @inline(__always) func clearance(_ p: SIMD2<Float>, _ height: Float) -> (d: Float, away: SIMD2<Float>) {
            let q = simd_clamp((p - low) * (1 / Footing.cell) - 0.5, .zero, SIMD2(Float(width) - 1.001, Float(depth) - 1.001))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), i = y &* width &+ x
            var a: Float, b: Float, c: Float, d: Float
            if upper[(y >> 4) &* tilesAcross &+ (x >> 4)] == -1 {
                a = Float(clear[i]); b = Float(clear[i &+ 1]); c = Float(clear[i &+ width]); d = Float(clear[i &+ width &+ 1])
            } else {
                @inline(__always) func at(_ i: Int) -> Float { let n = node(i, height); return n < 0 ? -64 : Float(clear[n]) }
                a = at(i); b = at(i &+ 1); c = at(i &+ width); d = at(i &+ width &+ 1)
            }
            let e = (b - a), g = (d - c), lower = a + e * f.x, higher = c + g * f.x
            let slope = SIMD2(e + (g - e) * f.y, higher - lower), l = simd_length_squared(slope)
            return ((lower + (higher - lower) * f.y) * (1 / 256), l > 1e-3 ? slope * (1 / l.squareRoot()) : .zero)
        }
    }

    init(low: SIMD2<Float>, high: SIMD2<Float>, upperTiles: Int = 128) {
        self.low = low; self.upperTiles = upperTiles
        width = Int(((high.x - low.x) / Self.cell).rounded(.up)); depth = Int(((high.y - low.y) / Self.cell).rounded(.up))
        base = width * depth; nodes = base + upperTiles * 256
        let across = (width + 15) / 16, tiles = across * ((depth + 15) / 16)
        view = View(low: low, width: width, depth: depth, base: base, tilesAcross: across, z: .allocate(capacity: nodes),
                    clear: .allocate(capacity: nodes), back: .allocate(capacity: base), upper: .allocate(capacity: tiles))
        view.z.initialize(repeating: -.infinity, count: nodes); view.clear.initialize(repeating: -64, count: nodes)
        view.back.initialize(repeating: .zero, count: base); view.upper.initialize(repeating: -1, count: tiles)
        raw = .allocate(capacity: nodes); raw.initialize(repeating: -64, count: nodes)
        queue = .allocate(capacity: nodes); queue.initialize(repeating: 0, count: nodes)
    }
    deinit { view.z.deallocate(); view.clear.deallocate(); view.back.deallocate(); view.upper.deallocate(); raw.deallocate(); queue.deallocate() }

    var bytes: Int { nodes * (2 + 2 + 2 + 4) + base * 2 }

    /// Walk outward from `seeds` over the whole map.
    func bake(_ solids: any Solids, from seeds: [SIMD3<Float>]) {
        var count = 0
        for s in seeds { let c = view.cellOf([s.x, s.y]); if view.node(c, s.z) < 0, let n = settle(c, s.z, solids) { queue[count] = Int32(n); count += 1 } }
        flood(solids, count)
        measure(0, 0, width - 1, depth - 1); homeward(); revision += 1
    }

    /// Look again at a region the bricks changed in.
    func rebake(_ solids: any Solids, low a: SIMD2<Float>, high b: SIMD2<Float>) {
        let c0 = view.cellOf(a - 0.75), c1 = view.cellOf(b + 0.75)
        let x0 = c0 % width, y0 = c0 / width, x1 = c1 % width, y1 = c1 / width
        for y in y0...y1 { for x in x0...x1 {
            let c = y * width + x; drop(c)
            if let u = upperNode(c) { drop(u) }
        } }
        var count = 0
        func border(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < width, y < depth else { return }
            let c = y * width + x
            if view.z[c] > -.infinity { queue[count] = Int32(c); count += 1 }
            if let u = upperNode(c), view.z[u] > -.infinity { queue[count] = Int32(u); count += 1 }
        }
        for x in x0...x1 { border(x, y0 - 1); border(x, y1 + 1) }
        for y in y0...y1 { border(x0 - 1, y); border(x1 + 1, y) }
        let grown = flood(solids, count)
        measure(max(0, min(x0, grown.0) - 9), max(0, min(y0, grown.1) - 9), min(width - 1, max(x1, grown.2) + 9), min(depth - 1, max(y1, grown.3) + 9))
        homeward(); revision += 1
    }

    private func drop(_ n: Int) { view.z[n] = -.infinity; view.clear[n] = -64; raw[n] = -64 }

    private func upperNode(_ c: Int) -> Int? {
        let x = c % width, y = c / width, t = view.upper[(y >> 4) * view.tilesAcross + (x >> 4)]
        return t >= 0 ? Int(t) + (y & 15) << 4 + (x & 15) : nil
    }

    private func place(_ node: Int) -> Int {    // The lattice cell of any node.
        if node < base { return node }
        let t = (node - base) / 256, i = (node - base) % 256
        return tileCell[t] + (i >> 4) * width + (i & 15)
    }
    private var tileCell: [Int] = []

    /// Try to stand in `cell` near `height`; adds the node when the ground, water and headroom allow it.
    private func settle(_ cell: Int, _ height: Float, _ solids: any Solids) -> Int? {
        let p = view.center(cell), s = solids.support([p.x, p.y, height + Self.step]).z
        guard s > height - Self.step, s < height + Self.step - 0.001 else { return nil }
        if let level = solids.water(at: p), level - s > Self.wade { return nil }
        let foot = SIMD3(p.x, p.y, s + 0.3)
        guard solids.depenetrate(foot, radius: 0.1, height: 0.4) == nil else { return nil }
        // One wide probe gives the distance to the wall: how far it is pushed is how much it overlapped.
        var d: Float = 4
        if let out = solids.depenetrate(foot, radius: 0.42, height: 0.84) { d = 0.42 - simd_length(SIMD2(out.x, out.y) - p) }
        var n = cell
        if view.z[cell] > -.infinity {
            let x = cell % width, y = cell / width, t = (y >> 4) * view.tilesAcross + (x >> 4)
            if view.upper[t] < 0 {
                guard upperUsed < upperTiles else { return nil }
                view.upper[t] = Int32(base + upperUsed * 256); upperUsed += 1
                tileCell.append((y & ~15) * width + (x & ~15))
                for v in max(0, (y >> 4) - 1)...min((depth - 1) >> 4, (y >> 4) + 1) { for u in max(0, (x >> 4) - 1)...min((width - 1) >> 4, (x >> 4) + 1)
                    where view.upper[v * view.tilesAcross + u] == -1 { view.upper[v * view.tilesAcross + u] = -2 } }
            }
            n = upperNode(cell)!
            guard view.z[n] == -.infinity else { return nil }
        }
        view.z[n] = Float16(s); raw[n] = Int16(max(-0.25, d) * 256)
        return n
    }

    @discardableResult private func flood(_ solids: any Solids, _ start: Int) -> (Int, Int, Int, Int) {
        var head = 0, tail = start, box = (width, depth, 0, 0)
        while head < tail {
            let n = Int(queue[head]), c = place(n), x = c % width, y = c / width, h = Float(view.z[n]); head += 1
            box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y))
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let u = x + dx, v = y + dy
                guard u >= 0, v >= 0, u < width, v < depth, view.node(v * width + u, h) < 0, tail < nodes else { continue }
                // Two cells whose walls are nearer than the gap between them may have a thin wall in it.
                let q = view.center(v * width + u), p = view.center(c)
                if raw[n] < 90, solids.trace(from: [p.x, p.y, h + 0.4], to: [q.x, q.y, h + 0.4]) != nil { continue }
                if let m = settle(v * width + u, h, solids) { queue[tail] = Int32(m); tail += 1 }
            }
        }
        return box
    }

    /// Spread the measured distances outward: down the map, then up.
    private func measure(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        let straight = Int16(Self.cell * 256), across = Int16(Self.cell * 256 * 1.4142)
        func each(_ c: Int, _ f: (Int) -> Void) {
            if view.z[c] > -.infinity { f(c) }
            if let u = upperNode(c), view.z[u] > -.infinity { f(u) }
        }
        func relax(_ x: Int, _ y: Int, _ sign: Int, first: Bool) {
            each(y * width + x) { n in
                var d = first ? raw[n] : view.clear[n]; let h = Float(view.z[n])
                let reach = first ? [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, 1), (1, -1), (-1, -1)] : [(1, 0), (0, 1), (1, 1), (-1, 1)]
                for (dx, dy) in reach {
                    let u = x + dx, v = y + dy, step = dx != 0 && dy != 0 ? across : straight
                    let m = u < 0 || v < 0 || u >= width || v >= depth ? -1 : view.node(v * width + u, h)
                    if m < 0 { d = min(d, step / 2) } else if !first || dy < 0 || (dy == 0 && dx < 0) { d = min(d, view.clear[m] &+ step) }
                }
                view.clear[n] = min(d, 1024)
            }
        }
        for y in y0...y1 { for x in x0...x1 { relax(x, y, 1, first: true) } }
        for y in stride(from: y1, through: y0, by: -1) { for x in stride(from: x1, through: x0, by: -1) { relax(x, y, -1, first: false) } }
    }

    /// For every cell nobody can stand in, the direction of the nearest one where they can.
    private func homeward() {
        let nearest = queue     // Free between floods.
        for c in 0..<base { nearest[c] = view.clear[c] > 80 ? Int32(c) : -1 }
        func pass(_ ys: StrideThrough<Int>, _ xs: StrideThrough<Int>, _ s: Int) {
            for y in ys { for x in xs {
                let c = y * width + x; var best = nearest[c], d = Int.max
                if best >= 0 { let b = Int(best); d = (b % width - x) * (b % width - x) + (b / width - y) * (b / width - y) }
                for (dx, dy) in [(-s, 0), (0, -s), (-s, -s), (s, -s)] {
                    let u = x + dx, v = y + dy; guard u >= 0, v >= 0, u < width, v < depth else { continue }
                    let o = nearest[v * width + u]; guard o >= 0 else { continue }
                    let b = Int(o), e = (b % width - x) * (b % width - x) + (b / width - y) * (b / width - y)
                    if e < d { d = e; best = o }
                }
                nearest[c] = best
            } }
        }
        pass(stride(from: 0, through: depth - 1, by: 1), stride(from: 0, through: width - 1, by: 1), 1)
        pass(stride(from: depth - 1, through: 0, by: -1), stride(from: width - 1, through: 0, by: -1), -1)
        for c in 0..<base { let b = Int(nearest[c])
            guard b >= 0, b != c else { view.back[c] = .zero; continue }
            let v = simd_normalize(SIMD2(Float(b % width - c % width), Float(b / width - c / width))) * 127
            view.back[c] = SIMD2(Int8(v.x), Int8(v.y)) }
    }
}

/// One flow field per goal: an arrival-time front spreads from the goal and each cell keeps the direction it came from.
/// Stands in until the portal paths arrive.
final class FloodPaths: Pathing {
    private struct Field { var points: [SIMD3<Float>], ways: UnsafeMutablePointer<SIMD2<Int8>>?, giant: UnsafeMutablePointer<SIMD2<Int8>>?, wantsGiant = false }
    /// Fields for giants are few and reused, oldest first, so ordering one allocates nothing.
    private var giantBuffers: [UnsafeMutablePointer<SIMD2<Int8>>] = [], giantTurn = 0
    private let footing: Footing, ground: Footing.View
    private var fields: [Field?] = [], pending: [(slot: Int, giant: Bool)] = [], built = -1
    // The front in progress: arrival times, and rings of cells due at about the same time.
    private let time: UnsafeMutablePointer<Float>, next, previous: UnsafeMutablePointer<Int32>, rings: UnsafeMutablePointer<Int32>
    private var ring = 0, waiting = 0, active: (slot: Int, giant: Bool)?
    /// The finished directions by slot, person then giant, for `heading` to read without touching a reference count.
    private let table: UnsafeMutablePointer<UnsafeMutablePointer<SIMD2<Int8>>?>
    private static let limit = 256, ringCount = 64, ringWidth: Float = 0.25, noWay = SIMD2<Int8>(-128, -128)

    init(_ footing: Footing) {
        self.footing = footing; ground = footing.view
        time = .allocate(capacity: footing.nodes); next = .allocate(capacity: footing.nodes); previous = .allocate(capacity: footing.nodes)
        rings = .allocate(capacity: Self.ringCount)
        table = .allocate(capacity: Self.limit * 2); table.initialize(repeating: nil, count: Self.limit * 2)
        time.initialize(repeating: .infinity, count: footing.nodes); next.initialize(repeating: -1, count: footing.nodes)
        previous.initialize(repeating: -2, count: footing.nodes); rings.initialize(repeating: -1, count: Self.ringCount)
        for _ in 0..<4 { giantBuffers.append(blank()) }
        fields.reserveCapacity(Self.limit); pending.reserveCapacity(Self.limit * 2)
    }
    deinit { for f in fields { f?.ways?.deallocate() }; for b in giantBuffers { b.deallocate() }; time.deallocate(); next.deallocate(); previous.deallocate(); rings.deallocate(); table.deallocate() }

    var bytes: Int { footing.nodes * 12 + fields.reduce(0) { $0 + ($1?.ways == nil ? 0 : footing.nodes * 2) } + giantBuffers.count * footing.nodes * 2 }
    var building: Bool { active != nil || !pending.isEmpty }

    private func blank() -> UnsafeMutablePointer<SIMD2<Int8>> { let p = UnsafeMutablePointer<SIMD2<Int8>>.allocate(capacity: footing.nodes); p.initialize(repeating: Self.noWay, count: footing.nodes); return p }

    func goal(_ points: [SIMD3<Float>]) -> GoalID {
        let slot = fields.firstIndex { $0 == nil } ?? { fields.append(nil); return fields.count - 1 }()
        precondition(slot < Self.limit, "too many goals at once")
        fields[slot] = Field(points: points, ways: blank(), giant: nil); table[slot * 2] = fields[slot]!.ways; pending.append((slot, false))
        return GoalID(raw: UInt32(slot))
    }

    func release(_ goal: GoalID) {
        let s = Int(goal.raw); guard s < fields.count, let f = fields[s] else { return }
        f.ways?.deallocate(); fields[s] = nil; table[s * 2] = nil; table[s * 2 + 1] = nil; pending.removeAll { $0.slot == s }
        if active?.slot == s { active = nil }
    }

    func heading(from p: SIMD3<Float>, goal: GoalID, size: SizeClass) -> SIMD2<Float>? {
        let s = Int(goal.raw); guard s < Self.limit else { return nil }
        guard let ways = table[s * 2 + (size == .giant ? 1 : 0)] else {
            // Giants are few and asked for one at a time, so a first question may order the field.
            if size == .giant, s < fields.count { fields[s]?.wantsGiant = true }
            return nil
        }
        let (n, w) = ground.corners([p.x, p.y], p.z)
        var x: Float = 0, y: Float = 0, found = false
        @inline(__always) func take(_ n: Int32, _ w: Float) {
            guard n >= 0 else { return }
            let v = ways[Int(n)]; if v.x == -128 { return }
            found = true; x += Float(v.x) * w; y += Float(v.y) * w
        }
        take(n.x, w.x); take(n.y, w.y); take(n.z, w.z); take(n.w, w.w)
        guard found else { return nil }
        let l = (x * x + y * y).squareRoot(); return l > 6 ? SIMD2(x, y) * (1 / l) : .zero
    }

    func refresh(_ solids: any Solids, work: Int) {
        if built != footing.revision {
            built = footing.revision; active = nil; pending.removeAll(keepingCapacity: true)
            for s in fields.indices where fields[s] != nil { pending.append((s, false)); if fields[s]!.giant != nil { pending.append((s, true)) } }
        }
        for s in fields.indices where fields[s]?.wantsGiant == true { orderGiant(s) }
        var left = work
        while left > 0 {
            if active == nil { if pending.isEmpty { return }; begin(pending.removeFirst()); left -= 2000 }
            advance(&left)
        }
    }

    private func orderGiant(_ s: Int) {
        let b = giantBuffers[giantTurn]; giantTurn = (giantTurn + 1) % giantBuffers.count
        for o in fields.indices where fields[o]?.giant == b {
            fields[o]!.giant = nil; table[o * 2 + 1] = nil; pending.removeAll { $0.slot == o && $0.giant }
            if let a = active, a.slot == o, a.giant { active = nil }
        }
        b.update(repeating: Self.noWay, count: footing.nodes)
        fields[s]!.wantsGiant = false; fields[s]!.giant = b; table[s * 2 + 1] = b; pending.append((s, true))
    }

    private func begin(_ job: (slot: Int, giant: Bool)) {
        active = job
        time.update(repeating: .infinity, count: footing.nodes); previous.update(repeating: -2, count: footing.nodes)
        rings.update(repeating: -1, count: Self.ringCount); ring = 0; waiting = 0
        let v = footing.view, ways = job.giant ? fields[job.slot]!.giant! : fields[job.slot]!.ways!
        for p in fields[job.slot]!.points {
            var n = v.node(v.cellOf([p.x, p.y]), p.z)
            if n < 0 || (job.giant && v.clear[n] < 400) { n = openCell(near: p, job.giant ? 400 : 90) }
            if n >= 0 { time[n] = 0; ways[n] = .zero; push(n) }
        }
    }

    private func openCell(near p: SIMD3<Float>, _ clear: Int16) -> Int {
        let v = footing.view, c = v.cellOf([p.x, p.y]), x = c % v.width, y = c / v.width
        for r in 1..<40 { for dy in -r...r { for dx in -r...r where max(abs(dx), abs(dy)) == r {
            let a = x + dx, b = y + dy; guard a >= 0, b >= 0, a < v.width, b < v.depth else { continue }
            let n = v.node(b * v.width + a, p.z); if n >= 0, v.clear[n] >= clear { return n }
        } } }
        return -1
    }

    @inline(__always) private func push(_ n: Int) {
        let r = Int(time[n] / Self.ringWidth) & (Self.ringCount - 1), first = rings[r]
        next[n] = first; if first >= 0 { previous[Int(first)] = Int32(n) }
        previous[n] = -10 - Int32(r); rings[r] = Int32(n); waiting += 1     // -10 and below: head of ring r.
    }
    @inline(__always) private func pull(_ n: Int) {
        let p = previous[n], q = next[n]
        if p <= -10 { rings[Int(-10 - p)] = q; if q >= 0 { previous[Int(q)] = p } } else { next[Int(p)] = q; if q >= 0 { previous[Int(q)] = p } }
        previous[n] = -2; waiting -= 1
    }

    private func advance(_ left: inout Int) {
        guard let job = active else { return }
        let v = footing.view, w = v.width, ways = job.giant ? fields[job.slot]!.giant! : fields[job.slot]!.ways!
        let narrow: Int16 = job.giant ? 390 : 60, comfortable: Float = job.giant ? 2.4 : 0.9
        while left > 0 {
            guard waiting > 0 else { active = nil; return }
            while rings[ring] < 0 { ring = (ring + 1) & (Self.ringCount - 1) }
            let n = Int(rings[ring]); pull(n); left -= 1
            let c = n < v.base ? n : footing.cell(of: n), h = Float(v.z[n]), x = c % w, y = c / w
            let e = x + 1 < w ? near(c + 1, h, v) : -1, o = x > 0 ? near(c - 1, h, v) : -1
            let s = y + 1 < v.depth ? near(c + w, h, v) : -1, u = y > 0 ? near(c - w, h, v) : -1
            let te = e < 0 ? .infinity : time[e], to = o < 0 ? .infinity : time[o], ts = s < 0 ? .infinity : time[s], tu = u < 0 ? .infinity : time[u]
            let t = time[n]
            if t > 0 {      // The way down the front, from the earlier neighbour on each axis.
                let gx = min(te, to) < t ? (te < to ? t - te : to - t) : 0, gy = min(ts, tu) < t ? (ts < tu ? t - ts : tu - t) : 0
                let g = SIMD2(gx, gy), l = simd_length(g)
                if l > 0 { ways[n] = SIMD2(Int8(g.x / l * 127), Int8(g.y / l * 127)) }
            }
            for m in [e, o, s, u] as InlineFour where m >= 0 && time[m] > t && v.clear[m] >= narrow { reach(m, v, comfortable) }
        }
    }

    @inline(__always) private func near(_ cell: Int, _ h: Float, _ v: Footing.View) -> Int { abs(Float(v.z[cell]) - h) <= Footing.step ? cell : v.node(cell, h) }

    @inline(__always) private func reach(_ m: Int, _ v: Footing.View, _ comfortable: Float) {
        let c = m < v.base ? m : footing.cell(of: m), h = Float(v.z[m]), w = v.width, x = c % w, y = c / w
        var a = Float.infinity, b = Float.infinity
        if x + 1 < w { let i = near(c + 1, h, v); if i >= 0 { a = time[i] } }
        if x > 0 { let i = near(c - 1, h, v); if i >= 0 { a = min(a, time[i]) } }
        if y + 1 < v.depth { let i = near(c + w, h, v); if i >= 0 { b = time[i] } }
        if y > 0 { let i = near(c - w, h, v); if i >= 0 { b = min(b, time[i]) } }
        // Walking close to a wall costs more, so routes keep to the open.
        let room = Float(v.clear[m]) * (1 / 256), cost = Footing.cell * (1 + 0.8 * max(0, 1 - room / comfortable))
        let d = a - b
        let t = abs(d) < cost ? (a + b + (2 * cost * cost - d * d).squareRoot()) / 2 : min(a, b) + cost
        if t < time[m] - 1e-4 { if previous[m] != -2 { pull(m) }; time[m] = t; push(m) }
    }
}

/// Four integers without an array.
private struct InlineFour: ExpressibleByArrayLiteral, Sequence, IteratorProtocol {
    var v = SIMD4<Int>.zero, i = 0
    @inline(__always) init(arrayLiteral e: Int...) { for k in 0..<4 { v[k] = e[k] } }
    @inline(__always) mutating func next() -> Int? { guard i < 4 else { return nil }; i += 1; return v[i - 1] }
}

extension Footing { func cell(of node: Int) -> Int { place(node) } }

/// Density and momentum of the crowd on the lattice: (people per square unit, momentum x, momentum y, infected per square unit).
/// Each body is spread over nine cells by a smooth kernel, so the lattice itself leaves no trace in the motion.
final class DensityField {
    /// The lattice slides under the crowd by a fresh fraction of a cell each step. Standing still, it would pull a tight
    /// crowd into its own rows and columns.
    private(set) var view: View
    static let strip = 16

    struct View: @unchecked Sendable {
        let low: SIMD2<Float>, width, depth: Int, cells: UnsafeMutablePointer<SIMD4<Float>>

        @inline(__always) static func weights(_ f: Float) -> SIMD3<Float> {
            SIMD3(0.5 * (0.5 - f) * (0.5 - f), 0.75 - f * f, 0.5 * (0.5 + f) * (0.5 + f))
        }
        /// Middle cell of the kernel and the offset from its centre, -0.5...0.5.
        @inline(__always) func locate(_ p: SIMD2<Float>) -> (Int, SIMD2<Float>) {
            let q = simd_clamp((p - low) * (1 / Footing.cell), SIMD2(1, 1), SIMD2(Float(width) - 1.01, Float(depth) - 1.01))
            let whole = simd_int(q)
            return (Int(whole.y) &* width &+ Int(whole.x), q - simd_float(whole) - 0.5)
        }
        @inline(__always) func add(_ p: SIMD2<Float>, _ value: SIMD4<Float>) {
            let (c, f) = locate(p), wx = Self.weights(f.x), wy = Self.weights(f.y), v = value * (1 / (Footing.cell * Footing.cell))
            for j in 0..<3 {
                let row = cells + (c + (j - 1) * width - 1), a = v * wy[j]
                row[0] += a * wx.x; row[1] += a * wx.y; row[2] += a * wx.z
            }
        }
        /// The field and its density gradient at a body, without the body's own share.
        @inline(__always) func around(_ p: SIMD2<Float>, without own: SIMD4<Float>) -> (value: SIMD4<Float>, slope: SIMD2<Float>) {
            let (c, f) = locate(p), wx = Self.weights(f.x), wy = Self.weights(f.y)
            let dx = SIMD3(f.x - 0.5, -2 * f.x, f.x + 0.5), dy = SIMD3(f.y - 0.5, -2 * f.y, f.y + 0.5)
            var sum = SIMD4<Float>.zero, gx: Float = 0, gy: Float = 0
            for j in 0..<3 {
                let row = cells + (c + (j - 1) * width - 1), a = row[0], b = row[1], d = row[2]
                let line = a * wx.x + b * wx.y + d * wx.z
                sum += line * wy[j]; gy += line.x * dy[j]
                gx += (a.x * dx.x + b.x * dx.y + d.x * dx.z) * wy[j]
            }
            let k = 1 / (Footing.cell * Footing.cell), sx = simd_length_squared(wx), sy = simd_length_squared(wy)
            sum -= own * (k * sx * sy)
            gx -= own.x * k * simd_dot(wx, dx) * sy; gy -= own.x * k * simd_dot(wy, dy) * sx
            return (sum, SIMD2(gx, gy) * (1 / Footing.cell))
        }
        /// A plain blend of four cells, for looking ahead.
        @inline(__always) func glance(_ p: SIMD2<Float>) -> SIMD4<Float> {
            let q = simd_clamp((p - low) * (1 / Footing.cell) - 0.5, .zero, SIMD2(Float(width) - 1.01, Float(depth) - 1.01))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), r = cells + (y * width + x)
            let a = r[0] + (r[1] - r[0]) * f.x, b = r[width] + (r[width + 1] - r[width]) * f.x
            return a + (b - a) * f.y
        }
    }

    init(_ footing: Footing) {
        view = View(low: footing.low, width: footing.width, depth: footing.depth, cells: .allocate(capacity: footing.base))
        view.cells.initialize(repeating: .zero, count: footing.base)
    }
    deinit { view.cells.deallocate() }
    func slide(_ footing: Footing, _ x: Float, _ y: Float) {
        view = View(low: footing.low - SIMD2(x, y) * Footing.cell, width: view.width, depth: view.depth, cells: view.cells)
    }
    var bytes: Int { view.width * view.depth * 16 }
}

/// Moods that spread through streets and fade, on two-unit cells: (fear, noise, infection, scent of the living).
final class MoodField {
    static let cell: Float = 2
    let width, depth: Int
    private let low: SIMD2<Float>
    private(set) var now: UnsafeMutablePointer<SIMD4<Float>>
    private var then: UnsafeMutablePointer<SIMD4<Float>>
    /// What bodies and events put in since the last spread.
    let given: UnsafeMutablePointer<SIMD4<Float>>
    /// How open a cell is, 0...1. Moods pass between cells as freely as the narrower of the two.
    private let open: UnsafeMutablePointer<Float>
    /// Share handed to neighbours and share lost, each spread (ten a second).
    private let spread: SIMD4<Float>, fade: SIMD4<Float>
    static let moods = (spread: SIMD4<Float>(0.17, 0.22, 0.03, 0.22), fade: SIMD4<Float>(0.05, 0.10, 0.006, 0.012))
    /// The same machine carries word of who is coming: people heading (+x, -x, +y, -y), known some eight units away.
    static let streams = (spread: SIMD4<Float>(repeating: 0.22), fade: SIMD4<Float>(repeating: 0.05))

    init(_ footing: Footing, _ rates: (spread: SIMD4<Float>, fade: SIMD4<Float>) = MoodField.moods) {
        (spread, fade) = rates
        low = footing.low; width = (footing.width + 3) / 4; depth = (footing.depth + 3) / 4
        let n = width * depth
        now = .allocate(capacity: n); then = .allocate(capacity: n); given = .allocate(capacity: n); open = .allocate(capacity: n)
        now.initialize(repeating: .zero, count: n); then.initialize(repeating: .zero, count: n); given.initialize(repeating: .zero, count: n); open.initialize(repeating: 0, count: n)
        survey(footing)
    }
    deinit { now.deallocate(); then.deallocate(); given.deallocate(); open.deallocate() }
    var bytes: Int { width * depth * 52 }

    func survey(_ footing: Footing) {
        open.update(repeating: 0, count: width * depth)
        for c in 0..<footing.base where footing.view.z[c] > -.infinity { open[c / footing.width / 4 * width + c % footing.width / 4] += 1 / 16 }
    }

    @inline(__always) func cellOf(_ p: SIMD2<Float>) -> Int {
        let q = (p - low) * (1 / Self.cell)
        return min(depth - 1, max(0, Int(q.y))) * width + min(width - 1, max(0, Int(q.x)))
    }

    func spread(_ workers: Workers) {
        let now = now, then = then, given = given, open = open, width = width, depth = depth, spread = spread, keep = 1 - fade
        workers.run((depth + 15) / 16) { part in
            for y in part * 16..<min(depth, part * 16 + 16) { for x in 0..<width {
                let c = y * width + x, o = open[c]
                guard o > 0 else { then[c] = .zero; given[c] = .zero; continue }
                let here = now[c]; var flow = SIMD4<Float>.zero
                if x > 0 { flow += (now[c - 1] - here) * min(o, open[c - 1]) }
                if x + 1 < width { flow += (now[c + 1] - here) * min(o, open[c + 1]) }
                if y > 0 { flow += (now[c - width] - here) * min(o, open[c - width]) }
                if y + 1 < depth { flow += (now[c + width] - here) * min(o, open[c + width]) }
                then[c] = (here + flow / max(o, 0.25) * 0.8 * spread + given[c]) * keep
                given[c] = .zero
            } }
        }
        swap(&self.now, &self.then)
    }

    var view: View { View(low: low, width: width, depth: depth, now: now, open: open) }
    struct View: @unchecked Sendable {
        let low: SIMD2<Float>, width, depth: Int, now: UnsafeMutablePointer<SIMD4<Float>>, open: UnsafeMutablePointer<Float>
        /// Blended over the open cells about `p`, with the slopes of fear and scent.
        @inline(__always) func here(_ p: SIMD2<Float>) -> SIMD4<Float> {
            let q = simd_int(simd_clamp((p - low) * (1 / MoodField.cell), .zero, SIMD2(Float(width) - 1, Float(depth) - 1)))
            return now[Int(q.y) &* width &+ Int(q.x)]
        }
        @inline(__always) func at(_ p: SIMD2<Float>) -> (value: SIMD4<Float>, dx: SIMD4<Float>, dy: SIMD4<Float>) {
            let q = simd_clamp((p - low) * (1 / MoodField.cell) - 0.5, .zero, SIMD2(Float(width) - 1.01, Float(depth) - 1.01))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), i = y * width + x
            // A walled-up cell says nothing: it repeats its open neighbour, so a wall does not look like safety.
            var a = now[i], b = now[i + 1], c = now[i + width], d = now[i + width + 1]
            let oa = open[i] > 0, ob = open[i + 1] > 0, oc = open[i + width] > 0, od = open[i + width + 1] > 0
            if !(oa && ob && oc && od) {
                let a0 = a, b0 = b, c0 = c, d0 = d
                if !oa { a = ob ? b0 : (oc ? c0 : d0) }
                if !ob { b = oa ? a0 : (od ? d0 : c0) }
                if !oc { c = od ? d0 : (oa ? a0 : b0) }
                if !od { d = oc ? c0 : (ob ? b0 : a0) }
            }
            let top = a + (b - a) * f.x, bottom = c + (d - c) * f.x
            return (top + (bottom - top) * f.y, (b - a) * (1 - f.y) + (d - c) * f.y, bottom - top)
        }
    }
}

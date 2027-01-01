import Foundation
import simd
import VoxelEngine

/// Vertical prisms, in world units. Kept apart from the floor: even a short boulder
/// is not a step. Mutated only on the simulation queue between worker passes.
final class Obstacles {
    struct Block {
        let id: InstanceID, low, high: SIMD2<Float>, base, top: Float
        @inline(__always) func cuts(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: Float) -> Bool {
            let a = low - r, b = high + r
            if p.x <= a.x && q.x <= a.x || p.x >= b.x && q.x >= b.x ||
                p.y <= a.y && q.y <= a.y || p.y >= b.y && q.y >= b.y { return false }
            if p.x == q.x || p.y == q.y { return true }
            let d = q - p, u = (a - p) / d, v = (b - p) / d
            return max(min(u.x, v.x), min(u.y, v.y)) < min(max(u.x, v.x), max(u.y, v.y))
        }
    }
    private let origin: SIMD2<Float>, width, depth: Int
    private var bins: [[Block]], blocks: [InstanceID: Block] = [:]
    init(_ low: SIMD2<Float>, _ w: Int, _ d: Int) {
        origin = low; width = (w + 3) / 4; depth = (d + 3) / 4
        bins = .init(repeating: [], count: width * depth)
    }
    @inline(__always) private func each(_ low: SIMD2<Float>, _ high: SIMD2<Float>, _ visit: (Int) -> Bool) -> Bool {
        let a = (low - origin) * 0.5, b = (high - origin) * 0.5
        let x0 = max(0, Int(a.x)), y0 = max(0, Int(a.y)), x1 = min(width - 1, Int(b.x)), y1 = min(depth - 1, Int(b.y))
        guard x0 <= x1, y0 <= y1 else { return false }
        for y in y0...y1 { for x in x0...x1 where visit(y &* width &+ x) { return true } }
        return false
    }
    func put(_ id: InstanceID, _ b: Block?) {
        if let o = blocks[id] { _ = each(o.low, o.high) { i in bins[i].removeAll { $0.id == id }; return false } }
        blocks[id] = b
        if let b { _ = each(b.low, b.high) { i in bins[i].append(b); return false } }
    }
    func touches(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool {
        each(low, high) { i in bins[i].contains { all($0.low .< high) && all($0.high .> low) } }
    }
    /// Exact swept square, including narrow trunks between two pathfinding cells.
    @inline(__always) func blocked(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: Float, _ step: Float = 0, above z: Float = -.infinity) -> Bool {
        each(simd_min(p, q) - r, simd_max(p, q) + r) { i in
            for b in bins[i] where b.top > z && b.top - b.base > step && b.cuts(p, q, r) { return true }
            return false
        }
    }
    func top(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: Float) -> Float {
        var top = -Float.infinity
        _ = each(simd_min(p, q) - r, simd_max(p, q) + r) { i in
            for b in bins[i] where b.top > top && b.cuts(p, q, r) { top = b.top }
            return false
        }
        return top
    }
}

/// The ground of the whole world, half a unit a cell: how high, how deep the water on it, and whether something built carries it. The realm's own walk on it;
/// unlike the crowd's footing it knows every mountain, sea and roof, and takes in changes a piece at a time.
final class Turf {
    static let cell: Float = 0.5, top: Float = 90, deep: Float = 0.3
    /// Blocks of cells looked at again in one step, 8 by 8 each.
    static let work = 96
    struct View: @unchecked Sendable { let low: SIMD2<Float>, width, depth: Int, z, wet: UnsafeMutablePointer<Float>, built: UnsafeMutablePointer<Bool>
        let walls: Obstacles
        func escape(_ p: SIMD2<Float>, _ r: Float, _ step: Float, above z: Float, _ e: Nature.Element) -> SIMD2<Float> {
            guard walls.blocked(p, p, r, step, above: z) else { return p }
            let high = low + SIMD2(Float(width), Float(depth)) * Turf.cell
            let spot = BodyRoom.nearest(p, within: 8) { q in
                guard all(q .>= low + 0.7), all(q .<= high - 0.7), !walls.blocked(q, q, r, step, above: z) else { return nil }
                let k = cellOf(q)
                guard e != .water || wet[k] > 0.12, e != .land || isDry(k) else { return nil }
                return self.z[k]
            }
            return spot.map { SIMD2($0.x, $0.y) } ?? p
        }
        @inline(__always) func cellOf(_ p: SIMD2<Float>) -> Int { let q = (p - low) * 2; return min(depth - 1, max(0, Int(q.y))) &* width &+ min(width - 1, max(0, Int(q.x))) }
        @inline(__always) func middle(_ k: Int) -> SIMD2<Float> { low + SIMD2(Float(k % width) + 0.5, Float(k / width) + 0.5) * Turf.cell }
        /// From one cell into the next, for somebody who can step up `climb` at once.
        @inline(__always) func lets(_ a: Int, _ b: Int, _ e: Nature.Element, _ climb: Float) -> Bool {
            if a == b || e == .air { return true }
            let wa = wet[a], wb = wet[b]
            if e == .water { return wb > 0.12 || wa <= 0.12 }
            // Whoever can swim goes by the surface of the water, not by its bed.
            let ha = e == .both ? z[a] + max(0, wa - 0.25) : z[a], hb = e == .both ? z[b] + max(0, wb - 0.25) : z[b], up = hb - ha
            if up > climb || up < -2 * climb { return e == .land && wa > Turf.deep && wb <= Turf.deep && up < climb + wa }     // Out of the water by the bank.
            return e == .both || wb <= Turf.deep || wa > Turf.deep }
        /// A straight way for a body, both shoulders.
        func isClear(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ e: Nature.Element, _ climb: Float, _ radius: Float = 0.16, _ step: Float = 0) -> Bool {
            let d = q - p, l = simd_length(d); guard l > 0.01, e != .air else { return true }
            if walls.blocked(p, q, radius, step) { return false }
            let u = d / l, side = SIMD2(-u.y, u.x) * min(0.35, radius), n = Int(l * 4) + 1
            for s in [side, -side] { var a = cellOf(p + s); for k in 1...n { let b = cellOf(p + s + u * min(l, Float(k) * 0.25)); if !lets(a, b, e, climb) { return false }; a = b } }
            return true }
        /// Whether somebody could stand here at all.
        @inline(__always) func isDry(_ k: Int) -> Bool { wet[k] <= Turf.deep && z[k] > -.infinity }
    }
    let view: View, across, down: Int
    private var stale: [Bool], left = 0, at = 0
    private var todo: [Int] = []
    private(set) var revision: UInt64
    private(set) var isBaked = false

    init(low: SIMD2<Float>, high: SIMD2<Float>, revision: UInt64) { let w = max(1, Int(((high.x - low.x) * 2).rounded(.up))), d = max(1, Int(((high.y - low.y) * 2).rounded(.up))), n = w * d
        view = View(low: low, width: w, depth: d, z: .allocate(capacity: n), wet: .allocate(capacity: n), built: .allocate(capacity: n), walls: Obstacles(low, w, d)); view.z.initialize(repeating: 0, count: n); view.wet.initialize(repeating: 0, count: n); view.built.initialize(repeating: false, count: n)
        across = (w + 7) / 8; down = (d + 7) / 8; stale = .init(repeating: false, count: across * down); self.revision = revision }
    deinit { view.z.deallocate(); view.wet.deallocate(); view.built.deallocate() }
    var bytes: Int { view.width * view.depth * 9 + stale.count }

    /// `street`: the crowd's own ground, which knows what lies under bridges and awnings.
    private func look(_ block: Int, _ solids: any Solids, _ street: Footing.View?) { let bx = block % across * 8, by = block / across * 8, v = view
        let world = solids as? SolidWorld
        for y in by..<min(v.depth, by + 8) { for x in bx..<min(v.width, bx + 8) { let k = y * v.width + x, p = v.middle(k); var z = -Float.infinity, built = false
            if let street { let c = street.cellOf(p); z = Float(street.z[c]) }
            if z == -.infinity, let ground = world?.exposedGround(at: p, inset: 0.14, below: Self.top, ignoring: CompanionNews.numbers) {
                v.z[k] = ground.z; v.built[k] = false; v.wet[k] = max(0, (ground.water ?? -.infinity) - ground.z)
                continue
            }
            if z == -.infinity { for d: Float in [0, -0.14, 0.14] {
                let s = solids.support([p.x + d, p.y + d, Self.top]); guard s.z > z else { continue }
                if let id = s.instance, CompanionNews.numbers.contains(id), let floor = world?.groundHeight(at: p) {
                    z = max(z, floor)
                } else { z = s.z; built = s.instance != nil }
            } }
            v.z[k] = z; v.built[k] = built; v.wet[k] = max(0, (solids.water(at: p) ?? -.infinity) - z) } } }
    /// Everything at once, on every thread there is: a world that begins.
    func bake(_ solids: any Solids, _ street: Footing.View?, _ workers: Workers) { revision = solids.revision; workers.run(down) { r in for b in r * across..<(r + 1) * across { look(b, solids, street) } }; isBaked = true; left = 0; for k in stale.indices { stale[k] = false } }
    func refresh(_ solids: any Solids, _ street: Footing.View?, _ workers: Workers) {
        if solids.revision != revision { for r in solids.dirty(since: revision) {
                let a = (SIMD2(r.low.x, r.low.y) - view.low) * 0.25 - 0.13, b = (SIMD2(r.high.x, r.high.y) - view.low) * 0.25 + 0.13
                let x0 = max(0, Int(max(0, min(1e6, a.x)))), y0 = max(0, Int(max(0, min(1e6, a.y)))), x1 = min(across - 1, Int(max(-1, min(1e6, b.x)))), y1 = min(down - 1, Int(max(-1, min(1e6, b.y))))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 { for x in x0...x1 where !stale[y * across + x] { stale[y * across + x] = true; left += 1 } } }
            revision = solids.revision }
        guard left > 0 else { return }
        // Another land altogether: at once, rather than let people walk about on the old one.
        if left > stale.count / 3 { return bake(solids, street, workers) }
        todo.removeAll(keepingCapacity: true); todo.reserveCapacity(Self.work); var seen = 0
        while todo.count < min(Self.work, left), seen < stale.count { if stale[at] { todo.append(at); stale[at] = false }; at = (at + 1) % stale.count; seen += 1 }
        left -= todo.count
        todo.withUnsafeBufferPointer { rows in
            workers.run((rows.count + 7) / 8) { p in for k in p * 8..<min(rows.count, p * 8 + 8) { look(rows[k], solids, street) } }
        }
    }
}

/// Ways round walls and water for one body at a time. A search gives up after `most` cells and leads to the nearest it found.
final class Wayfinder {
    static let most = 2600, points = 16
    private let turf: Turf.View, stamp: UnsafeMutablePointer<UInt32>, far: UnsafeMutablePointer<Float>, from: UnsafeMutablePointer<Int32>
    private var mark: UInt32 = 0, heap: [(f: Float, k: Int32)] = [], line: [Int32] = []
    init(_ t: Turf) { turf = t.view; let n = turf.width * turf.depth; stamp = .allocate(capacity: n); stamp.initialize(repeating: 0, count: n); far = .allocate(capacity: n); far.initialize(repeating: 0, count: n); from = .allocate(capacity: n); from.initialize(repeating: -1, count: n)
        heap.reserveCapacity(8192); line.reserveCapacity(2048) }
    deinit { stamp.deallocate(); far.deallocate(); from.deallocate() }
    var bytes: Int { turf.width * turf.depth * 12 }

    private func push(_ f: Float, _ k: Int32) { heap.append((f, k)); var i = heap.count - 1; while i > 0 { let p = (i - 1) / 2; guard heap[i].f < heap[p].f else { break }; heap.swapAt(i, p); i = p } }
    private func pop() -> Int32 { let top = heap[0].k, last = heap.removeLast(); if !heap.isEmpty { heap[0] = last; var i = 0; while true { var c = 2 * i + 1; guard c < heap.count else { break }; if c + 1 < heap.count, heap[c + 1].f < heap[c].f { c += 1 }; guard heap[c].f < heap[i].f else { break }; heap.swapAt(i, c); i = c } }; return top }

    /// Writes the turns of the way into `out` and returns how many, how many cells it cost, and whether it gets there.
    func way(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ e: Nature.Element, _ climb: Float, _ radius: Float = 0.16, _ step: Float = 0, into out: UnsafeMutablePointer<SIMD2<Float>>) -> (turns: Int, cost: Int, arrives: Bool) {
        let t = turf, a = t.cellOf(p), b = t.cellOf(q), w = t.width, bx = b % w, by = b / w; mark &+= 1; heap.removeAll(keepingCapacity: true)
        @inline(__always) func rest(_ k: Int) -> Float { let dx = Float(abs(k % w - bx)), dy = Float(abs(k / w - by)); return max(dx, dy) + 0.414 * min(dx, dy) }
        stamp[a] = mark; far[a] = 0; from[a] = -1; push(rest(a) * 1.2, Int32(a)); var best = a, least = rest(a), cost = 0
        while !heap.isEmpty, cost < Self.most { let k = Int(pop()); cost += 1; let r = rest(k); if r < least { least = r; best = k; if r < 1.5 { break } }
            let x = k % w, y = k / w, g = far[k]
            for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 { let nx = x + dx, ny = y + dy; guard nx >= 0, ny >= 0, nx < w, ny < t.depth else { continue }
                let n = ny * w + nx; guard t.lets(k, n, e, climb) else { continue }
                // Round a corner, not through it.
                if dx != 0, dy != 0, !t.lets(k, y * w + nx, e, climb) || !t.lets(k, ny * w + x, e, climb) { continue }
                let h = g + (dx != 0 && dy != 0 ? 1.414 : 1) + abs(t.z[n] - t.z[k]) * 0.6; if stamp[n] == mark, far[n] <= h { continue }
                if t.walls.blocked(k == a ? p : t.middle(k), t.middle(n), radius, step) { continue }
                stamp[n] = mark; far[n] = h; from[n] = Int32(k); push(h + rest(n) * 1.2, Int32(n)) } } }
        line.removeAll(keepingCapacity: true); var k = Int32(best); while k >= 0, line.count < 4000 { line.append(k); k = from[Int(k)] }; line.reverse()
        // Only the turns: from each, the furthest that can be walked to in a straight line.
        var n = 0, i = 0, here = p
        while i < line.count - 1, n < Self.points { var j = min(line.count - 1, i + 24); while j > i + 1, !t.isClear(here, t.middle(Int(line[j])), e, climb, radius, step) { j = i + (j - i) / 2 }; j = max(j, i + 1); here = t.middle(Int(line[j])); out[n] = here; n += 1; i = j }
        return (n, cost, least < 1.5) }
}

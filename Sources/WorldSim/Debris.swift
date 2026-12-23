import simd
import VoxelEngine

/// A piece that has come loose. It waits until the bricks it was cut from are gone, falls, and lies still.
struct Chunk {
    var id: BodyID, at: SIMD3<Float>, half: SIMD3<Float>, velocity = SIMD3<Float>.zero
    var wait: UInt16 = 0, rest: UInt16 = 0, still = false
}

/// Looks at the bricks around an edit for parts nothing holds up any more. Half-unit cells in a window about the edit; whatever
/// reaches the ground, another building or the window's edge counts as held. A fixed number of cells per step, continued in the next.
final class Collapse {
    static let cell: Float = 0.5, size = SIMD3<Int>(44, 44, 40), work = 1600, queueLimit = 32, pieces = 24
    private enum Mark { static let unknown: UInt8 = 0, empty: UInt8 = 1, seen: UInt8 = 2, held: UInt8 = 3, loose: UInt8 = 4 }
    private let marks: UnsafeMutablePointer<UInt8>, stack, trail: UnsafeMutablePointer<Int32>
    private var stackCount = 0, trailCount = 0, isHeld = false
    private let regions: UnsafeMutablePointer<(low: SIMD3<Float>, high: SIMD3<Float>)>
    private(set) var regionCount = 0
    private var active = false, origin = SIMD3<Float>.zero, seedLow = SIMD3<Int>.zero, seedHigh = SIMD3<Int>.zero, seed = 0, instance: InstanceID = .max
    private(set) var visited = 0

    init() {
        let n = Self.size.x * Self.size.y * Self.size.z
        marks = Life.zeroed(n); stack = Life.zeroed(n); trail = Life.zeroed(n); regions = .allocate(capacity: Self.queueLimit)
    }
    deinit { marks.deallocate(); stack.deallocate(); trail.deallocate(); regions.deallocate() }
    var bytes: Int { Self.size.x * Self.size.y * Self.size.z * 9 }
    var isIdle: Bool { !active && regionCount == 0 }

    func ask(_ low: SIMD3<Float>, _ high: SIMD3<Float>) {
        // Many chips in one wall are one question.
        for k in 0..<regionCount where all(low .>= regions[k].low - 2) && all(high .<= regions[k].high + 2) { regions[k] = (simd_min(low, regions[k].low), simd_max(high, regions[k].high)); return }
        guard regionCount < Self.queueLimit else { return }
        (regions + regionCount).initialize(to: (low, high)); regionCount += 1
    }
    func clear() { active = false; regionCount = 0; stackCount = 0; trailCount = 0 }

    @inline(__always) private func index(_ q: SIMD3<Int>) -> Int { (q.z * Self.size.y + q.y) * Self.size.x + q.x }
    @inline(__always) private func cellOf(_ k: Int) -> SIMD3<Int> { SIMD3(k % Self.size.x, k / Self.size.x % Self.size.y, k / (Self.size.x * Self.size.y)) }
    @inline(__always) private func center(_ q: SIMD3<Int>) -> SIMD3<Float> { origin + (SIMD3<Float>(q) + 0.5) * Self.cell }

    /// Continue for one step. Calls `loose` with merged boxes of a part that came free, and the instance it belongs to.
    func step(_ solids: any Solids, _ loose: (InstanceID, SIMD3<Float>, SIMD3<Float>) -> Bool) {
        visited = 0
        while visited < Self.work {
            if !active { guard regionCount > 0 else { return }; open() }
            if stackCount > 0 { walk(solids); if stackCount > 0 { return }; if !finish(loose) { return }; continue }
            guard let next = nextSeed(solids) else { active = false; continue }
            let q = cellOf(next); instance = solids.support(center(q)).instance ?? .max
            isHeld = instance == .max; marks[next] = Mark.seen; stack[0] = Int32(next); stackCount = 1; trailCount = 0
        }
    }

    private func open() {
        let r = regions[0]; regionCount -= 1; for k in 0..<regionCount { regions[k] = regions[k + 1] }
        let middle = (r.low + r.high) / 2, wide = SIMD3<Float>(Self.size) * Self.cell
        origin = ((middle - wide / 2) / Self.cell).rounded(.down) * Self.cell
        origin.z = ((r.low.z - 1.5) / Self.cell).rounded(.down) * Self.cell
        marks.update(repeating: 0, count: Self.size.x * Self.size.y * Self.size.z)
        let top = Self.size &- 1
        seedLow = SIMD3<Int>(((r.low - origin) / Self.cell).rounded(.down)) &- 1; seedHigh = SIMD3<Int>(((r.high - origin) / Self.cell).rounded(.down)) &+ 1
        for a in 0..<3 { seedLow[a] = max(0, min(top[a], seedLow[a])); seedHigh[a] = max(0, min(top[a], seedHigh[a])) }
        seed = 0; active = true
    }

    /// The next solid cell about the cut that no search has reached.
    private func nextSeed(_ solids: any Solids) -> Int? {
        let d = seedHigh &- seedLow &+ 1, n = d.x * d.y * d.z
        while seed < n {
            // From the top down: what hangs is what matters.
            let q = SIMD3(seed % d.x, seed / d.x % d.y, d.z - 1 - seed / (d.x * d.y)) &+ seedLow, k = index(q); seed += 1
            if marks[k] == Mark.unknown { visited += 1; marks[k] = solids.isSolid(center(q)) ? Mark.unknown : Mark.empty; if marks[k] == Mark.unknown { return k } }
            if visited >= Self.work { return nil }
        }
        return nil
    }

    /// Depth first and downward first, so a part that stands on something finds out quickly.
    private func walk(_ solids: any Solids) {
        while stackCount > 0, visited < Self.work {
            stackCount -= 1; let k = Int(stack[stackCount]); trail[trailCount] = Int32(k); trailCount += 1
            if isHeld { continue }
            let q = cellOf(k)
            if any(q .== 0) || any(q .== Self.size &- 1) { isHeld = true; continue }
            // Pushed in this order, the way down is taken off first.
            for (axis, d) in [(2, 1), (0, 1), (0, -1), (1, 1), (1, -1), (2, -1)] {
                var n = q; n[axis] += d; let j = index(n)
                if marks[j] == Mark.held { isHeld = true; break }
                guard marks[j] == Mark.unknown else { continue }
                let p = center(n); visited += 1
                guard solids.isSolid(p) else { marks[j] = Mark.empty; continue }
                // Terrain or another building: something to stand on, or to be fixed to.
                if solids.support(p).instance != instance { if axis != 2 || d < 0 { isHeld = true; break }; continue }
                marks[j] = Mark.seen; stack[stackCount] = Int32(j); stackCount += 1
            }
        }
    }

    /// The search is over: held cells are remembered, a loose part is cut into a few boxes.
    private func finish(_ loose: (InstanceID, SIMD3<Float>, SIMD3<Float>) -> Bool) -> Bool {
        for t in 0..<trailCount { marks[Int(trail[t])] = isHeld ? Mark.held : Mark.loose }
        defer { trailCount = 0 }
        guard !isHeld, trailCount > 0 else { return true }
        var made = 0
        for t in 0..<trailCount {
            let k = Int(trail[t]); guard marks[k] == Mark.loose else { continue }
            let q = cellOf(k); var a = q, b = q
            @inline(__always) func full(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Bool {
                if any(a .< 0) || any(b .>= Self.size) { return false }
                for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x where marks[index(SIMD3(x, y, z))] != Mark.loose { return false } } }
                return true
            }
            for axis in 0..<3 { for sign in [1, -1] {
                while b[axis] - a[axis] < 3 {
                    var u = a, v = b
                    if sign > 0 { u[axis] = b[axis] + 1; v[axis] = u[axis] } else { v[axis] = a[axis] - 1; u[axis] = v[axis] }
                    guard full(u, v) else { break }
                    if sign > 0 { b[axis] += 1 } else { a[axis] -= 1 }
                }
            } }
            for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x { marks[index(SIMD3(x, y, z))] = Mark.empty } } }
            let low = origin + SIMD3<Float>(a) * Self.cell, high = origin + SIMD3<Float>(b &+ 1) * Self.cell
            made += 1
            // Too many at once: ask again when these are gone.
            if made > Self.pieces || !loose(instance, low, high) { ask(low, high); active = false; stackCount = 0; return false }
        }
        return true
    }
}

extension Life {
    static let maxChunks = 384

    func crumble(_ f: Frame, _ w: CrowdWorld) {
        if w.solids.revision != seenRevision {
            for r in w.solids.struck(since: seenRevision) { collapse.ask(r.low, r.high) }
            seenRevision = w.solids.revision
        }
        if !collapse.isIdle {
            collapse.step(w.solids) { shed(f, w, $0, $1, $2) }
        }
        var k = 0
        while k < chunkCount { if drop(f, w, k) { k += 1 } else { w.remove(chunks[k].id); chunkCount -= 1; chunks[k] = chunks[chunkCount] } }
    }

    /// Cuts a loose part out of its building and lets it fall. False when there are as many pieces as there may be.
    @discardableResult func shed(_ f: Frame, _ w: CrowdWorld, _ instance: InstanceID, _ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Bool {
        guard chunkCount < Self.maxChunks, cutCount < Self.maxCuts, let id = w.store.spawn(.debris, at: SIMD2(low.x + high.x, low.y + high.y) / 2, height: low.z) else { return false }
        let i = Int(id.index); w.store.columns.flags[i].insert([.limp, .ordered]); w.store.columns.posture[i] = .dead
        w.store.columns.look[i] = UInt16(simd_reduce_max(high - low) * 64)
        cut(instance, .box(low: low - 0.02, high: high + 0.02, char: false))
        let r = Keyed.mix(UInt64(i) ^ f.step << 20)
        (chunks + chunkCount).initialize(to: Chunk(id: id, at: (low + high) / 2, half: (high - low) / 2, velocity: [Keyed.unit(r) - 0.5, Keyed.unit(r << 24) - 0.5, 0]))
        chunkCount += 1
        return true
    }

    /// One piece's step. False when it is gone for good.
    private func drop(_ f: Frame, _ w: CrowdWorld, _ k: Int) -> Bool {
        var c = chunks[k]; let s = f.solids, row = Int(c.id.index)
        guard w.store.contains(c.id) else { return false }
        defer { chunks[k] = c; f.c.place[row] = SIMD2(c.at.x, c.at.y); f.c.height[row] = c.at.z - c.half.z }
        if c.still {
            c.rest += 1
            // What it lay on may have been shot away.
            if c.rest % 16 == 0, s.support(c.at).z < c.at.z - c.half.z - 0.1 { c.still = false }
            return c.rest < 900
        }
        if c.velocity.z == 0, s.isSolid(c.at) { c.wait += 1; return c.wait < 90 }      // Its bricks are still in place.
        c.velocity.z -= Frame.gravity * 2 * Frame.dt
        let to = c.at + c.velocity * Frame.dt, reach = SIMD3<Float>(0, 0, -c.half.z)
        if let hit = s.trace(from: c.at, to: to + reach) {
            let speed = -c.velocity.z, at = hit.point
            if hit.normal.z < 0.5 { c.velocity.x *= -0.3; c.velocity.y *= -0.3; c.velocity.z = min(c.velocity.z, -0.01); return true }
            c.at = SIMD3(at.x, at.y, at.z + c.half.z)
            if speed > 1.5 {
                let mass = c.half.x * c.half.y * c.half.z * 8, wide = max(c.half.x, c.half.y)
                w.note(.strike(at: at, force: min(8, mass * speed)))
                f.grid.near(SIMD2(at.x, at.y), wide) { j in
                    let q = abs(f.c.place[j] - SIMD2(at.x, at.y))
                    guard f.traits[Int(f.c.kind[j].rawValue)].mass < 100, f.c.posture[j] != .dead, q.x < c.half.x, q.y < c.half.y, abs(f.c.height[j] - at.z) < 0.6 else { return true }
                    hurt(f, w, j, Int(min(220, 40 * mass * speed)), push: .zero, .crush); return true
                }
                if mass > 0.5 { w.impulse(at: at, radius: wide + 1.5, strength: min(4, mass)) }
                c.velocity = SIMD3(c.velocity.x * 0.5, c.velocity.y * 0.5, speed * 0.2)
            } else { c.velocity = .zero; c.still = true }
        } else { c.at = to }
        return c.at.z > -30
    }
}

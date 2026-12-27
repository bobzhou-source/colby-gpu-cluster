import simd
import VoxelEngine

// What there is to stand on besides the ground: the fallen, and for a horde that is stuck the backs of those in front. A foot is set down on it like on
// anything else, goes where it goes, and comes down when it is gone. The body only ever follows its feet.
extension Frame {
    /// Texels to a world unit.
    private static let texels: Float = 36
    /// Hips and shoulders of somebody on his feet, bent under the weight, how far out from his middle they carry, and how much higher than the other foot one can be set.
    static let back: Float = 0.22, shoulder: Float = 0.44, bent: Float = 0.36, backWide: Float = 0.2, shoulderWide: Float = 0.14, stride: Float = 0.3
    /// Bodies further apart in height than this are over and under each other, not side by side.
    static let over: Float = 0.3
    /// How much each body within 0.75 behind adds to the height of the heap there, packed 0.3 apart, and how much higher than that somebody can stand.
    static let fills: Float = 0.04, steep: Float = 0.5
    /// How much faster than on the ground the horde goes over its own.
    static let scramble: Float = 1.8

    /// How high body `j` is over a spot, from its own place up. 0 beside it.
    func top(_ j: Int, _ q: SIMD2<Float>, climbing: Bool) -> Float {
        let d = q - c.place[j]; guard simd_length_squared(d) < 0.36, traits[Int(c.kind[j].rawValue)].mass < 100, !c.flags[j].contains(.airborne) else { return 0 }
        @inline(__always) func turned() -> SIMD2<Float> { let a = facing(j); return SIMD2(simd_dot(d, a), a.x * d.y - a.y * d.x) }
        switch c.posture[j] {
        case .dead:
            guard c.kind[j] != .limb, minds[j].doll == Store.none else { return 0 }
            return CorpsePose.top(Int(c.stride[j] >> 8), turned() * Self.texels, lost: minds[j].generation == c.generation[j] ? minds[j].marks & 63 : 0) / Self.texels
        case .down, .pinned, .crawling: let l = turned(); return abs(l.x) < 0.3 && abs(l.y) < 0.1 && minds[j].doll == Store.none ? 0.15 : 0
        case .feeding: return simd_length_squared(d) < 0.0196 ? 0.28 : 0
        case .standing, .walking, .running, .striking, .aiming, .staggered:
            guard climbing, !c.flags[j].contains(.limp) else { return 0 }
            // Who goes over others himself is bent forward.
            let l = simd_length(d); return l < Self.shoulderWide ? c.gait[j].raise > 0.1 ? Self.bent : Self.shoulder : l < Self.backWide ? Self.back : 0
        default: return 0
        }
    }

    /// The highest thing at `q` that is no higher than `most` over the ground at `base`, and whose body it is.
    /// The living carry only whoever stands at least as high as they do, `level`: so no two ever lift each other.
    @inline(__always) private func carries(_ j: Int, _ i: Int, _ over: Float) -> Bool { over > 0.01 || over > -0.01 && (j < i || c.gait[j].raise < 0.05) }
    func footing(_ i: Int, _ near: UnsafeBufferPointer<Int32>, _ q: SIMD2<Float>, base: Float, most: Float, level: Float, climbing: Bool) -> (z: Float, row: Int32) {
        var best: (z: Float, row: Int32) = (0, -1)
        for k in near { let j = Int(k), high = top(j, q, climbing: climbing && carries(j, i, level - (c.height[j] - base))); guard high > 0.01 else { continue }
            var z = c.height[j] - base + high
            // Not up to the shoulders from the ground, but to the back.
            if z > most, high > Self.back { z += Self.back - high }
            if z <= most, z > best.z { best = (z, k) }
        }
        return best
    }

    /// Where somebody lies on others: only on those below him, so that no two ever hold each other up.
    func rest(_ i: Int, base: Float) -> Float {
        let p = c.place[i], z = c.height[i], along = facing(i) * 0.2; var sum: Float = 0
        for k in 0..<3 { let q = p + along * Float(k - 1); var best: Float = 0
            grid.near(q, 0.6) { j in
                if j != i, c.posture[j] == .dead, c.height[j] < z - 0.02 || c.height[j] < z + 0.02 && j < i, c.height[j] > base - 0.3 { let high = top(j, q, climbing: false); if high > 0.01 { best = max(best, c.height[j] - base + high) } }
                return true
            }
            sum += best }
        return sum / 3
    }

    /// A horde that is stuck goes over those in front. Whoever has nobody in front is what the rest climb on.
    @inline(__always) func clambers(_ i: Int) -> Bool {
        guard traits[Int(c.kind[i].rawValue)].infected, c.wish[i] != .zero, minds[i].marks & (Mind.legs | Mind.arms) == 0 || minds[i].generation != c.generation[i] else { return false }
        if c.gait[i].raise > 0.1 { return true }
        let near = density.cells[density.locate(c.place[i]).0]
        return near.x > 3.5 && simd_length_squared(c.velocity[i]) < 0.16
    }

    /// Looks about once: who is close enough below or beside `i` to be stood on, how many of the horde stand on it, and how high those behind and below would heap up.
    @inline(__always) private func survey(_ i: Int, base: Float, _ rows: UnsafeMutableBufferPointer<Int32>) -> (count: Int, load: Float, slope: Float) {
        let p = c.place[i], z = c.height[i], sick = traits[Int(c.kind[i].rawValue)].infected, wish = SIMD2(Float(c.wish[i].x), Float(c.wish[i].y)), way = wish / max(simd_length(wish), 1e-3)
        var n = 0, load: Float = 0, slope: Float = 0
        grid.near(p, 0.9) { j in
            let d = c.place[j] - p, l = simd_length_squared(d), up = c.height[j] - z; guard l < 0.81, j != i else { return true }
            let kin = sick && traits[Int(c.kind[j].rawValue)].infected
            if kin, l < 0.5625, up < -0.1, simd_dot(d, way) < -0.05 { slope += Self.fills }
            if kin, l < 0.0576, up > 0.1, up < 0.6, c.posture[j] != .dead, c.flags[j].isDisjoint(with: .airborne | .limp) { load += 1 }
            // The upright are only stood on close by.
            if n < rows.count, up > -1.2, up < 0.7 { switch c.posture[j] { case .dead, .down, .pinned, .crawling: rows[n] = Int32(j); n += 1; default: if l < 0.36 { rows[n] = Int32(j); n += 1 } } }
            return true
        }
        return (n, min(2, load), slope)
    }

    /// Before anybody moves: what is under the feet of `i`, and under the spot the next one is bound for. Reads the others' places, writes only its own feet.
    @inline(__always) func feel(_ i: Int) {
        guard c.flags[i].contains(.alive), c.flags[i].isDisjoint(with: [.airborne, .stray]) else { return }
        let g = c.gait + i, held = g.pointee.top == c.height[i]
        // Something else moved it: `move` puts it back on level feet. Not here, where the others are looking at how high it is.
        if !held { if g.pointee.isRaised { return } }
        else if g.pointee.raise > 0, c.flags[i].contains(.limp) || !g.pointee.isFresh(step) {      // Lies there, or kneels: on whatever is beneath.
            g.pointee.on = SIMD2(-1, -1); g.pointee.aimZ = rest(i, base: c.height[i] - g.pointee.raise); return }
        let fresh = g.pointee.isFresh(step), climbing = fresh && clambers(i), treads = climbing || fresh && (g.pointee.isRaised || grid.isRough(c.place[i], 1))
        g.pointee.load = 0
        guard treads || traits[Int(c.kind[i].rawValue)].infected && density.cells[density.locate(c.place[i]).0].x > 3 else { return }
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: 96) { rows in let base = c.height[i] - g.pointee.raise, about = survey(i, base: base, rows)
            g.pointee.load = about.load; if treads { tread(i, g, climbing, base, about.slope, UnsafeBufferPointer(rebasing: rows[..<about.count])) } }
    }

    private func tread(_ i: Int, _ g: UnsafeMutablePointer<Gait>, _ climbing: Bool, _ base: Float, _ slope: Float, _ about: UnsafeBufferPointer<Int32>) {
        var ride = SIMD2<Float>.zero, riders: Float = 0
        for k in 0..<2 as Range<UInt8> where !g.pointee.walking || k == g.pointee.stance {
            // Whoever it stands on may have moved.
            let on = Int(g.pointee.on[Int(k)])
            if on >= 0 { let d = c.place[on] - g.pointee.was(k); if c.flags[on].contains(.alive), simd_length_squared(d) < 0.04 { g.pointee[k] += d; ride += d; riders += 1 } }
            let under = footing(i, about, g.pointee[k], base: base, most: g.pointee.z[Int(k)] + 0.1, level: g.pointee.raise, climbing: !g.pointee.loose && (climbing || g.pointee.z[Int(k)] > 0.2))
            g.pointee.z[Int(k)] += max(-0.12, min(0.04, under.z - g.pointee.z[Int(k)])); if g.pointee.z[Int(k)] < 0.005 { g.pointee.z[Int(k)] = 0 }
            g.pointee.hold(k, under.row, under.row >= 0 ? c.place[Int(under.row)] : .zero)
        }
        if riders > 0 { g.pointee.ride = ride / riders }
        guard g.pointee.walking else { g.pointee.climbs = false; g.pointee.scrambles = false; g.pointee.aimZ = 0; g.pointee.nudge = .zero; return }
        let most = g.pointee.z[Int(g.pointee.stance)] + Self.stride; var q = g.pointee.aim, bound = most; g.pointee.nudge = .zero
        var walled = false
        if climbing {       // A foot looks for a back to stand on rather than the gap between two.
            let low = g.pointee.z[Int(g.pointee.stance)], aloft = low > 0.12, hips = g.pointee.hips, on = Int(g.pointee.on[Int(g.pointee.stance)])
            let wish = SIMD2(Float(c.wish[i].x), Float(c.wish[i].y)), way = wish / max(simd_length(wish), 1e-3)
            // The next one forward that the leg reaches, rather than the one it stands on.
            // And no higher than the bodies behind would fill: a heap grows from its foot, not into a tower.
            var near: Float = .infinity, best = -1
            g.pointee.loose = low > slope + Self.steep + (g.pointee.loose ? 0 : 0.4)
            let most = min(most, max(low, slope + Self.steep))
            for k in about { let j = Int(k), d = c.place[j] - hips, on_ = simd_dot(d, way)
                guard j != on, on_ > (aloft ? -0.05 : 0.08), simd_length_squared(d) < 0.16, c.height[j] - base < low + 0.1 else { continue }
                let high = c.height[j] - base + top(j, c.place[j], climbing: true); guard high > max(0.1, low - 0.25), high <= most + Self.shoulder - Self.back else { continue }
                // Rather up than along.
                let l = simd_distance_squared(c.place[j], q) - 0.1 * max(0, high - low); if l < near { near = l; best = j } }
            if best >= 0 { let d = c.place[best] - q, l = simd_length(d); if l > 0.06 { g.pointee.nudge = d * ((l - 0.06) / l); q = g.pointee.bound } }
            // Up there he comes down where the way is open, not into the gap before a wall or between two others.
            let ahead = q + way * 0.35
            let shut = aloft && ground.clearance(ahead, base).d < 0.3
            if aloft, on >= 0, footing(i, about, q, base: base, most: most, level: low, climbing: true).z < low - 0.15, shut || density.glance(ahead).x > 2 { g.pointee.nudge = c.place[on] - g.pointee.aim; q = g.pointee.bound }
            walled = shut; bound = most
        }
        let next = footing(i, about, q, base: base, most: bound, level: g.pointee.z[Int(g.pointee.stance)], climbing: climbing && !g.pointee.loose); g.pointee.aimZ += max(-0.1, min(0.1, next.z - g.pointee.aimZ)); g.pointee.aimOn = next.row
        g.pointee.aimWas = next.row >= 0 ? c.place[Int(next.row)] : .zero
        // Up on others, or on the way there, with the hands as well; and against a wall they reach up it.
        g.pointee.climbs = climbing && walled; g.pointee.scrambles = climbing && (g.pointee.raise > 0.1 || g.pointee.aimZ > 0.1)
    }
}

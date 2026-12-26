import simd
import VoxelEngine

// What there is to stand on besides the ground: the fallen, and for a horde that is stuck the backs of those in front. A foot is set down on it like on
// anything else, goes where it goes, and comes down when it is gone. The body only ever follows its feet.
extension Frame {
    /// Texels to a world unit.
    private static let texels: Float = 36
    /// Hips and shoulders of somebody on his feet, how far out from his middle they carry, and how much higher than the other foot one can be set.
    static let back: Float = 0.26, shoulder: Float = 0.5, backWide: Float = 0.2, shoulderWide: Float = 0.12, stride: Float = 0.3
    /// Bodies further apart in height than this are over and under each other, not side by side.
    static let over: Float = 0.3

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
            let l = simd_length(d); return l < Self.shoulderWide ? Self.shoulder : l < Self.backWide ? Self.back : 0
        default: return 0
        }
    }

    /// The highest thing at `q` that is no higher than `most` over the ground at `base`, and whose body it is.
    func footing(_ i: Int, _ q: SIMD2<Float>, base: Float, most: Float, climbing: Bool) -> (z: Float, row: Int32) {
        var best: (z: Float, row: Int32) = (0, -1)
        grid.near(q, 0.6) { j in
            guard j != i, abs(c.height[j] - base) < 1.2 else { return true }
            let high = top(j, q, climbing: climbing); guard high > 0.01 else { return true }
            var z = c.height[j] - base + high
            // Not up to the shoulders from the ground, but to the back.
            if z > most, high == Self.shoulder { z += Self.back - Self.shoulder }
            if z <= most, z > best.z { best = (z, Int32(j)) }
            return true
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

    /// Those of a horde who go over the others when nothing moves in front. The rest are what they climb on.
    @inline(__always) func clambers(_ i: Int) -> Bool {
        guard traits[Int(c.kind[i].rawValue)].infected, c.wish[i] != .zero, keyed.bits(i, c.generation[i], 0, .side) % 3 == 0, minds[i].marks & (Mind.legs | Mind.arms) == 0 || minds[i].generation != c.generation[i] else { return false }
        if c.gait[i].raise > 0.1 { return true }
        let near = density.cells[density.locate(c.place[i]).0]
        return near.x > 3.5 && simd_length_squared(c.velocity[i]) < 0.16
    }

    /// Before anybody moves: what is under the feet of `i`, and under the spot the next one is bound for. Reads the others' places, writes only its own feet.
    @inline(__always) func feel(_ i: Int) {
        guard c.flags[i].contains(.alive), c.flags[i].isDisjoint(with: [.airborne, .stray]) else { return }
        let g = c.gait + i, held = g.pointee.top == c.height[i]
        if !held { if g.pointee.isRaised { g.pointee.level() } }
        else if g.pointee.raise > 0, c.flags[i].contains(.limp) || !g.pointee.isFresh(step) {      // Lies there, or kneels: on whatever is beneath.
            g.pointee.aimZ = rest(i, base: c.height[i] - g.pointee.raise); return }
        guard g.pointee.isFresh(step) else { return }
        let climbing = clambers(i)
        guard climbing || g.pointee.isRaised || grid.isRough(c.place[i], 1) else { return }
        let base = c.height[i] - g.pointee.raise; var ride = SIMD2<Float>.zero, riders: Float = 0
        for k in 0..<2 as Range<UInt8> where !g.pointee.walking || k == g.pointee.stance {
            // Whoever it stands on may have moved.
            let on = Int(g.pointee.on[Int(k)])
            if on >= 0 { let d = c.place[on] - g.pointee.was(k); if c.flags[on].contains(.alive), simd_length_squared(d) < 0.04 { g.pointee[k] += d; ride += d; riders += 1 } }
            let under = footing(i, g.pointee[k], base: base, most: g.pointee.z[Int(k)] + 0.1, climbing: climbing || g.pointee.z[Int(k)] > 0.2)
            g.pointee.z[Int(k)] += max(-0.12, min(0.04, under.z - g.pointee.z[Int(k)])); if g.pointee.z[Int(k)] < 0.005 { g.pointee.z[Int(k)] = 0 }
            g.pointee.hold(k, under.row, under.row >= 0 ? c.place[Int(under.row)] : .zero)
        }
        if riders > 0 { g.pointee.ride = ride / riders }
        guard g.pointee.walking else { g.pointee.aimZ = 0; g.pointee.nudge = .zero; return }
        let most = g.pointee.z[Int(g.pointee.stance)] + Self.stride; var q = g.pointee.aim; g.pointee.nudge = .zero
        if climbing {       // A foot looks for a back to stand on rather than the gap between two.
            var near: Float = 0.0625, best = -1
            grid.near(q, 0.25) { j in let l = simd_distance_squared(c.place[j], q); if j != i, l < near, abs(c.height[j] - base) < Self.over, top(j, c.place[j], climbing: true) >= Self.back { near = l; best = j }; return true }
            if best >= 0 { let d = c.place[best] - q, l = simd_length(d); if l > 0.08 { g.pointee.nudge = d * ((l - 0.08) / l); q += g.pointee.nudge } }
        }
        let next = footing(i, q, base: base, most: most, climbing: climbing); g.pointee.aimZ += max(-0.1, min(0.1, next.z - g.pointee.aimZ)); g.pointee.aimOn = next.row
        g.pointee.aimWas = next.row >= 0 ? c.place[Int(next.row)] : .zero
    }
}
